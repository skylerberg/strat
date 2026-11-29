let extract_vc_relation ~return_marker (block : Vc.block) : Logic.term option =
  let rec walk hit_return assumes = function
    | [] -> if hit_return then Some (Logic.conjunction (List.rev assumes)) else None
    | Vc.Assume term :: rest ->
        if term = return_marker then walk true assumes rest
        else walk hit_return (term :: assumes) rest
    | Vc.Guard term :: rest -> walk hit_return (term :: assumes) rest
    | Vc.Assert _ :: rest -> walk hit_return assumes rest
    | Vc.Scope inner :: rest -> (
        match walk false [] inner with
        | Some inner_rel -> (
            match walk hit_return assumes rest with
            | Some rest_rel -> Some (Logic.( &&& ) inner_rel rest_rel)
            | None -> Some (Logic.conjunction (List.rev assumes @ [ inner_rel ])))
        | None -> walk hit_return assumes rest)
    | Vc.Branch arms :: rest -> (
        let arm_rels =
          List.filter_map
            (fun (arm : Vc.arm) ->
              match walk false [] arm.body with
              | Some body_rel -> Some (Logic.( &&& ) arm.guard body_rel)
              | None -> None)
            arms
        in
        match (arm_rels, walk hit_return [] rest) with
        | [], None -> None
        | [], Some rest_rel -> Some (Logic.conjunction (List.rev assumes @ [ rest_rel ]))
        | rels, None -> Some (Logic.conjunction (List.rev assumes @ [ Logic.disjunction rels ]))
        | rels, Some rest_rel ->
            Some (Logic.conjunction (List.rev assumes @ [ Logic.disjunction rels; rest_rel ])))
  in
  walk false [] block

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
    if (not ctx.is_ghost) && Types.states_no_allocation lambda_costs then
      let may_abort =
        Mir.Call_edges.body_may_abort
          { interface = env.lookups.interface; mir = env.lookups.mir }
          ctx.substitution ~lambdas:ctx.lambdas lambda_body ~may_abort:env.lookups.may_abort
      in
      if may_abort then
        Vc.assert_check
          (Vc.make_check location (May_not_return_under_no_allocation This_lambda)
             (Logic.Boolean false))
      else []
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
  let lam_store =
    List.fold_left
      (fun acc (cap_local, cap_ty, cap_term, is_valid) ->
        let key = Locals.Core_local cap_local in
        let acc = Store.bind acc key cap_ty cap_term in
        if is_valid then Store.note_valid acc cap_ty cap_term else acc)
      Store.empty captures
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
        let sym = Symbols.fresh symbols "lam_param" (Encoding.sort_of ty) in
        let term = Logic.Symbol sym in
        (param_local, mode, key, ty, sym, term))
      lambda_body.parameters
  in
  let param_vc, lam_store =
    List.fold_left
      (fun (vc, acc) (_, _, key, ty, _, term) ->
        let valid = Theory.make_validity lambda_theory ty term in
        (vc @ Vc.assume valid, Store.note_valid (Store.bind acc key ty term) ty term))
      ([], lam_store) param_entries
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
          Calls.bind_clauses_context lambda_theory clauses ~substitution:clause_sub
            ~entries:call_entries ~exits:call_entries ~result:None ()
        in
        let locals, types =
          List.fold_left
            (fun (locals, types) (cb_local, (_, _, _, ty, _, term)) ->
              let key = Locals.Core_local cb_local in
              (Locals.add key term locals, Locals.add key ty types))
            (base_ctx.locals, base_ctx.types)
            (List.combine
               (List.take (min (List.length cb.inputs) (List.length param_entries)) cb.inputs)
               (List.take (min (List.length cb.inputs) (List.length param_entries)) param_entries))
        in
        let req_ctx = { base_ctx with locals; types; old_locals = locals } in
        List.concat_map
          (fun (req : Mir.formula) ->
            let ev = Spec.eval req_ctx req in
            Vc.assume_all ev.assumptions @ Vc.assume ev.term)
          cb.requires
    | None -> []
  in
  let ret_paths = ref [] in
  let ret_stores = ref [] in
  let lam_on_return (exit_store : Store.t) returned return_origin =
    let ret_loc = Env.locate env ctx.source return_origin in
    let ret_term = Option.value returned ~default:(Logic.Apply (Logic.Symbol.Unit, [])) in
    let exit_muts =
      List.filter_map
        (fun (_, mode, key, ty, _, entry_term) ->
          if mode <> Language.Mode.Mut then None
          else
            let exit_term =
              Option.value (Locals.find_opt key exit_store.locals) ~default:entry_term
            in
            Some (key, ty, exit_term))
        param_entries
    in
    ret_paths := (exit_muts, ret_term) :: !ret_paths;
    ret_stores := exit_store :: !ret_stores;
    let ret_valid_vc =
      if
        Theory.has_invariants lambda_theory lambda_output
        && not (Store.is_known_valid exit_store lambda_output ret_term)
      then
        let goal, assumes =
          Theory.make_validity_with_assumptions lambda_theory ~includes_ranges:false lambda_output
            ret_term
        in
        match goal with
        | Logic.Boolean true -> []
        | goal ->
            Vc.assume_all assumes
            @ Vc.assert_check
                (Vc.make_check ret_loc
                   (Invariant_may_fail { type_ = lambda_output; moment = Lambda_result })
                   goal)
      else []
    in
    let mut_valid_vc =
      List.concat_map
        (fun (_, mode, key, ty, _, _) ->
          if mode <> Language.Mode.Mut || not (Theory.has_invariants lambda_theory ty) then []
          else
            match Locals.find_opt key exit_store.locals with
            | Some term when not (Store.is_known_valid exit_store ty term) -> (
                let goal, assumes =
                  Theory.make_validity_with_assumptions lambda_theory ~includes_ranges:false ty term
                in
                match goal with
                | Logic.Boolean true -> []
                | goal ->
                    Vc.assume_all assumes
                    @ Vc.assert_check
                        (Vc.make_check ret_loc
                           (Invariant_may_fail { type_ = ty; moment = Lambda_mut_parameter })
                           goal))
            | _ -> [])
        param_entries
    in
    let cb_ens_vc =
      match cb_opt with
      | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback)) ->
          let base_ctx =
            Calls.bind_clauses_context lambda_theory clauses ~substitution:clause_sub
              ~entries:call_entries ~exits:call_entries ~result:(Some ret_term) ()
          in
          let locals, old_locals, types =
            List.fold_left
              (fun (locals, old_locals, types) (cb_local, (_, _, key, ty, _, entry_term)) ->
                let cb_key = Locals.Core_local cb_local in
                let exit_term =
                  Option.value (Locals.find_opt key exit_store.locals) ~default:entry_term
                in
                ( Locals.add cb_key exit_term locals,
                  Locals.add cb_key entry_term old_locals,
                  Locals.add cb_key ty types ))
              (base_ctx.locals, base_ctx.old_locals, base_ctx.types)
              (List.combine
                 (List.take (min (List.length cb.inputs) (List.length param_entries)) cb.inputs)
                 (List.take (min (List.length cb.inputs) (List.length param_entries)) param_entries))
          in
          let ens_ctx = { base_ctx with locals; old_locals; types } in
          List.concat_map
            (fun (ens : Mir.formula) ->
              let ev = Spec.eval ens_ctx ens in
              Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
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
          Vc.assert_check
            (Vc.make_check ret_loc
               (Lambda_cost
                  {
                    counting =
                      (match counter.counting with
                      | Units | At_most -> Upper_bound
                      | Exactly -> Exact);
                    type_ = lam_ty;
                  })
               goal))
        promised
    in
    ret_valid_vc @ mut_valid_vc @ cb_ens_vc @ lam_cost_vc
  in
  let lam_ctx =
    {
      ctx with
      theory = lambda_theory;
      charges = Some lam_charges;
      termination = None;
      infos = lambda_body.locals;
      provided_mut = [];
      on_return = lam_on_return;
      on_yield = None;
      on_continue = None;
    }
  in
  let lam_body_vc, _ = lower_statements lam_ctx lam_store lambda_body.code.statements in
  let lam_bound_vc =
    let exits = List.rev !ret_stores in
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
                  (fun spent ->
                    Vc.assert_check
                      (Vc.make_check ~holds_when location
                         (Lambda_call_above_bound { metric })
                         (Logic.less_equal spent bound)))
                  spent_list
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
        (fun idx (_, mode, key, ty, _, _) ->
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
      List.fold_left
        (fun acc (cap_local, cap_ty, cap_term, is_valid) ->
          let key = Locals.Core_local cap_local in
          let acc = Store.bind acc key cap_ty cap_term in
          if is_valid then Store.note_valid acc cap_ty cap_term else acc)
        Store.empty captures
    in
    let rel_store =
      List.fold_left
        (fun acc (_, key, ty, _, term) -> Store.note_valid (Store.bind acc key ty term) ty term)
        rel_store q_params
    in
    let rel_store = Store.snapshot_old rel_store in
    let return_marker = Logic.Symbol (Symbols.fresh_name symbols "lam_return_marker") in
    let rel_on_return (exit_store : Store.t) returned _ =
      let ret_term = Option.value returned ~default:(Logic.Apply (Logic.Symbol.Unit, [])) in
      let mut_eqs =
        List.map
          (fun (key, _, _, out_term) ->
            let actual = Option.value (Locals.find_opt key exit_store.locals) ~default:out_term in
            Logic.equal out_term actual)
          q_mut_outs
      in
      let res_eq =
        if Types.equal lambda_output Types.unit then [] else [ Logic.equal q_res_term ret_term ]
      in
      Vc.assume return_marker @ Vc.assume (Logic.conjunction (mut_eqs @ res_eq))
    in
    let rel_ctx = { lam_ctx with charges = None; on_return = rel_on_return } in
    let rel_body_vc, _ = lower_statements rel_ctx rel_store lambda_body.code.statements in
    let new_decls =
      let all = Symbols.list_declarations symbols in
      List.drop decls_before all
    in
    let local_constants =
      List.filter_map
        (function Logic.Constant (sym, sort) -> Some (sym, sort) | _ -> None)
        new_decls
    in
    match extract_vc_relation ~return_marker rel_body_vc with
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
              (fun term ->
                match term with
                | Logic.Symbol sym -> (
                    match List.find_opt (fun (orig, _, _) -> orig = sym) renamed_locals with
                    | Some (_, replacement, _) -> Logic.Symbol replacement
                    | None -> term)
                | _ -> term)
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
        let is_deterministic =
          renamed_locals = [] && Env.remove_panic lambda_uses = Types.no_capabilities
        in
        let cb_ens_axiom =
          let body =
            if is_deterministic then
              let valid_inputs =
                Logic.conjunction
                  (List.map
                     (fun (_, _, ty, _, t) -> Theory.make_validity lambda_theory ty t)
                     q_params)
              in
              Logic.(valid_inputs ==> equal cb_ens_app closed_rel)
            else Logic.( ==> ) cb_ens_app closed_rel
          in
          Logic.forall ~trigger:[ cb_ens_app ] (all_binders, body)
        in
        let apply_axioms =
          let has_mut = q_mut_outs <> [] in
          if has_mut || Env.remove_panic lambda_uses <> Types.no_capabilities then []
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
            let valid_inputs =
              Logic.conjunction
                (List.map
                   (fun (_, _, ty, _, t) -> Theory.make_validity lambda_theory ty t)
                   q_params)
            in
            [
              Logic.forall ~trigger:[ applied ]
                (apply_binders, Logic.( ==> ) valid_inputs single_rel);
            ]
        in
        Vc.assume_all (cb_ens_axiom :: apply_axioms)
  in
  Vc.suppress_fixes (no_alloc_vc @ Vc.scope (param_vc @ cb_req_vc @ lam_body_vc @ lam_bound_vc))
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
            (idx, match mut_out with Some v -> Logic.Symbol v | None -> term))
          param_vars
      in
      let fn_req_ctx =
        Calls.bind_clauses_context ctx.theory entry_clauses ~substitution:entry_sub ~entries
          ~exits:entries ~result:None ()
      in
      let fn_ens_terms =
        List.concat_map
          (fun (clauses : Contracts.clauses) ->
            let sub = definition.substitution_of clauses in
            let ens_ctx =
              Calls.bind_clauses_context ctx.theory clauses ~substitution:sub ~entries ~exits
                ~result:(Some res_term) ()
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
      let check_vc =
        let check_params =
          List.mapi
            (fun idx (mode, ty) ->
              let sym =
                Symbols.fresh symbols ("fn_chk_" ^ string_of_int idx) (Encoding.sort_of ty)
              in
              let out_sym =
                if mode = Language.Mode.Mut then
                  Some
                    (Symbols.fresh symbols
                       ("fn_chk_out_" ^ string_of_int idx)
                       (Encoding.sort_of ty))
                else None
              in
              (idx, mode, ty, Logic.Symbol sym, Option.map (fun s -> Logic.Symbol s) out_sym))
            inputs
        in
        let chk_res = Logic.Symbol (Symbols.fresh symbols "fn_chk_res" (Encoding.sort_of output)) in
        let chk_entries = List.map (fun (idx, _, _, t, _) -> (idx, t)) check_params in
        let chk_exits =
          List.map (fun (idx, _, _, t, out) -> (idx, Option.value out ~default:t)) check_params
        in
        let valid_inputs_vc =
          List.concat_map
            (fun (_, _, ty, t, _) -> Vc.assume (Theory.make_validity ctx.theory ty t))
            check_params
        in
        let cb_req_vc =
          match cb_opt with
          | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback)) ->
              let base_ctx =
                Calls.bind_clauses_context ctx.theory clauses ~substitution:clause_sub
                  ~entries:call_entries ~exits:call_entries ~result:None ()
              in
              let locals, types =
                List.fold_left
                  (fun (locals, types) (cb_local, (_, _, ty, t, _)) ->
                    let key = Locals.Core_local cb_local in
                    (Locals.add key t locals, Locals.add key ty types))
                  (base_ctx.locals, base_ctx.types)
                  (List.combine
                     (List.take (min (List.length cb.inputs) (List.length check_params)) cb.inputs)
                     (List.take
                        (min (List.length cb.inputs) (List.length check_params))
                        check_params))
              in
              let r_ctx = { base_ctx with locals; types; old_locals = locals } in
              List.concat_map
                (fun (req : Mir.formula) ->
                  let ev = Spec.eval r_ctx req in
                  Vc.assume_all ev.assumptions @ Vc.assume ev.term)
                cb.requires
          | None -> []
        in
        let chk_fn_req_ctx =
          Calls.bind_clauses_context ctx.theory entry_clauses ~substitution:entry_sub
            ~entries:chk_entries ~exits:chk_entries ~result:None ()
        in
        let req_checks_vc =
          List.concat_map
            (fun (req : Mir.requirement) ->
              let ev = Spec.eval chk_fn_req_ctx req.clause in
              Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
              @ Vc.assert_check
                  (Vc.make_check
                     ~cited:(entry_clauses.callee.key, req.clause.origin)
                     location
                     (Function_requirement
                        {
                          function_ = Named_function definition.path;
                          use =
                            (if Option.is_some cb_opt then Passed_for_parameter
                             else Used_as_value fn_ty);
                          clause = Env.quote entry_clauses.callee req.clause.origin;
                        })
                     ev.term))
            entry_clauses.requires
        in
        let cb_ens_checks_vc =
          match cb_opt with
          | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback))
            when cb.ensures <> [] ->
              let fn_ens_assumes =
                List.concat_map
                  (fun (cls : Contracts.clauses) ->
                    let sub = definition.substitution_of cls in
                    let e_ctx =
                      Calls.bind_clauses_context ctx.theory cls ~substitution:sub
                        ~entries:chk_entries ~exits:chk_exits ~result:(Some chk_res) ()
                    in
                    List.concat_map
                      (fun (ens : Mir.formula) ->
                        try
                          let ev = Spec.eval e_ctx ens in
                          Vc.assume_all ev.assumptions @ Vc.assume ev.term
                        with Env.Unsupported _ -> [])
                      cls.ensures)
                  (Contracts.list_clause_sets contract)
              in
              let base_ctx =
                Calls.bind_clauses_context ctx.theory clauses ~substitution:clause_sub
                  ~entries:call_entries ~exits:call_entries ~result:(Some chk_res) ()
              in
              let locals, old_locals, types =
                List.fold_left
                  (fun (locals, old_locals, types) (cb_local, (_, _, ty, entry_t, exit_opt)) ->
                    let key = Locals.Core_local cb_local in
                    ( Locals.add key (Option.value exit_opt ~default:entry_t) locals,
                      Locals.add key entry_t old_locals,
                      Locals.add key ty types ))
                  (base_ctx.locals, base_ctx.old_locals, base_ctx.types)
                  (List.combine
                     (List.take (min (List.length cb.inputs) (List.length check_params)) cb.inputs)
                     (List.take
                        (min (List.length cb.inputs) (List.length check_params))
                        check_params))
              in
              let cb_ens_ctx = { base_ctx with locals; old_locals; types } in
              let ens_checks =
                List.concat_map
                  (fun (ens : Mir.formula) ->
                    let ev = Spec.eval cb_ens_ctx ens in
                    Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
                    @ Vc.assert_check
                        (Vc.make_check ~cited:(clauses.callee.key, ens.origin) location
                           (Callback_promise
                              {
                                promise = Env.quote clauses.callee ens.origin;
                                unpromised = Ensures_may_not_promise definition.path;
                              })
                           ev.term))
                  cb.ensures
              in
              Vc.assume (Theory.make_validity ctx.theory output chk_res)
              @ fn_ens_assumes @ ens_checks
          | _ -> []
        in
        if req_checks_vc = [] && cb_ens_checks_vc = [] then []
        else Vc.scope (valid_inputs_vc @ cb_req_vc @ req_checks_vc @ cb_ens_checks_vc)
      in
      let axioms_vc =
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
            let direct = Logic.Apply (fn_sym, arg_terms) in
            let binders =
              List.map (fun (_, _, ty, var, _, _) -> (var, Encoding.sort_of ty)) param_vars
            in
            let valid_inputs =
              Logic.conjunction
                (List.map
                   (fun (_, _, ty, _, t, _) -> Theory.make_validity ctx.theory ty t)
                   param_vars)
            in
            let _ = fn_req_ctx in
            [
              Logic.forall ~trigger:[ applied ]
                ( binders,
                  Logic.(
                    valid_inputs ==> (equal applied direct &&& Apply (can_call_sym, arg_terms))) );
            ]
        in
        Vc.assume_all (cb_ens_axiom @ apply_axiom)
      in
      check_vc @ axioms_vc
  | _ -> []

