let bind_callback_inputs (base : Spec.context) (target_inputs : Core.local list)
    (params : (Types.ty * Logic.term * Logic.term option) list) ~use_exit : Spec.context =
  let count = min (List.length target_inputs) (List.length params) in
  let locals, old_locals, types =
    List.fold_left
      (fun (locals, old_locals, types) (cb_local, (ty, entry_term, exit_opt)) ->
        let key = Locals.Core_local cb_local in
        let current = if use_exit then Option.value exit_opt ~default:entry_term else entry_term in
        ( Locals.add key current locals,
          Locals.add key entry_term old_locals,
          Locals.add key ty types ))
      (base.locals, base.old_locals, base.types)
      (List.combine (List.take count target_inputs) (List.take count params))
  in
  { base with locals; old_locals; types }

let assume_formulas ctx (formulas : Mir.formula list) =
  List.concat_map
    (fun (formula : Mir.formula) ->
      let ev = Spec.eval ctx formula in
      Vc.assume_all ev.assumptions @ Vc.assume ev.term)
    formulas

let bind_captures captures =
  List.fold_left
    (fun acc (cap_local, cap_ty, cap_term, is_valid) ->
      let acc = Store.bind acc (Locals.Core_local cap_local) cap_ty cap_term in
      if is_valid then Store.note_valid acc cap_ty cap_term else acc)
    Store.empty captures

let make_callback_ensures_term (callee_term : Logic.term) (callee_sort : Logic.sort)
    (arg_modes_and_types : (Language.Mode.t * Types.ty * Logic.term * Logic.term option) list)
    (result_type : Types.ty) (result_term : Logic.term) =
  let interleaved_sorts, interleaved_terms =
    List.fold_right
      (fun (mode, ty, entry, exit_opt) (sorts, terms) ->
        let sort = Encoding.sort_of ty in
        match (mode, exit_opt) with
        | Language.Mode.Mut, Some exit_term -> (sort :: sort :: sorts, entry :: exit_term :: terms)
        | Language.Mode.Mut, None -> (sort :: sort :: sorts, entry :: entry :: terms)
        | (Read | Own), _ -> (sort :: sorts, entry :: terms))
      arg_modes_and_types ([], [])
  in
  let sorts, terms =
    if Types.equal result_type Types.unit then
      (callee_sort :: interleaved_sorts, callee_term :: interleaved_terms)
    else
      ( callee_sort :: (interleaved_sorts @ [ Encoding.sort_of result_type ]),
        callee_term :: (interleaved_terms @ [ result_term ]) )
  in
  Logic.Apply (Logic.Symbol.Callback_ensures sorts, terms)

let check_contract_subtyping (ctx : Lower_state.context) ~location ~inputs ~output ~expected_cb
    ~check_actual_requires ~assume_actual_ensures ~unpromised : Vc.block =
  let symbols = Theory.symbols ctx.theory in
  let check_params =
    List.mapi
      (fun idx (mode, ty) ->
        let entry =
          Logic.Symbol (Symbols.fresh symbols ("cb_chk_" ^ string_of_int idx) (Encoding.sort_of ty))
        in
        let exit_opt =
          if mode = Language.Mode.Mut then
            Some
              (Logic.Symbol
                 (Symbols.fresh symbols ("cb_chk_out_" ^ string_of_int idx) (Encoding.sort_of ty)))
          else None
        in
        (idx, ty, entry, exit_opt))
      inputs
  in
  let chk_res = Logic.Symbol (Symbols.fresh symbols "cb_chk_res" (Encoding.sort_of output)) in
  let bound_params =
    List.map (fun (_, ty, entry, exit_opt) -> (ty, entry, exit_opt)) check_params
  in
  let valid_inputs_vc =
    List.concat_map
      (fun (_, ty, entry, _) -> Vc.assume (Theory.make_validity ctx.theory ty entry))
      check_params
  in
  let expected_req_vc =
    match expected_cb with
    | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback)) ->
        let base_ctx =
          Spec.bind_clauses ctx.theory clauses ~substitution:clause_sub ~entries:call_entries
            ~exits:call_entries ~result:None ()
        in
        assume_formulas
          (bind_callback_inputs base_ctx cb.inputs bound_params ~use_exit:false)
          cb.requires
    | None -> []
  in
  let req_checks_vc = check_actual_requires check_params in
  let ens_checks_vc =
    match expected_cb with
    | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback))
      when cb.ensures <> [] ->
        let base_ctx =
          Spec.bind_clauses ctx.theory clauses ~substitution:clause_sub ~entries:call_entries
            ~exits:call_entries ~result:(Some chk_res) ()
        in
        let ens_ctx = bind_callback_inputs base_ctx cb.inputs bound_params ~use_exit:true in
        Vc.assume (Theory.make_validity ctx.theory output chk_res)
        @ assume_actual_ensures check_params chk_res
        @ List.concat_map
            (fun (ens : Mir.formula) ->
              let ev = Spec.eval ens_ctx ens in
              Vc.of_evaluated ev
              @ Vc.assert_check
                  (Vc.make_check ~cited:(clauses.callee.key, ens.origin) location
                     (Callback_promise { promise = Env.quote clauses.callee ens.origin; unpromised })
                     ev.term))
            cb.ensures
    | _ -> []
  in
  if req_checks_vc = [] && ens_checks_vc = [] then []
  else Vc.scope (valid_inputs_vc @ expected_req_vc @ req_checks_vc @ ens_checks_vc)

