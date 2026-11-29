let bind_callback_inputs (base : Spec.context) (target_inputs : Core.local list)
    (params : (Types.ty * Logic.term * Logic.term option) list) ~use_exit : Spec.context =
  let count = min (List.length target_inputs) (List.length params) in
  let locals, old_locals, types =
    List.fold_left
      (fun (locals, old_locals, types) (cb_local, (ty, entry_term, exit_opt)) ->
        let key = Locals.Core_local cb_local in
        let current = if use_exit then Option.value exit_opt ~default:entry_term else entry_term in
        (Locals.add key current locals, Locals.add key entry_term old_locals, Locals.add key ty types))
      (base.locals, base.old_locals, base.types)
      (List.combine (List.take count target_inputs) (List.take count params))
  in
  { base with locals; old_locals; types }

let assume_formulas vc ctx (formulas : Mir.formula list) =
  List.iter
    (fun (formula : Mir.formula) ->
      let ev = Spec.eval ctx formula in
      Vc.emit_notes vc ev.notes;
      Vc.emit_assumes vc ev.assumptions;
      Vc.emit_assume vc ev.term)
    formulas

let make_callback_ensures_term callee_term callee_sort arg_modes_and_types result_type result_term =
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
  Logic.Apply
    ( Logic.Symbol.Callback_ensures
        (callee_sort :: (interleaved_sorts @ [ Encoding.sort_of result_type ])),
      callee_term :: (interleaved_terms @ [ result_term ]) )

let fresh_valid_term vc env symbols label ty =
  let ty = Types.erase_views ty in
  let term = Logic.Symbol (Symbols.fresh symbols label (Encoding.sort_of ty)) in
  Vc.emit_assume vc (Encoding.make_in_range ty term);
  Vc.emit_assume vc (Validity_theory.make_valid_term env ty term);
  (ty, term)

let havoc_callback_mut vc env symbols ~list_modified pos ty entry =
  let fresh_part ~is_elements part_ty old_part =
    let next = Logic.Symbol (Symbols.fresh symbols "cb_out" (Encoding.sort_of part_ty)) in
    if is_elements then
      (match (Sequences.model_of env part_ty old_part, Sequences.model_of env part_ty next) with
      | Some (elem, old_model), Some (_, new_model) ->
          Vc.emit_assume vc
            (Logic.equal (Sequences.make_length elem new_model) (Sequences.make_length elem old_model))
      | _ -> ());
    next
  in
  let exit_term =
    match list_modified pos with
    | Some parts ->
        List.fold_left
          (fun cur (part : Types.modified) ->
            match Encoding.replace_part env ty cur part.field_path (fresh_part ~is_elements:part.is_elements) with
            | Some updated -> updated
            | None -> fresh_part ~is_elements:part.is_elements ty cur)
          entry parts
    | None -> fresh_part ~is_elements:false ty entry
  in
  Vc.emit_assume vc (Encoding.make_in_range ty exit_term);
  Vc.emit_assume vc (Validity_theory.make_valid_term env ty exit_term);
  exit_term