let check_callback_contract_subtyping (ctx : Lower_state.context) (store : Store.t) ~origin ~fn_ty
    ~arg_cb_opt ~expected_cb:(clauses, clause_sub, call_entries, (cb : Mir.callback)) : Vc.block =
  let env = Theory.env ctx.theory in
  let symbols = Theory.symbols ctx.theory in
  let location = Env.locate env ctx.source origin in
  match fn_ty with
  | Types.Function { inputs; output; _ } ->
      let check_params =
        List.mapi
          (fun idx (mode, ty) ->
            let sym = Symbols.fresh symbols ("cb_sub_" ^ string_of_int idx) (Encoding.sort_of ty) in
            let out_sym =
              if mode = Language.Mode.Mut then
                Some
                  (Symbols.fresh symbols ("cb_sub_out_" ^ string_of_int idx) (Encoding.sort_of ty))
              else None
            in
            (mode, ty, Logic.Symbol sym, Option.map (fun s -> Logic.Symbol s) out_sym))
          inputs
      in
      let chk_res = Logic.Symbol (Symbols.fresh symbols "cb_sub_res" (Encoding.sort_of output)) in
      let valid_inputs_vc =
        List.concat_map
          (fun (_, ty, t, _) -> Vc.assume (Theory.make_validity ctx.theory ty t))
          check_params
      in
      let base_req_ctx =
        Calls.bind_clauses_context ctx.theory clauses ~substitution:clause_sub ~entries:call_entries
          ~exits:call_entries ~result:None ()
      in
      let bind_inputs base (target_inputs : Core.local list) ~use_exit =
        let count = min (List.length target_inputs) (List.length check_params) in
        let locals, old_locals, types =
          List.fold_left
            (fun (locals, old_locals, types) (cb_local, (_, ty, entry_t, exit_opt)) ->
              let key = Locals.Core_local cb_local in
              let cur_t = if use_exit then Option.value exit_opt ~default:entry_t else entry_t in
              ( Locals.add key cur_t locals,
                Locals.add key entry_t old_locals,
                Locals.add key ty types ))
            (base.Spec.locals, base.old_locals, base.types)
            (List.combine (List.take count target_inputs) (List.take count check_params))
        in
        { base with locals; old_locals; types }
      in
      let expected_req_ctx = bind_inputs base_req_ctx cb.inputs ~use_exit:false in
      let expected_req_vc =
        List.concat_map
          (fun (req : Mir.formula) ->
            let ev = Spec.eval expected_req_ctx req in
            Vc.assume_all ev.assumptions @ Vc.assume ev.term)
          cb.requires
      in
      let arg_req_checks_vc, arg_ens_assumes_vc, unpromised =
        match arg_cb_opt with
        | Some (arg_name, (arg_cb : Mir.callback)) ->
            let arg_base =
              Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution
                store
            in
            let arg_req_ctx = bind_inputs arg_base arg_cb.inputs ~use_exit:false in
            let req_checks =
              List.concat_map
                (fun (req : Mir.formula) ->
                  let ev = Spec.eval arg_req_ctx req in
                  Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
                  @ Vc.assert_check
                      (Vc.make_check location
                         (Function_requirement
                            {
                              function_ = Callback_parameter arg_name;
                              use = Passed_for_parameter;
                              clause = Env.quote ctx.source req.origin;
                            })
                         ev.term))
                arg_cb.requires
            in
            let arg_ens_ctx =
              bind_inputs { arg_base with result = Some chk_res } arg_cb.inputs ~use_exit:true
            in
            let ens_assumes =
              List.concat_map
                (fun (ens : Mir.formula) ->
                  let ev = Spec.eval arg_ens_ctx ens in
                  Vc.assume_all ev.assumptions @ Vc.assume ev.term)
                arg_cb.ensures
            in
            (req_checks, ens_assumes, Catalog.Prover.Type_may_not_promise arg_name)
        | None -> ([], [], Catalog.Prover.Nothing_promises)
      in
      let expected_ens_checks_vc =
        if cb.ensures = [] then []
        else
          let base_ens_ctx =
            Calls.bind_clauses_context ctx.theory clauses ~substitution:clause_sub
              ~entries:call_entries ~exits:call_entries ~result:(Some chk_res) ()
          in
          let expected_ens_ctx = bind_inputs base_ens_ctx cb.inputs ~use_exit:true in
          Vc.assume (Theory.make_validity ctx.theory output chk_res)
          @ arg_ens_assumes_vc
          @ List.concat_map
              (fun (ens : Mir.formula) ->
                let ev = Spec.eval expected_ens_ctx ens in
                Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
                @ Vc.assert_check
                    (Vc.make_check ~cited:(clauses.callee.key, ens.origin) location
                       (Callback_promise
                          { promise = Env.quote clauses.callee ens.origin; unpromised })
                       ev.term))
              cb.ensures
      in
      if arg_req_checks_vc = [] && expected_ens_checks_vc = [] then []
      else Vc.scope (valid_inputs_vc @ expected_req_vc @ arg_req_checks_vc @ expected_ens_checks_vc)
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
          | Some (Lambda_expression { body; origin; type_ }), Some (Lambda_body { captures; _ }) ->
              let lam_ty = Encoding.substitute_type env ctx.substitution type_ in
              verify_lambda ~lower_statements ctx store ~body_index:body ~captures ~lam_ty
                ~lam_term:passed.term ~cb_opt ~lam_origin:origin
          | Some (Lambda_expression { body; origin; type_ }), _ ->
              let lam_ty = Encoding.substitute_type env ctx.substitution type_ in
              verify_lambda ~lower_statements ctx store ~body_index:body ~captures:[] ~lam_ty
                ~lam_term:passed.term ~cb_opt ~lam_origin:origin
          | ( Some (Function_reference { path; origin }),
              Some (Named_function { instantiation; type_; _ }) ) ->
              verify_function_ref ctx ~path ~instantiation ~fn_ty:type_ ~fn_val:passed.term ~cb_opt
                ~origin
          | Some (Function_reference { path; origin }), _ ->
              verify_function_ref ctx ~path
                ~instantiation:{ type_arguments = []; capability_arguments = [] }
                ~fn_ty:passed.type_ ~fn_val:passed.term ~cb_opt ~origin
          | None, Some (Lambda_body { body; captures; type_ }) ->
              verify_lambda ~lower_statements ctx store ~body_index:body ~captures ~lam_ty:type_
                ~lam_term:passed.term ~cb_opt ~lam_origin:call.origin
          | None, Some (Named_function { path; instantiation; type_ }) ->
              verify_function_ref ctx ~path ~instantiation ~fn_ty:type_ ~fn_val:passed.term ~cb_opt
                ~origin:call.origin
          | None, Some (Callback_parameter { name; contract = arg_cb }) -> (
              match cb_opt with
              | Some expected_cb ->
                  check_callback_contract_subtyping ctx store ~origin:call.origin
                    ~fn_ty:passed.type_
                    ~arg_cb_opt:(Some (name, arg_cb))
                    ~expected_cb
              | None -> [])
          | None, (Some Unknown_callable | None) -> (
              match cb_opt with
              | Some expected_cb ->
                  check_callback_contract_subtyping ctx store ~origin:call.origin
                    ~fn_ty:passed.type_ ~arg_cb_opt:None ~expected_cb
              | None -> []))
        (List.combine (List.mapi (fun i a -> (i, a)) call.arguments) values)
  | _ -> []