let verify_lambda ~lower_statements (ctx : Lower_state.context) (enclosing_store : Store.t)
    ~body_index ~captures ~lam_ty ~lam_term ~cb_opt ~lam_origin : Vc.block =
  let env = Theory.env ctx.theory in
  let symbols = Theory.symbols ctx.theory in
  let location = Env.locate env ctx.source lam_origin in
  if body_index >= Array.length ctx.lambdas then
    Env.raise_unsupported location Unreadable_function_value;
  let lambda_body = ctx.lambdas.(body_index) in
  let lambda_uses, lambda_inputs, lambda_output, lambda_costs =
    match lam_ty with
    | Types.Function { uses; inputs; output; costs; _ } -> (uses, inputs, output, costs)
    | _ -> (env.available, [], Option.value lambda_body.value_type ~default:Types.unit, [])
  in
  let no_alloc_vc =
    if
      (not ctx.is_ghost)
      && Types.states_no_allocation lambda_costs
      && Mir.Call_edges.body_may_abort
           { interface = env.lookups.interface; mir = env.lookups.mir }
           ctx.substitution ~lambdas:ctx.lambdas lambda_body ~may_abort:env.lookups.may_abort
    then
      Vc.assert_check
        (Vc.make_check location (May_not_return_under_no_allocation This_lambda)
           (Logic.Boolean false))
    else []
  in
  let lambda_theory = Theory.with_available ctx.theory lambda_uses in
  let promised =
    List.filter_map
      (fun (cost : Types.cost) ->
        let counting : Costs.counting =
          match cost.bound with
          | Order_of -> Units
          | No_more_than _ -> At_most
          | Exactly_cost _ -> Exactly
        in
        match cost.resource with
        | Metric metric ->
            Some
              ({ Costs.resource = Metric metric; counting; amortized = cost.amortized }, cost.bound)
        | Calls _ -> None)
      lambda_costs
  in
  let operand_counters =
    List.filter_map
      (fun metric ->
        let counter = Costs.make_operand_counter metric in
        let is_counted =
          List.exists
            (fun ((enclosing : Costs.counter), _) -> enclosing.resource = counter.resource)
            enclosing_store.costs.spent
        in
        if is_counted && Option.is_none (Costs.find_stated_operand lambda_costs metric) then
          Some (metric, counter)
        else None)
      Language.Metric.all
  in
  let param_entries =
    List.mapi
      (fun index param_local ->
        let info = lambda_body.locals.(param_local) in
        let ty = Encoding.substitute_type env ctx.substitution info.type_ in
        let mode =
          match List.nth_opt lambda_inputs index with
          | Some (mode, _) -> mode
          | None -> ( match info.kind with Source { mode; _ } -> mode | _ -> Language.Mode.Read)
        in
        let key = Locals.make_key lambda_body.locals param_local in
        let term = Logic.Symbol (Symbols.fresh symbols "lam_param" (Encoding.sort_of ty)) in
        (mode, key, ty, term))
      lambda_body.parameters
  in
  let param_vc, lam_store =
    List.fold_left
      (fun (vc, acc) (_, key, ty, term) ->
        ( vc @ Vc.assume (Theory.make_validity lambda_theory ty term),
          Store.note_valid (Store.bind acc key ty term) ty term ))
      ([], bind_captures captures)
      param_entries
  in
  let lam_store = Store.snapshot_old lam_store in
  let lam_counter_sources =
    List.map
      (fun (_, (counter : Costs.counter)) ->
        let is_conditional =
          List.for_all
            (fun ((enclosing : Costs.counter), _) ->
              enclosing.resource <> counter.resource
              || Store.is_conditional_counter enclosing_store counter)
            enclosing_store.costs.spent
        in
        (counter, if is_conditional then env.condition else []))
      operand_counters
    @ List.map (fun (counter, _) -> (counter, [])) promised
    @ Charges.list_loop_counters (Theory.env lambda_theory) lam_store.locals lambda_body
  in
  let lam_store = Store.init_costs lam_store lam_counter_sources in
  let lam_charges =
    Charges.create_tracker lambda_theory ~substitution:ctx.substitution ~locals:lam_store.locals
      ~promises:[] ~body:(Some lambda_body)
  in
  let lam_mark = Symbols.mark symbols in
  let rec_mark = Theory.count_recursive_costs_assumed lambda_theory in
  let cb_req_vc =
    match cb_opt with
    | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback)) ->
        let base_ctx =
          Spec.bind_clauses lambda_theory clauses ~substitution:clause_sub ~entries:call_entries
            ~exits:call_entries ~result:None ()
        in
        let params = List.map (fun (_, _, ty, term) -> (ty, term, None)) param_entries in
        assume_formulas (bind_callback_inputs base_ctx cb.inputs params ~use_exit:false) cb.requires
    | None -> []
  in
  let lam_ctx : Lower_state.context =
    {
      ctx with
      theory = lambda_theory;
      charges = Some lam_charges;
      termination = None;
      infos = lambda_body.locals;
      provided_mut = [];
    }
  in
  let lam_body_vc, (lam_body_out : Lower_state.outcome) =
    lower_statements lam_ctx lam_store lambda_body.code.statements
  in
  let check_lam_return (ret : Lower_state.return_exit) =
    let exit_store = ret.store in
    let ret_loc = Env.locate env ctx.source ret.origin in
    let ret_term = Option.value ret.value ~default:(Logic.Apply (Logic.Symbol.Unit, [])) in
    let ret_valid_vc, _ =
      Calls.assert_type_invariant lambda_theory exit_store ~location:ret_loc ~moment:Lambda_result
        lambda_output ret_term
    in
    let mut_valid_vc =
      List.concat_map
        (fun (mode, key, ty, _) ->
          if mode <> Language.Mode.Mut then []
          else
            match Locals.find_opt key exit_store.locals with
            | Some term ->
                fst
                  (Calls.assert_type_invariant lambda_theory exit_store ~location:ret_loc
                     ~moment:Lambda_mut_parameter ty term)
            | None -> [])
        param_entries
    in
    let cb_ens_vc =
      match cb_opt with
      | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback)) ->
          let base_ctx =
            Spec.bind_clauses lambda_theory clauses ~substitution:clause_sub ~entries:call_entries
              ~exits:call_entries ~result:(Some ret_term) ()
          in
          let params =
            List.map
              (fun (_, key, ty, entry_term) ->
                (ty, entry_term, Locals.find_opt key exit_store.locals))
              param_entries
          in
          let ens_ctx = bind_callback_inputs base_ctx cb.inputs params ~use_exit:true in
          List.concat_map
            (fun (ens : Mir.formula) ->
              let ev = Spec.eval ens_ctx ens in
              Vc.of_evaluated ev
              @ Vc.assert_check
                  (Vc.make_check ~cited:(clauses.callee.key, ens.origin) ret_loc
                     (Lambda_promise { promise = Env.quote clauses.callee ens.origin })
                     ev.term))
            cb.ensures
      | None -> []
    in
    let lam_cost_vc =
      List.concat_map
        (fun ((counter : Costs.counter), (bound : Types.cost_bound)) ->
          let spent = Store.lookup_spent exit_store counter in
          let goal =
            match bound with
            | Order_of -> Logic.less_equal spent (Costs.bound (Logic.int 1))
            | No_more_than limit -> Logic.less_equal spent (Logic.Integer limit)
            | Exactly_cost limit -> Logic.equal spent (Logic.Integer limit)
          in
          let counting : Catalog.Prover.counting =
            match counter.counting with Units | At_most -> Upper_bound | Exactly -> Exact
          in
          Vc.assert_check (Vc.make_check ret_loc (Lambda_cost { counting; type_ = lam_ty }) goal))
        promised
    in
    Vc.scope
      (Vc.assume_all ret.facts
      @ Vc.guard (Logic.conjunction ret.path)
      @ ret_valid_vc @ mut_valid_vc @ cb_ens_vc @ lam_cost_vc)
  in
  let lam_returns_vc = List.concat_map check_lam_return lam_body_out.returns in
  let lam_bound_vc =
    let exits = List.map (fun (ret : Lower_state.return_exit) -> ret.store) lam_body_out.returns in
    let facts = Vc.collect_assumptions (param_vc @ cb_req_vc @ lam_body_vc) in
    let varies = Symbols.mentions_fresh_since lam_mark in
    let bounds, bound_checks =
      List.fold_left
        (fun (bounds, checks) (metric, counter) ->
          let spent_list = List.map (fun s -> Store.lookup_spent s counter) exits in
          let most =
            match spent_list with
            | [] -> Costs.zero
            | first :: rest -> List.fold_left Logic.larger first rest
          in
          match Costs.find_cost_bound ~varies ~facts most with
          | Some bound ->
              let holds_when =
                if Store.is_conditional_counter lam_store counter then env.condition else []
              in
              let exit_checks =
                List.concat_map
                  (fun (ret : Lower_state.return_exit) ->
                    let spent = Store.lookup_spent ret.store counter in
                    Vc.scope
                      (Vc.assume_all ret.facts
                      @ Vc.guard (Logic.conjunction ret.path)
                      @ Vc.assert_check
                          (Vc.make_check ~holds_when location
                             (Lambda_call_above_bound { metric })
                             (Logic.less_equal spent bound))))
                  lam_body_out.returns
              in
              (bounds @ [ (metric, bound) ], checks @ exit_checks)
          | None -> (bounds, checks))
        ([], []) operand_counters
    in
    Theory.note_lambda_cost ctx.theory lam_term
      ~captures:(List.map (fun (cap_local, _, _, _) -> cap_local) captures)
      ~assumes_recursive_costs:(Theory.count_recursive_costs_assumed lambda_theory > rec_mark)
      ~bounds;
    bound_checks
  in
  let relation_vc =
    let q_params =
      List.mapi
        (fun idx (mode, key, ty, _) ->
          let var = Symbols.fresh_name symbols ("lam_in_" ^ string_of_int idx) in
          (mode, key, ty, var, Logic.Symbol var))
        param_entries
    in
    let q_mut_outs =
      List.filter_map
        (fun (mode, key, ty, _, _) ->
          if mode <> Language.Mode.Mut then None
          else
            let var = Symbols.fresh_name symbols "lam_mut_out" in
            Some (key, ty, var, Logic.Symbol var))
        q_params
    in
    let q_res_var = Symbols.fresh_name symbols "lam_res" in
    let q_res_term = Logic.Symbol q_res_var in
    let decls_before = List.length (Symbols.list_declarations symbols) in
    let rel_store =
      Store.snapshot_old
        (List.fold_left
           (fun acc (_, key, ty, _, term) -> Store.note_valid (Store.bind acc key ty term) ty term)
           (bind_captures captures) q_params)
    in
    let _, (rel_out : Lower_state.outcome) =
      lower_statements { lam_ctx with charges = None } rel_store lambda_body.code.statements
    in
    let local_constants =
      List.filter_map
        (function Logic.Constant (sym, sort) -> Some (sym, sort) | _ -> None)
        (List.drop decls_before (Symbols.list_declarations symbols))
    in
    let raw_rel_opt =
      match rel_out.returns with
      | [] -> None
      | returns ->
          Some
            (Logic.disjunction
               (List.map
                  (fun (ret : Lower_state.return_exit) ->
                    let ret_term =
                      Option.value ret.value ~default:(Logic.Apply (Logic.Symbol.Unit, []))
                    in
                    let mut_eqs =
                      List.map
                        (fun (key, _, _, out_term) ->
                          Logic.equal out_term
                            (Option.value (Locals.find_opt key ret.store.locals) ~default:out_term))
                        q_mut_outs
                    in
                    let res_eq =
                      if Types.equal lambda_output Types.unit then []
                      else [ Logic.equal q_res_term ret_term ]
                    in
                    Logic.conjunction (ret.path @ ret.facts @ mut_eqs @ res_eq))
                  returns))
    in
    match raw_rel_opt with
    | None -> []
    | Some raw_rel ->
        let renamed_locals =
          List.map
            (fun (sym, sort) -> (sym, Symbols.fresh_name symbols "lam_sk", sort))
            local_constants
        in
        let substituted_rel =
          if renamed_locals = [] then raw_rel
          else
            Logic.map_bottom_up
              (function
                | Logic.Symbol sym as term -> (
                    match List.find_opt (fun (orig, _, _) -> orig = sym) renamed_locals with
                    | Some (_, replacement, _) -> Logic.Symbol replacement
                    | None -> term)
                | term -> term)
              raw_rel
        in
        let closed_rel =
          match renamed_locals with
          | [] -> substituted_rel
          | locals ->
              Logic.Exists (List.map (fun (_, var, sort) -> (var, sort)) locals, substituted_rel)
        in
        let arg_specs =
          List.map
            (fun (mode, key, ty, _, in_term) ->
              let out_opt =
                List.find_map
                  (fun (m_key, _, _, out_term) -> if m_key = key then Some out_term else None)
                  q_mut_outs
              in
              (mode, ty, in_term, out_opt))
            q_params
        in
        let cb_ens_app =
          make_callback_ensures_term lam_term (Encoding.sort_of lam_ty) arg_specs lambda_output
            q_res_term
        in
        let all_binders =
          List.map (fun (_, _, ty, var, _) -> (var, Encoding.sort_of ty)) q_params
          @ List.map (fun (_, ty, var, _) -> (var, Encoding.sort_of ty)) q_mut_outs
          @
          if Types.equal lambda_output Types.unit then []
          else [ (q_res_var, Encoding.sort_of lambda_output) ]
        in
        let valid_inputs =
          Logic.conjunction
            (List.map (fun (_, _, ty, _, t) -> Theory.make_validity lambda_theory ty t) q_params)
        in
        let cb_ens_axiom =
          let body =
            if renamed_locals = [] && Env.remove_panic lambda_uses = Types.no_capabilities then
              Logic.(valid_inputs ==> equal cb_ens_app closed_rel)
            else Logic.( ==> ) cb_ens_app closed_rel
          in
          Logic.forall ~trigger:[ cb_ens_app ] (all_binders, body)
        in
        let apply_axioms =
          if q_mut_outs <> [] || Env.remove_panic lambda_uses <> Types.no_capabilities then []
          else
            let in_sorts = List.map (fun (_, _, ty, _, _) -> Encoding.sort_of ty) q_params in
            let out_sort = Encoding.sort_of lambda_output in
            let applied =
              Logic.Apply
                ( Logic.Symbol.Apply (in_sorts @ [ out_sort ]),
                  lam_term :: List.map (fun (_, _, _, _, t) -> t) q_params )
            in
            let apply_binders =
              List.map (fun (_, _, ty, var, _) -> (var, Encoding.sort_of ty)) q_params
            in
            let single_rel =
              Logic.map_bottom_up
                (fun term -> if term = q_res_term then applied else term)
                closed_rel
            in
            [
              Logic.forall ~trigger:[ applied ]
                (apply_binders, Logic.( ==> ) valid_inputs single_rel);
            ]
        in
        Vc.assume_all (cb_ens_axiom :: apply_axioms)
  in
  no_alloc_vc
  @ Vc.scope (param_vc @ cb_req_vc @ Vc.scope lam_body_vc @ lam_returns_vc @ lam_bound_vc)
  @ relation_vc