let check_contract_subtyping vc (ctx : Places.context) ~location ~inputs ~output ~expected_cb
    ~list_modified ~check_actual_requires ~assume_actual_ensures ~unpromised =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  Vc.emit_scope vc (fun inner ->
      let fresh_inputs =
        List.mapi
          (fun i (mode, ty) ->
            let ty, term = fresh_valid_term inner env symbols ("cb_in_" ^ string_of_int i) ty in
            (mode, ty, term))
          inputs
      in
      let expected_params = List.map (fun (_, ty, term) -> (ty, term, None)) fresh_inputs in
      Option.iter
        (fun (clauses, sub, outer_entries, (cb : Mir.callback)) ->
          let base =
            Spec.bind_clauses ctx.runner clauses ~substitution:sub ~entries:outer_entries
              ~exits:outer_entries ~result:None ()
          in
          assume_formulas inner (bind_callback_inputs base cb.inputs expected_params ~use_exit:false) cb.requires)
        expected_cb;
      check_actual_requires inner fresh_inputs;
      Option.iter
        (fun (clauses, sub, outer_entries, (cb : Mir.callback)) ->
          if cb.ensures <> [] then (
            let exit_params =
              List.mapi
                (fun pos (mode, ty, entry) ->
                  match mode with
                  | Language.Mode.Mut ->
                      (mode, ty, entry, Some (havoc_callback_mut inner env symbols ~list_modified pos ty entry))
                  | Read | Own -> (mode, ty, entry, None))
                fresh_inputs
            in
            let res_ty, res_term = fresh_valid_term inner env symbols "cb_res" output in
            assume_actual_ensures inner exit_params res_ty res_term;
            let base =
              Spec.bind_clauses ctx.runner clauses ~substitution:sub ~entries:outer_entries
                ~exits:outer_entries ~result:(Some res_term) ()
            in
            let ens_ctx =
              bind_callback_inputs base cb.inputs
                (List.map (fun (_, ty, entry, exit_opt) -> (ty, entry, exit_opt)) exit_params)
                ~use_exit:true
            in
            List.iter
              (fun (ens : Mir.formula) ->
                let ev = Spec.eval ens_ctx ens in
                Vc.emit_evaluated inner ev;
                Vc.emit_assert inner
                  (Vc.make_check ~cited:(clauses.callee.key, ens.origin) location
                     (Callback_promise { promise = Env.quote clauses.callee ens.origin; unpromised })
                     ev.term))
              cb.ensures))
        expected_cb)