let verify_function_ref (ctx : Lower_state.context) ~path ~instantiation ~fn_ty ~fn_val ~cb_opt
    ~origin : Vc.block =
  let env = Theory.env ctx.theory in
  let symbols = Theory.symbols ctx.theory in
  let location = Env.locate env ctx.source origin in
  let callee =
    Callee.resolve env ctx.substitution
      (Core.Function { path; instantiation })
      ~lends:None ~uses:Types.no_capabilities
  in
  let no_alloc_vc =
    match (callee.target, fn_ty) with
    | Callee.Definition definition, Types.Function fn_type
      when (not ctx.is_ghost)
           && Types.states_no_allocation fn_type.costs
           && Callee.may_abort env definition ->
        Vc.assert_check
          (Vc.make_check location (May_not_return_under_no_allocation (Named_function path))
             (Logic.Boolean false))
    | _ -> []
  in
  no_alloc_vc
  @
  match (callee.target, fn_ty) with
  | ( Callee.Definition ({ contract = Some contract; _ } as definition),
      Types.Function { inputs; output; _ } ) ->
      let entry_clauses = Contracts.select_precondition_clauses contract in
      let entry_sub = definition.substitution_of entry_clauses in
      let check_vc =
        check_contract_subtyping ctx ~location ~inputs ~output ~expected_cb:cb_opt
          ~unpromised:(Ensures_may_not_promise definition.path)
          ~check_actual_requires:(fun check_params ->
            let chk_entries = List.map (fun (idx, _, t, _) -> (idx, t)) check_params in
            let req_ctx =
              Spec.bind_clauses ctx.theory entry_clauses ~substitution:entry_sub
                ~entries:chk_entries ~exits:chk_entries ~result:None ()
            in
            let use : Catalog.Prover.function_use =
              if Option.is_some cb_opt then Passed_for_parameter else Used_as_value fn_ty
            in
            List.concat_map
              (fun (req : Mir.requirement) ->
                let ev = Spec.eval req_ctx req.clause in
                Vc.of_evaluated ev
                @ Vc.assert_check
                    (Vc.make_check
                       ~cited:(entry_clauses.callee.key, req.clause.origin)
                       location
                       (Function_requirement
                          {
                            function_ = Named_function definition.path;
                            use;
                            clause = Env.quote entry_clauses.callee req.clause.origin;
                          })
                       ev.term))
              entry_clauses.requires)
          ~assume_actual_ensures:(fun check_params chk_res ->
            let chk_entries = List.map (fun (idx, _, t, _) -> (idx, t)) check_params in
            let chk_exits =
              List.map (fun (idx, _, t, out) -> (idx, Option.value out ~default:t)) check_params
            in
            List.concat_map
              (fun (cls : Contracts.clauses) ->
                let ens_ctx =
                  Spec.bind_clauses ctx.theory cls ~substitution:(definition.substitution_of cls)
                    ~entries:chk_entries ~exits:chk_exits ~result:(Some chk_res) ()
                in
                List.concat_map
                  (fun (ens : Mir.formula) ->
                    try
                      let ev = Spec.eval ens_ctx ens in
                      Vc.assume_all ev.assumptions @ Vc.assume ev.term
                    with Env.Unsupported _ -> [])
                  cls.ensures)
              (Contracts.list_clause_sets contract))
      in
      let param_vars =
        List.mapi
          (fun idx (mode, ty) ->
            let var = Symbols.fresh_name symbols ("fn_arg_" ^ string_of_int idx) in
            let mut_out =
              if mode = Language.Mode.Mut then
                Some (Symbols.fresh_name symbols ("fn_mut_" ^ string_of_int idx))
              else None
            in
            (idx, mode, ty, var, Logic.Symbol var, mut_out))
          inputs
      in
      let res_var = Symbols.fresh_name symbols "fn_res" in
      let res_term = Logic.Symbol res_var in
      let entries = List.map (fun (idx, _, _, _, term, _) -> (idx, term)) param_vars in
      let exits =
        List.map
          (fun (idx, _, _, _, term, mut_out) ->
            (idx, Option.fold ~none:term ~some:(fun v -> Logic.Symbol v) mut_out))
          param_vars
      in
      let fn_ens_terms =
        List.concat_map
          (fun (clauses : Contracts.clauses) ->
            let ens_ctx =
              Spec.bind_clauses ctx.theory clauses
                ~substitution:(definition.substitution_of clauses)
                ~entries ~exits ~result:(Some res_term) ()
            in
            List.filter_map
              (fun (ens : Mir.formula) ->
                try
                  let ev = Spec.eval ens_ctx ens in
                  Some (Logic.conjunction (ev.assumptions @ [ ev.term ]))
                with Env.Unsupported _ -> None)
              clauses.ensures)
          (Contracts.list_clause_sets contract)
      in
      let arg_specs =
        List.map
          (fun (_, mode, ty, _, term, mut_out) ->
            (mode, ty, term, Option.map (fun v -> Logic.Symbol v) mut_out))
          param_vars
      in
      let cb_ens_app =
        make_callback_ensures_term fn_val (Encoding.sort_of fn_ty) arg_specs output res_term
      in
      let all_binders =
        List.concat_map
          (fun (_, _, ty, var, _, mut_out) ->
            let sort = Encoding.sort_of ty in
            match mut_out with Some mv -> [ (var, sort); (mv, sort) ] | None -> [ (var, sort) ])
          param_vars
        @ if Types.equal output Types.unit then [] else [ (res_var, Encoding.sort_of output) ]
      in
      let cb_ens_axiom =
        if fn_ens_terms = [] then []
        else
          [
            Logic.forall ~trigger:[ cb_ens_app ]
              (all_binders, Logic.( ==> ) cb_ens_app (Logic.conjunction fn_ens_terms));
          ]
      in
      let apply_axiom =
        if not contract.is_logic_function then []
        else
          let fn_sym =
            Logic.Symbol.Function
              { callee = definition.path; type_arguments = definition.type_arguments }
          in
          let can_call_sym =
            Logic.Symbol.Can_call
              { callee = definition.path; type_arguments = definition.type_arguments }
          in
          let in_sorts = List.map (fun (_, _, ty, _, _, _) -> Encoding.sort_of ty) param_vars in
          let out_sort = Encoding.sort_of output in
          Symbols.declare symbols (Logic.Function (fn_sym, in_sorts, out_sort));
          Symbols.declare symbols (Logic.Function (can_call_sym, in_sorts, Logic.Bool));
          Theory.ensure_contract_axiom ctx.theory definition contract fn_sym can_call_sym;
          let arg_terms = List.map (fun (_, _, _, _, t, _) -> t) param_vars in
          let applied =
            Logic.Apply (Logic.Symbol.Apply (in_sorts @ [ out_sort ]), fn_val :: arg_terms)
          in
          let binders =
            List.map (fun (_, _, ty, var, _, _) -> (var, Encoding.sort_of ty)) param_vars
          in
          let valid_inputs =
            Logic.conjunction
              (List.map
                 (fun (_, _, ty, _, t, _) -> Theory.make_validity ctx.theory ty t)
                 param_vars)
          in
          [
            Logic.forall ~trigger:[ applied ]
              ( binders,
                Logic.(
                  valid_inputs
                  ==> (equal applied (Logic.Apply (fn_sym, arg_terms))
                      &&& Apply (can_call_sym, arg_terms))) );
          ]
      in
      check_vc @ Vc.assume_all (cb_ens_axiom @ apply_axiom)
  | _ -> []