let verify_lambda ~lower_statements vc (ctx : Places.context) (enclosing_store : Store.t)
    ~body_index ~captures ~lam_ty ~lam_term ~cb_opt ~lam_origin =
  if body_index >= Array.length ctx.lambdas then ()
  else
    let lambda_body = ctx.lambdas.(body_index) in
    let env = ctx.runner.env and symbols = ctx.runner.symbols in
    let location = Env.locate env ctx.source lam_origin in
    let fn_type_opt = match lam_ty with Types.Function ft -> Some ft | _ -> None in
    let lam_uses = match fn_type_opt with Some ft -> ft.uses | None -> Types.no_capabilities in
    let lam_available =
      Conditions.decide_available env.lookups ~current:env.current ~condition:env.condition lam_uses
    in
    let lam_runner = Spec.with_available ctx.runner lam_available in
    let lam_env = lam_runner.env in
    if
      env.condition = []
      && (match fn_type_opt with Some ft -> Types.states_no_allocation ft.costs | None -> false)
      && Mir.Call_edges.body_may_abort
           { interface = env.lookups.interface; mir = env.lookups.mir }
           ctx.substitution ~lambdas:ctx.lambdas lambda_body ~may_abort:env.lookups.may_abort
    then
      Vc.emit_assert vc
        (Vc.make_check location (May_not_return_under_no_allocation This_lambda) (Logic.Boolean false));
    let cap_store =
      List.fold_left
        (fun acc (cap_local, cap_ty, cap_term, is_valid) ->
          let acc = Store.bind acc (Locals.Core_local cap_local) cap_ty cap_term in
          if is_valid then Store.note_valid acc cap_ty cap_term else acc)
        Store.empty captures
    in
    let lam_mark = Symbols.mark symbols in
    let pre_vc, (lam_store, param_entries) =
      Vc.build (fun pre ->
          let lam_store, param_entries =
            List.fold_left
              (fun (s, entries) param_local ->
                let info = lambda_body.locals.(param_local) in
                let ty = Encoding.substitute_type lam_env ctx.substitution info.type_ in
                let key = Locals.make_key lambda_body.locals param_local in
                let mode =
                  match info.kind with Source { mode; _ } -> mode | Temporary | Lent _ -> Read
                in
                let ty, term = fresh_valid_term pre lam_env symbols "lam_param" ty in
                (Store.note_valid (Store.bind s key ty term) ty term, entries @ [ (key, mode, ty, term) ]))
              (cap_store, []) lambda_body.parameters
          in
          let lam_store = Store.snapshot_old lam_store in
          Option.iter
            (fun (clauses, sub, outer_entries, (cb : Mir.callback)) ->
              let base =
                Spec.bind_clauses lam_runner clauses ~substitution:sub ~entries:outer_entries
                  ~exits:outer_entries ~result:None ()
              in
              let params = List.map (fun (_, _, ty, term) -> (ty, term, None)) param_entries in
              assume_formulas pre (bind_callback_inputs base cb.inputs params ~use_exit:false) cb.requires)
            cb_opt;
          (lam_store, param_entries))
    in
    let fn_costs = match fn_type_opt with Some ft -> ft.costs | None -> [] in
    let promised =
      List.filter_map
        (fun (c : Types.cost) ->
          match (c.resource, c.bound) with
          | Types.Metric metric, ((No_more_than _ | Exactly_cost _) as b) ->
              let counting = match b with Exactly_cost _ -> Costs.Exactly | _ -> At_most in
              Some ({ Costs.resource = Metric metric; counting; amortized = c.amortized }, b)
          | _ -> None)
        fn_costs
    in
    let operand_counters =
      List.filter_map
        (fun metric ->
          if Costs.find_stated_operand fn_costs metric = None then
            Some (metric, Costs.make_operand_counter metric)
          else None)
        [ Language.Metric.Time; Allocations; Allocated_bytes ]
    in
    let loop_counters = Cost_promises.list_loop_counters lam_env lam_store.locals lambda_body in
    let lam_store =
      Store.init_costs lam_store
        (List.map (fun (c, _) -> (c, [])) promised
        @ List.map (fun (_, c) -> (c, [])) operand_counters
        @ loop_counters)
    in
    let lam_tracker =
      Charges.create_tracker lam_runner ~lambda_costs:ctx.lambda_costs ~substitution:ctx.substitution
        ~locals:lam_store.locals ~promises:[] ~body:(Some lambda_body)
    in
    let out_ty_opt =
      Option.map (fun (ft : Types.function_type) -> Encoding.substitute_type lam_env ctx.substitution ft.output)
        fn_type_opt
    in
    let rec_mark = Charges.count_recursive_costs_assumed lam_tracker in
    let recorded_returns = ref [] in
    let on_return inner ret_store ret_val ret_origin =
      let ret_loc = Env.locate lam_env ctx.source ret_origin in
      recorded_returns := (ctx.path, ret_store) :: !recorded_returns;
      Vc.emit_scope inner (fun b ->
          (match (ret_val, out_ty_opt) with
          | Some term, Some out_ty ->
              ignore
                (Calls.assert_type_invariant ~includes_ranges:true b lam_runner ret_store
                   ~location:ret_loc ~moment:Returned_value out_ty term)
          | _ -> ());
          List.iter
            (fun (key, mode, ty, _) ->
              if mode = Language.Mode.Mut then
                Option.iter
                  (fun term ->
                    ignore
                      (Calls.assert_type_invariant b lam_runner ret_store ~location:ret_loc
                         ~moment:(Mut_parameter_at_return "") ty term))
                  (Locals.find_opt key ret_store.locals))
            param_entries;
          Option.iter
            (fun (clauses, sub, outer_entries, (cb : Mir.callback)) ->
              if cb.ensures <> [] then (
                let base =
                  Spec.bind_clauses lam_runner clauses ~substitution:sub ~entries:outer_entries
                    ~exits:outer_entries ~result:ret_val ()
                in
                let params =
                  List.map
                    (fun (key, mode, ty, entry) ->
                      (ty, entry, if mode = Language.Mode.Mut then Locals.find_opt key ret_store.locals else None))
                    param_entries
                in
                let ens_ctx = bind_callback_inputs base cb.inputs params ~use_exit:true in
                List.iter
                  (fun (ens : Mir.formula) ->
                    let ev = Spec.eval ens_ctx ens in
                    Vc.emit_evaluated b ev;
                    Vc.emit_assert b
                      (Vc.make_check ~cited:(clauses.callee.key, ens.origin) ret_loc
                         (Lambda_promise { promise = Env.quote clauses.callee ens.origin })
                         ev.term))
                  cb.ensures))
            cb_opt;
          List.iter
            (fun (counter, bound) ->
              let spent = Store.lookup_spent ret_store counter in
              let goal =
                match bound with
                | Types.No_more_than limit -> Logic.less_equal spent (Logic.Integer limit)
                | Types.Exactly_cost limit -> Logic.equal spent (Logic.Integer limit)
                | Types.Order_of -> Logic.Boolean true
              in
              let counting : Catalog.Prover.counting =
                match counter.counting with Units | At_most -> Upper_bound | Exactly -> Exact
              in
              Vc.emit_assert b
                (Vc.make_check ret_loc (Lambda_cost { counting; type_ = lam_ty }) goal))
            promised)
    in
    let lam_ctx : Places.context =
      {
        ctx with
        runner = lam_runner;
        is_ghost = false;
        spec = None;
        charges = Some lam_tracker;
        termination = None;
        infos = lambda_body.locals;
        provided_mut = [];
        path = [];
        exits = { Places.no_exits with on_return };
      }
    in
    let body_vc, _ = Vc.build (fun b -> lower_statements b lam_ctx lam_store lambda_body.code.statements) in
    let return_list = List.rev !recorded_returns in
    let varies = Symbols.mentions_fresh_since lam_mark in
    let all_facts = Vc.collect_assumptions (pre_vc @ body_vc) in
    let bounds, bound_checks =
      List.fold_left
        (fun (bounds, checks) (metric, counter) ->
          let spents = List.map (fun (_, s) -> Store.lookup_spent s counter) return_list in
          let most =
            match spents with [] -> Costs.zero | first :: rest -> List.fold_left Logic.larger first rest
          in
          match Costs.find_cost_bound ~varies ~facts:all_facts most with
          | Some bound ->
              let holds_when =
                if Store.is_conditional_counter enclosing_store counter then env.condition else []
              in
              let check_vc =
                Vc.build_block (fun b ->
                    List.iter2
                      (fun (path, _) spent ->
                        Vc.emit_scope b (fun inner ->
                            Vc.emit_guard inner (Logic.conjunction path);
                            Vc.emit_assert inner
                              (Vc.make_check ~holds_when location (Lambda_call_above_bound { metric })
                                 (Logic.less_equal spent bound))))
                      return_list spents)
              in
              ((metric, bound) :: bounds, checks @ check_vc)
          | None -> (bounds, checks))
        ([], []) operand_counters
    in
    Charges.note_lambda_cost ctx.lambda_costs lam_term
      ~captures:(List.map (fun (c, _, _, _) -> c) captures)
      ~assumes_recursive_costs:(Charges.count_recursive_costs_assumed lam_tracker > rec_mark)
      ~bounds;
    Vc.emit_scope vc (fun inner ->
        Vc.emit_block inner pre_vc;
        Vc.emit_block inner body_vc;
        Vc.emit_block inner bound_checks)