let verify_callback_arguments ~lower_statements (ctx : Lower_state.context) (store : Store.t)
    (callee : Callee.t) (call : Mir.call) (values : Calls.passed list) : Vc.block =
  let env = Theory.env ctx.theory in
  match callee.target with
  | Callee.Definition ({ contract = Some contract; _ } as definition) ->
      let call_entries = List.map (fun (p : Calls.passed) -> (p.position, p.term)) values in
      let find_cb_for position =
        List.find_map
          (fun (clauses : Contracts.clauses) ->
            Option.map
              (fun cb -> (clauses, definition.substitution_of clauses, call_entries, cb))
              (List.assoc_opt position clauses.callbacks))
          (Contracts.list_clause_sets contract)
      in
      List.concat_map
        (fun ((position, (argument : Mir.argument)), (passed : Calls.passed)) ->
          let knowledge =
            match argument.value with
            | Use { place = { root = Local local; projections = [] }; _ }
            | Take { place = { root = Local local; projections = [] }; _ }
            | Borrow { place = { root = Local local; projections = [] }; _ } ->
                Store.find_callable store (Locals.make_key ctx.infos local)
            | _ -> None
          in
          let cb_opt = find_cb_for position in
          match (argument.function_, knowledge) with
          | Some (Lambda_expression { body; origin; type_ }), knowledge ->
              let captures =
                match knowledge with Some (Lambda_body { captures; _ }) -> captures | _ -> []
              in
              let lam_ty = Encoding.substitute_type env ctx.substitution type_ in
              verify_lambda ~lower_statements ctx store ~body_index:body ~captures ~lam_ty
                ~lam_term:passed.term ~cb_opt ~lam_origin:origin
          | Some (Function_reference { path; origin }), knowledge ->
              let instantiation, fn_ty =
                match knowledge with
                | Some (Named_function { instantiation; type_; _ }) -> (instantiation, type_)
                | _ -> ({ type_arguments = []; capability_arguments = [] }, passed.type_)
              in
              verify_function_ref ctx ~path ~instantiation ~fn_ty ~fn_val:passed.term ~cb_opt
                ~origin
          | None, Some (Lambda_body { body; captures; type_ }) ->
              verify_lambda ~lower_statements ctx store ~body_index:body ~captures ~lam_ty:type_
                ~lam_term:passed.term ~cb_opt ~lam_origin:call.origin
          | None, Some (Named_function { path; instantiation; type_ }) ->
              verify_function_ref ctx ~path ~instantiation ~fn_ty:type_ ~fn_val:passed.term ~cb_opt
                ~origin:call.origin
          | None, knowledge -> (
              match (cb_opt, passed.type_) with
              | Some expected_cb, Types.Function { inputs; output; _ } ->
                  let location = Env.locate env ctx.source call.origin in
                  let arg_cb_opt =
                    match knowledge with
                    | Some (Callback_parameter { name; contract = arg_cb }) -> Some (name, arg_cb)
                    | _ -> None
                  in
                  let arg_base =
                    Store.to_spec_context ctx.theory ~source:ctx.source
                      ~substitution:ctx.substitution store
                  in
                  let to_bound params = List.map (fun (_, ty, e, o) -> (ty, e, o)) params in
                  check_contract_subtyping ctx ~location ~inputs ~output
                    ~expected_cb:(Some expected_cb)
                    ~unpromised:
                      (match arg_cb_opt with
                      | Some (arg_name, _) -> Type_may_not_promise arg_name
                      | None -> Nothing_promises)
                    ~check_actual_requires:(fun check_params ->
                      match arg_cb_opt with
                      | None -> []
                      | Some (arg_name, arg_cb) ->
                          let arg_req_ctx =
                            bind_callback_inputs arg_base arg_cb.inputs (to_bound check_params)
                              ~use_exit:false
                          in
                          List.concat_map
                            (fun (req : Mir.formula) ->
                              let ev = Spec.eval arg_req_ctx req in
                              Vc.of_evaluated ev
                              @ Vc.assert_check
                                  (Vc.make_check location
                                     (Function_requirement
                                        {
                                          function_ = Callback_parameter arg_name;
                                          use = Passed_for_parameter;
                                          clause = Env.quote ctx.source req.origin;
                                        })
                                     ev.term))
                            arg_cb.requires)
                    ~assume_actual_ensures:(fun check_params chk_res ->
                      match arg_cb_opt with
                      | None -> []
                      | Some (_, arg_cb) ->
                          let arg_ens_ctx =
                            bind_callback_inputs
                              { arg_base with result = Some chk_res }
                              arg_cb.inputs (to_bound check_params) ~use_exit:true
                          in
                          assume_formulas arg_ens_ctx arg_cb.ensures)
              | _ -> []))
        (List.combine (List.mapi (fun i a -> (i, a)) call.arguments) values)
  | _ -> []

let lower_indirect_call (ctx : Lower_state.context) (store : Store.t) ~(callee : Callee.t)
    ~callee_op ~origin ~result_type ~declared_result_type (values : Calls.passed list) :
    Vc.block * Store.t * Logic.term =
  let env = Theory.env ctx.theory in
  let location = Env.locate env ctx.source origin in
  let callee_vc, callee_term = Lower_state.read_operand ctx store callee_op in
  let callee_ty =
    Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type callee_op)
  in
  let callback_entry =
    match callee_op with
    | Use { place = { root = Local local; projections = [] }; _ }
    | Borrow { place = { root = Local local; projections = [] }; _ }
    | Take { place = { root = Local local; projections = [] }; _ } ->
        let key = Locals.make_key ctx.infos local in
        List.find_opt (fun (cb_key, _, _) -> cb_key = key) ctx.callbacks
    | _ -> None
  in
  let cb_base =
    Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution store
  in
  let cb_req_vc =
    match callback_entry with
    | Some (_, cb_name, cb) ->
        let params = List.map (fun (p : Calls.passed) -> (p.type_, p.term, None)) values in
        let req_ctx = bind_callback_inputs cb_base cb.inputs params ~use_exit:false in
        List.concat_map
          (fun (req : Mir.formula) ->
            let ev = Spec.eval req_ctx req in
            Vc.of_evaluated ev
            @ Vc.assert_check
                (Vc.make_check location
                   (Callback_precondition
                      {
                        clause = Env.quote ctx.source req.origin;
                        call = { at = location; callee = None };
                        name = cb_name;
                      })
                   ev.term))
          cb.requires
    | None -> []
  in
  let has_mut =
    List.exists (fun (passed : Calls.passed) -> passed.mode = Language.Mode.Mut) values
  in
  let havoc_vc, finalize_muts, store, written =
    Calls.havoc_mut ctx.theory store values ~list_modified:(fun _ -> None)
  in
  let exit_values =
    List.map
      (fun (p : Calls.passed) ->
        (p.position, Option.value (List.assoc_opt p.position written) ~default:p.term))
      values
  in
  let result =
    if has_mut || Env.remove_panic callee.uses <> Types.no_capabilities then
      Logic.Symbol
        (Symbols.fresh (Theory.symbols ctx.theory) "cb_result" (Encoding.sort_of result_type))
    else
      let arg_sorts = List.map (fun (p : Calls.passed) -> Encoding.sort_of p.type_) values in
      let apply_sym = Logic.Symbol.Apply (arg_sorts @ [ Encoding.sort_of result_type ]) in
      Logic.Apply (apply_sym, callee_term :: List.map (fun (p : Calls.passed) -> p.term) values)
  in
  let cb_ens_vc =
    match callback_entry with
    | Some (_, _, cb) ->
        let params =
          List.map2
            (fun (p : Calls.passed) (_, exit_t) -> (p.type_, p.term, Some exit_t))
            values exit_values
        in
        let ens_ctx =
          bind_callback_inputs { cb_base with result = Some result } cb.inputs params ~use_exit:true
        in
        assume_formulas ens_ctx cb.ensures
    | None -> []
  in
  let cb_rel_vc =
    let arg_specs =
      List.map2
        (fun (p : Calls.passed) (_, exit_t) ->
          (p.mode, p.type_, p.term, if p.mode = Language.Mode.Mut then Some exit_t else None))
        values exit_values
    in
    Vc.assume
      (make_callback_ensures_term callee_term (Encoding.sort_of callee_ty) arg_specs result_type
         result)
  in
  let res_valid = Theory.make_validity ctx.theory result_type result in
  let fin_vc, after_cb_store = finalize_muts (Store.note_valid store result_type result) in
  let cost_vc, after_cb_store =
    match (ctx.charges, callee_ty) with
    | Some tracker, Types.Function fn_ty when not ctx.is_ghost ->
        Charges.spend_indirect_call tracker ~before:store ~after:after_cb_store ~location fn_ty
          callee_term (Calls.to_charge_passed values) ~changed:exit_values
          ~result_type:declared_result_type ~result
    | _ -> ([], after_cb_store)
  in
  ( callee_vc @ cb_req_vc @ havoc_vc @ Vc.assume res_valid @ cb_ens_vc @ cb_rel_vc @ fin_vc @ cost_vc,
    after_cb_store,
    result )