let verify_function_ref vc (ctx : Places.context) ~path ~instantiation ~fn_ty ~fn_val ~cb_opt
    ~origin =
  let env = ctx.runner.env in
  let location = Env.locate env ctx.source origin in
  let callee =
    Callee.resolve env ctx.substitution (Core.Function { path; instantiation }) ~lends:None
      ~uses:Types.no_capabilities
  in
  match (callee.target, fn_ty) with
  | Definition definition, Types.Function fn_type ->
      if env.condition = [] && Types.states_no_allocation fn_type.costs && Callee.may_abort env definition
      then
        Vc.emit_assert vc
          (Vc.make_check location (May_not_return_under_no_allocation (Named_function path))
             (Logic.Boolean false));
      Option.iter
        (fun (contract : Contracts.contract) ->
          let bounds =
            List.filter_map
              (fun metric ->
                List.find_map
                  (fun (cs : Contracts.clauses) ->
                    List.find_map
                      (fun (cost : Mir.cost) ->
                        if cost.resource = Metric metric && not cost.amortized then
                          let f = match cost.bound with Order_of f | At_most f | Exactly f -> f in
                          try
                            let t, _, notes =
                              Spec.eval_formula ctx.runner ~in_axiom:false ~source:cs.callee
                                ~substitution:(definition.substitution_of cs) ~self:None ~locals:[]
                                ~result:None ~binders:[] f
                            in
                            Vc.emit_notes vc notes;
                            Some (metric, t)
                          with Env.Unsupported _ -> None
                        else None)
                      cs.costs)
                  (Contracts.list_clause_sets contract))
              [ Language.Metric.Time; Allocations; Allocated_bytes ]
          in
          if bounds <> [] then
            Charges.note_lambda_cost ctx.lambda_costs fn_val ~captures:[]
              ~assumes_recursive_costs:false ~bounds;
          let entry_clauses = Contracts.select_precondition_clauses contract in
          let entry_sub = definition.substitution_of entry_clauses in
          let use : Catalog.Prover.function_use =
            if Option.is_some cb_opt then Passed_for_parameter else Used_as_value fn_ty
          in
          check_contract_subtyping vc ctx ~location ~inputs:fn_type.inputs ~output:fn_type.output
            ~expected_cb:cb_opt
            ~list_modified:(Contracts.list_modified_parts env path)
            ~check_actual_requires:(fun inner fresh_inputs ->
              let entries = List.mapi (fun i (_, _, t) -> (i, t)) fresh_inputs in
              let req_ctx =
                Spec.bind_clauses ctx.runner entry_clauses ~substitution:entry_sub ~entries
                  ~exits:entries ~result:None ()
              in
              List.iter
                (fun (req : Mir.requirement) ->
                  let ev = Spec.eval req_ctx req.clause in
                  Vc.emit_evaluated inner ev;
                  Vc.emit_assert inner
                    (Vc.make_check ~cited:(entry_clauses.callee.key, req.clause.origin) location
                       (Function_requirement
                          {
                            function_ = Named_function path;
                            clause = Env.quote entry_clauses.callee req.clause.origin;
                            use;
                          })
                       ev.term))
                entry_clauses.requires)
            ~assume_actual_ensures:(fun inner exit_params _ res_term ->
              let entries = List.mapi (fun i (_, _, e, _) -> (i, e)) exit_params in
              let exits = List.mapi (fun i (_, _, e, ex) -> (i, Option.value ex ~default:e)) exit_params in
              List.iter
                (fun (cs : Contracts.clauses) ->
                  let ens_ctx =
                    Spec.bind_clauses ctx.runner cs ~substitution:(definition.substitution_of cs)
                      ~entries ~exits ~result:(Some res_term) ()
                  in
                  assume_formulas inner ens_ctx cs.ensures)
                (Contracts.list_clause_sets contract))
            ~unpromised:(Ensures_may_not_promise path))
        definition.contract
  | _ -> ()

let verify_callback_arguments ~lower_statements vc (ctx : Places.context) (store : Store.t)
    (callee : Callee.t) (values : Store.passed_arg list) ~arg_origins ~call_origin =
  let contract_info =
    match callee.target with
    | Definition definition ->
        Option.map
          (fun contract ->
            let clauses = Contracts.select_precondition_clauses contract in
            (clauses, definition.substitution_of clauses, List.map (fun (a : Store.passed_arg) -> (a.position, a.term)) values))
          definition.contract
    | Function_value | Intrinsic _ -> None
  in
  List.iter
    (fun (arg : Store.passed_arg) ->
      let cb_opt =
        Option.bind contract_info (fun (clauses, sub, entries) ->
            Option.map (fun cb -> (clauses, sub, entries, cb)) (List.assoc_opt arg.position clauses.callbacks))
      in
      let knowledge =
        match arg.place with
        | Some ({ root = Local local; projections = [] } : Mir.place) ->
            Store.find_callable store (Locals.make_key ctx.infos local)
        | _ -> None
      in
      let origin = Option.value (Option.join (List.nth_opt arg_origins arg.position)) ~default:call_origin in
      match knowledge with
      | Some (Lambda_body { body; captures; type_ }) ->
          verify_lambda ~lower_statements vc ctx store ~body_index:body ~captures ~lam_ty:type_
            ~lam_term:arg.term ~cb_opt ~lam_origin:origin
      | Some (Named_function { path; instantiation; type_ }) ->
          verify_function_ref vc ctx ~path ~instantiation ~fn_ty:type_ ~fn_val:arg.term ~cb_opt ~origin
      | Some (Callback_parameter { name = arg_name; contract = arg_cb })
        when Option.is_some cb_opt || arg_cb.requires <> [] -> (
          match arg.type_ with
          | Types.Function fn_type ->
              let location = Env.locate ctx.runner.env ctx.source origin in
              check_contract_subtyping vc ctx ~location ~inputs:fn_type.inputs ~output:fn_type.output
                ~expected_cb:cb_opt
                ~list_modified:(Types.list_function_modified_parts fn_type)
                ~check_actual_requires:(fun inner fresh_inputs ->
                  let base = Store.to_spec_context ctx.runner ~source:ctx.source ~substitution:ctx.substitution store in
                  let params = List.map (fun (_, ty, t) -> (ty, t, None)) fresh_inputs in
                  let req_ctx = bind_callback_inputs base arg_cb.inputs params ~use_exit:false in
                  List.iter
                    (fun (req : Mir.formula) ->
                      let ev = Spec.eval req_ctx req in
                      Vc.emit_evaluated inner ev;
                      Vc.emit_assert inner
                        (Vc.make_check location
                           (Function_requirement
                              {
                                function_ = Callback_parameter arg_name;
                                clause = Env.quote ctx.source req.origin;
                                use = Passed_for_parameter;
                              })
                           ev.term))
                    arg_cb.requires)
                ~assume_actual_ensures:(fun inner exit_params _ res_term ->
                  let base =
                    Store.to_spec_context ctx.runner ~source:ctx.source ~substitution:ctx.substitution
                      ~result:res_term store
                  in
                  let params = List.map (fun (_, ty, e, ex) -> (ty, e, ex)) exit_params in
                  assume_formulas inner (bind_callback_inputs base arg_cb.inputs params ~use_exit:true)
                    arg_cb.ensures)
                ~unpromised:(Type_may_not_promise arg_name)
          | _ -> ())
      | Some (Callback_parameter _ | Unknown_callable) | None -> (
          match (cb_opt, arg.type_) with
          | Some (_, _, _, cb), Types.Function fn_type when cb.ensures <> [] ->
              let location = Env.locate ctx.runner.env ctx.source origin in
              check_contract_subtyping vc ctx ~location ~inputs:fn_type.inputs ~output:fn_type.output
                ~expected_cb:cb_opt
                ~list_modified:(Types.list_function_modified_parts fn_type)
                ~check_actual_requires:(fun _ _ -> ())
                ~assume_actual_ensures:(fun _ _ _ _ -> ())
                ~unpromised:Nothing_promises
          | _ -> ()))
    values

let lower_indirect_call vc (ctx : Places.context) (store : Store.t) ~(callee : Callee.t)
    ~callee_place ~callee_term ~fn_ty ~(values : Store.passed_arg list) ~origin ~result_type
    ~declared_result_type =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let location = Env.locate env ctx.source origin in
  let _ = callee in
  match fn_ty with
  | Types.Function fn_type ->
      let cb_info =
        match callee_place with
        | Some ({ root = Local local; projections = [] } : Mir.place) ->
            let key = Locals.make_key ctx.infos local in
            List.find_map (fun (k, name, cb) -> if k = key then Some (name, cb) else None) ctx.callbacks
        | _ -> None
      in
      let is_spec = Option.is_some ctx.spec in
      let store =
        if is_spec then store
        else
          List.fold_left
            (fun s (arg : Store.passed_arg) ->
              Calls.assert_type_invariant ~includes_ranges:true ~assume_valid:true vc ctx.runner s
                ~location ~moment:(When_passed { at = location; callee = None }) arg.type_ arg.term)
            store values
      in
      Option.iter
        (fun (name, (cb : Mir.callback)) ->
          let base = Store.to_spec_context ctx.runner ~source:ctx.source ~substitution:ctx.substitution store in
          let params = List.map (fun (a : Store.passed_arg) -> (a.type_, a.term, None)) values in
          let req_ctx = bind_callback_inputs base cb.inputs params ~use_exit:false in
          List.iter
            (fun (req : Mir.formula) ->
              let ev = Spec.eval req_ctx req in
              Vc.emit_evaluated vc ev;
              Vc.emit_assert vc
                (Vc.make_check location
                   (Callback_precondition
                      { name; clause = Env.quote ctx.source req.origin; call = { at = location; callee = None } })
                   ev.term))
            cb.requires)
        cb_info;
      let after_store, pending, written =
        if is_spec then (store, Places.empty_pending_write, [])
        else Calls.havoc_mut vc ctx store values ~list_modified:(Types.list_function_modified_parts fn_type)
      in
      let is_pure_fn =
        Env.remove_panic fn_type.uses = Types.no_capabilities
        && List.for_all (fun (mode, _) -> mode <> Language.Mode.Mut) fn_type.inputs
      in
      let result =
        if is_pure_fn then
          let sorts = List.map (fun (a : Store.passed_arg) -> Encoding.sort_of a.type_) values in
          Logic.Apply
            ( Logic.Symbol.Apply (sorts @ [ Encoding.sort_of result_type ]),
              callee_term :: List.map (fun (a : Store.passed_arg) -> a.term) values )
        else Logic.Symbol (Symbols.fresh symbols "call_result" (Encoding.sort_of result_type))
      in
      Vc.emit_assume vc (Encoding.make_in_range result_type result);
      let after_store =
        if is_spec then after_store
        else (
          Vc.emit_assume vc (Validity_theory.make_valid_term env result_type result);
          Store.note_valid after_store result_type result)
      in
      Option.iter
        (fun (_, (cb : Mir.callback)) ->
          let base =
            Store.to_spec_context ctx.runner ~source:ctx.source ~substitution:ctx.substitution
              ~result after_store
          in
          let params =
            List.map (fun (a : Store.passed_arg) -> (a.type_, a.term, List.assoc_opt a.position written)) values
          in
          assume_formulas vc (bind_callback_inputs base cb.inputs params ~use_exit:true) cb.ensures)
        cb_info;
      if not is_spec then
        Vc.emit_assume vc
          (make_callback_ensures_term callee_term (Encoding.sort_of fn_ty)
             (List.map
                (fun (a : Store.passed_arg) -> (a.mode, a.type_, a.term, List.assoc_opt a.position written))
                values)
             result_type result);
      let after_store = Places.finalize_write vc after_store pending in
      let after_store =
        match ctx.charges with
        | Some tracker when not ctx.is_ghost ->
            Charges.spend_indirect_call vc tracker after_store ~location fn_type callee_term values
              ~changed:written ~result_type:declared_result_type ~result
        | _ -> after_store
      in
      (after_store, result)
  | _ -> Env.raise_unsupported location Unreadable_function_value
