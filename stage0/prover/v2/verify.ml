let merge_outcomes (outcomes : Obligation.outcome list) : Obligation.outcome =
  {
    obligations = List.concat_map (fun (o : Obligation.outcome) -> o.obligations) outcomes;
    holes =
      List.sort_uniq compare (List.concat_map (fun (o : Obligation.outcome) -> o.holes) outcomes);
    evaluated_constants =
      List.sort_uniq Path.compare
        (List.concat_map (fun (o : Obligation.outcome) -> o.evaluated_constants) outcomes);
  }

let outcome_of_generated (g : Vc_gen.generated) : Obligation.outcome =
  { obligations = g.obligations; holes = g.holes; evaluated_constants = g.evaluated_constants }

let bind_parameters vc env symbols substitution (parameters : Mir.parameter list) =
  let store =
    List.fold_left
      (fun store (parameter : Mir.parameter) ->
        let ty = Encoding.substitute_type env substitution parameter.type_ in
        let label =
          match parameter.local with
          | Self -> "self"
          | _ -> "parameter." ^ Env.read_parameter_name parameter
        in
        let term = Logic.Symbol (Symbols.fresh symbols label (Encoding.sort_of ty)) in
        Vc.emit_assume vc (Encoding.make_in_range ty term);
        Vc.emit_assume vc (Validity_theory.make_valid_term env ty term);
        Store.note_valid (Store.bind store (Locals.Core_local parameter.local) ty term) ty term)
      Store.empty parameters
  in
  Store.snapshot_old store

let make_clause_context (runner : Spec.runner) (clauses : Contracts.clauses) ~substitution
    ~(entry_parameters : Mir.parameter list) ~(entry_store : Store.t) ~(exit_store : Store.t)
    ~result ?final_result () =
  let list_values (store : Store.t) =
    let raw =
      List.filter_map
        (fun (p : Mir.parameter) -> Locals.find_opt (Locals.Core_local p.local) store.locals)
        entry_parameters
    in
    let values =
      match (entry_parameters, raw) with
      | { local = Self; _ } :: _, _ :: rest
        when not (List.exists (fun (p : Mir.parameter) -> p.local = Self) clauses.parameters) ->
          rest
      | _ -> raw
    in
    List.mapi (fun i v -> (i, v)) values
  in
  Spec.bind_clauses runner clauses ~substitution ~entries:(list_values entry_store)
    ~exits:(list_values exit_store) ~result ?final_result ()

let is_capability_impl_method (lookups : Lookups.t) (path : Path.t) =
  match path with
  | Path.Method { owner = Path.Impl _ as impl; _ } -> (
      match Interface.Definition.find_impl_interface lookups.interface impl with
      | Some interface -> (
          match
            Interface.Definition.find_interface lookups.interface interface.implements.trait
          with
          | Some (Interface.Environment.Trait_interface trait_iface) -> trait_iface.is_capability
          | _ -> false)
      | None -> false)
  | _ -> false

let list_capability_conditions ~substitution capability
    (conditional_uses : Mir.conditional_use list) =
  List.concat_map
    (fun (c : Mir.conditional_use) ->
      if
        Types.may_use capability
          (Types.substitute_capabilities substitution (Types.make_capability_set [ c.capability ]))
      then c.unless
      else [])
    conditional_uses

let emit_assumed_eval vc (ev : Spec.evaluated) =
  Vc.emit_notes vc ev.notes;
  Vc.emit_assumes vc ev.assumptions;
  Vc.emit_assume vc ev.term

let verify_defaults vc (runner : Spec.runner) ~lambda_costs ~source ~substitution ~path ~find_type =
  let env = runner.env in
  Option.iter
    (fun { Mir.form = defaults; _ } ->
      List.iter
        (fun ({ variant; name; value = { tree; _ } } : Mir.code Mir.default) ->
          let default_path = Path.Default { owner = path; variant; name } in
          let default_cycle = Cycles.check_constant env source default_path tree in
          if default_cycle <> [] then Vc.emit_scope vc (fun b -> Vc.emit_block b default_cycle)
          else
            let expected_ty = find_type ~variant ~name in
            Vc.emit_scope vc (fun inner ->
                Lower.lower_body inner runner ~lambda_costs ~source ~substitution ~is_ghost:false
                  ~lambdas:tree.lambdas ~termination:None
                  ~exits:
                    {
                      Places.no_exits with
                      on_return =
                        (fun b _ ret_store ret_val ret_origin ->
                          match (ret_val, expected_ty) with
                          | Some term, Some ty ->
                              ignore
                                (Calls.assert_type_invariant ~deep:true b runner ret_store
                                   ~location:(Env.locate env source ret_origin)
                                   ~moment:Built_here ty term)
                          | _ -> ());
                    }
                  Store.empty tree.body))
        defaults)
    (Mir.read_defaults env.lookups.mir path)

let verify_function_under ~condition ~only_conditional ?ruled_out ~substitution
    (lookups : Lookups.t) (source : Env.source) ~path (contract : Mir.contract) (mir : Mir.t)
    (signature : Types.signature option) : Obligation.outcome * Types.condition list =
  let is_specification_only =
    match signature with Some s -> s.specification_only | None -> false
  in
  let uses =
    match signature with
    | Some s -> s.uses
    | None -> Types.make_capability_set [ Built_in Panic; Built_in Run_forever ]
  in
  let base_available = Conditions.decide_available lookups ~current:path ~condition uses in
  let available =
    match ruled_out with
    | Some cap ->
        Types.make_capability_set
          (List.filter (fun c -> Types.find_base c <> cap) (Types.list_capabilities base_available))
    | None -> base_available
  in
  let ruled_out_info =
    Option.map
      (fun cap : Env.ruled_out ->
        {
          capability = cap;
          condition =
            List.map
              (fun (r : Mir.requirement) -> Env.quote source r.clause.origin)
              (list_capability_conditions ~substitution cap contract.conditional_uses);
        })
      ruled_out
  in
  let terminates = is_specification_only || not (Types.may_use (Built_in Run_forever) available) in
  let env =
    Env.make lookups ~home:source.key ~current:path ~condition ~available ~declared_uses:uses
      ?ruled_out:ruled_out_info
      ~node:
        (Mir.Call_edges.resolve_node
           { interface = lookups.interface; mir = lookups.mir }
           path substitution)
      ~terminates ~measures:contract.decreases
      ~inherits_precondition:
        (Option.is_some (Interface.Impls.find_implemented_method lookups.interface path))
  in
  let symbols = Symbols.create () and lambda_costs = Charges.create_lambda_costs () in
  let base_runner = Lower.make_runner env symbols in
  let cycle_vc =
    if condition <> [] || Option.is_some ruled_out then []
    else Cycles.check_function env source path
  in
  if cycle_vc <> [] then
    (outcome_of_generated (Vc_gen.generate ~substitution base_runner ~lambda_costs cycle_vc), [])
  else
    let output =
      match signature with
      | Some { output = Returns ty; _ } -> Some (Encoding.substitute_type env substitution ty)
      | _ -> None
    in
    let own =
      match Contracts.find_function_contract env path with
      | Some resolved ->
          Contracts.keep_holding env ~substitution:Types.no_substitution
            { resolved.callee_clauses with callee = source }
      | None -> Env.raise_bug "`%s` has no contract" (Resolve.Names.show_key source.key)
    in
    let inherited =
      Option.map
        (fun (clauses, sub) -> (Contracts.keep_holding env ~substitution:sub clauses, sub))
        (Contracts.find_inherited_clauses env path)
    in
    let added =
      List.map
        (fun (clauses, sub) -> (Contracts.keep_holding env ~substitution:sub clauses, sub))
        (Contracts.list_added_clauses env path)
    in
    let all_cases = ((own, substitution) :: Option.to_list inherited) @ added in
    let active_decreases =
      if own.decreases <> [] then own.decreases
      else match inherited with Some (t, _) -> t.decreases | None -> contract.decreases
    in
    let full_vc, runner =
      Vc.build (fun vc ->
          if (not only_conditional) && Option.is_none ruled_out then
            verify_defaults vc base_runner ~lambda_costs ~source ~substitution ~path
              ~find_type:(fun ~variant:_ ~name ->
                List.find_map
                  (fun (p : Mir.parameter) ->
                    if Env.read_parameter_name p = name then
                      Some (Encoding.substitute_type env substitution p.type_)
                    else None)
                  contract.parameters);
          let entry_store = bind_parameters vc env symbols substitution contract.parameters in
          let term_entry_vc, termination, find_induction_premise, check_spec_call =
            Termination.create base_runner ~source ~substitution ~parameters:contract.parameters
              ~entry_store ~decreases:active_decreases ~conditional_uses:contract.conditional_uses
          in
          let runner = Lower.make_runner ~find_induction_premise ~check_spec_call env symbols in
          let counts_provider_potential = is_capability_impl_method lookups path in
          let raw_promise_cases =
            List.map
              (fun ((clauses : Contracts.clauses), clause_sub) ->
                let locals =
                  List.fold_left
                    (fun map (i, (p : Mir.parameter)) ->
                      match
                        Option.bind (List.nth_opt contract.parameters i) (fun ep ->
                            Locals.find_opt (Locals.Core_local ep.local) entry_store.locals)
                      with
                      | Some term -> Locals.add (Locals.Core_local p.local) term map
                      | None -> map)
                    entry_store.locals
                    (List.mapi (fun i p -> (i, p)) clauses.parameters)
                in
                ( clause_sub,
                  locals,
                  Cost_promises.list_promises env clauses.callee locals clauses.costs
                    ~inherited:clauses.inherited ~counts_provider_potential ))
              all_cases
          in
          let promises = List.concat_map (fun (_, _, ps) -> ps) raw_promise_cases in
          let cost_tracker =
            Charges.create_tracker runner ~lambda_costs ~substitution ~locals:entry_store.locals
              ~promises ~body:(Some mir.body)
          in
          let entry_store =
            if is_specification_only then entry_store
            else
              Store.init_costs entry_store
                (List.map
                   (fun (p : Cost_promises.promise) -> (p.counter, p.clause.holds_when))
                   promises
                @ Cost_promises.list_loop_counters env entry_store.locals mir.body)
          in
          let promise_cases =
            List.map
              (fun (sub, locals, ps) -> (sub, { entry_store with locals }, ps))
              raw_promise_cases
          in
          let eval_reqs clauses clause_sub =
            let ctx =
              {
                (make_clause_context runner clauses ~substitution:clause_sub
                   ~entry_parameters:contract.parameters ~entry_store ~exit_store:entry_store
                   ~result:None ())
                with
                evaluating_requires = [ path ];
              }
            in
            List.map
              (fun (req : Mir.requirement) -> (req, Spec.eval ctx req.clause))
              clauses.requires
          in
          let own_reqs = eval_reqs own substitution in
          (match (inherited, own_reqs) with
          | Some (trait_clauses, trait_sub), [] when env.inherits_precondition ->
              List.iter (fun (_, ev) -> emit_assumed_eval vc ev) (eval_reqs trait_clauses trait_sub)
          | Some (trait_clauses, trait_sub), (first_own, _) :: _ when env.inherits_precondition ->
              let trait_reqs = eval_reqs trait_clauses trait_sub in
              Vc.emit_scope vc (fun inner ->
                  List.iter (fun (_, ev) -> emit_assumed_eval inner ev) trait_reqs;
                  List.iter
                    (fun ((req : Mir.requirement), (ev : Spec.evaluated)) ->
                      Vc.emit_evaluated inner ev;
                      Vc.emit_assert inner
                        (Vc.make_check ~holds_when:req.clause.holds_when
                           (Env.locate env source req.clause.origin)
                           (Impl_precondition { clause = Env.quote source req.clause.origin })
                           ev.term))
                    own_reqs);
              List.iter
                (fun (_, (ev : Spec.evaluated)) ->
                  Vc.emit_evaluated vc ev;
                  Vc.emit_assume vc ev.term)
                own_reqs;
              List.iter
                (fun ((req : Mir.requirement), (ev : Spec.evaluated)) ->
                  Vc.emit_notes vc ev.notes;
                  Vc.emit_assumes vc ev.assumptions;
                  Vc.emit_assert vc
                    (Vc.make_check
                       (Env.locate env source first_own.clause.origin)
                       (Trait_precondition
                          { clause = Env.quote trait_clauses.callee req.clause.origin })
                       ev.term))
                trait_reqs
          | _ ->
              List.iter
                (fun (_, (ev : Spec.evaluated)) ->
                  Vc.emit_evaluated vc ev;
                  Vc.emit_assume vc ev.term)
                own_reqs);
          (match inherited with
          | Some (trait_clauses, trait_sub) when own.conditional_uses <> [] ->
              let trait_reqs = eval_reqs trait_clauses trait_sub in
              let trait_ctx =
                make_clause_context runner trait_clauses ~substitution:trait_sub
                  ~entry_parameters:contract.parameters ~entry_store ~exit_store:entry_store
                  ~result:None ()
              and own_ctx =
                make_clause_context runner own ~substitution ~entry_parameters:contract.parameters
                  ~entry_store ~exit_store:entry_store ~result:None ()
              in
              List.iter
                (fun (conditional : Mir.conditional_use) ->
                  match
                    list_capability_conditions ~substitution:trait_sub conditional.capability
                      trait_clauses.conditional_uses
                  with
                  | [] -> ()
                  | trait_conditions ->
                      Vc.emit_scope vc (fun inner ->
                          List.iter (fun (_, ev) -> emit_assumed_eval inner ev) trait_reqs;
                          List.iter
                            (fun (r : Mir.requirement) ->
                              emit_assumed_eval inner (Spec.eval trait_ctx r.clause))
                            trait_conditions;
                          List.iter
                            (fun (r : Mir.requirement) ->
                              let ev = Spec.eval own_ctx r.clause in
                              Vc.emit_evaluated inner ev;
                              Vc.emit_assert inner
                                (Vc.make_check
                                   (Env.locate env source r.clause.origin)
                                   (Impl_capability_condition
                                      {
                                        capability = conditional.capability;
                                        clause = Env.quote source r.clause.origin;
                                      })
                                   ev.term))
                            conditional.unless))
                own.conditional_uses
          | _ -> ());
          Option.iter
            (fun cap ->
              let assume_from (clauses : Contracts.clauses) clause_sub =
                match
                  list_capability_conditions ~substitution:clause_sub cap clauses.conditional_uses
                with
                | [] -> false
                | conds ->
                    let ctx =
                      {
                        (make_clause_context runner clauses ~substitution:clause_sub
                           ~entry_parameters:contract.parameters ~entry_store
                           ~exit_store:entry_store ~result:None ())
                        with
                        evaluating_requires = [ path ];
                      }
                    in
                    List.iter
                      (fun (r : Mir.requirement) -> emit_assumed_eval vc (Spec.eval ctx r.clause))
                      conds;
                    true
              in
              if not (assume_from own substitution) then
                Option.iter (fun (tc, ts) -> ignore (assume_from tc ts)) inherited)
            ruled_out;
          (let trait_decl =
             match (Interface.Impls.find_implemented_method lookups.interface path, path) with
             | Some { declaration; _ }, _ -> Some declaration
             | None, Method { owner; name }
               when Option.is_some
                      (Interface.Definition.find_trait_method lookups.interface owner ~name) ->
                 Some path
             | _ -> None
           in
           match Option.bind trait_decl (Interface.Impls.read_signature lookups.interface) with
           | Some declared
             when condition = [] && lookups.may_abort env.node
                  && Types.states_no_allocation declared.costs ->
               Vc.emit_assert vc
                 (Vc.make_check Whole_definition (May_not_return_under_no_allocation This_method)
                    (Logic.Boolean false))
           | _ -> ());
          if not is_specification_only then
            Cost_promises.check_promise_amounts vc runner ~substitution entry_store promises ~output;
          Vc.emit_block vc term_entry_vc;
          let check_mut_params inner ~location store =
            List.iter
              (fun (p : Mir.parameter) ->
                if p.mode = Language.Mode.Mut then
                  Option.iter
                    (fun term ->
                      let ty = Encoding.substitute_type env substitution p.type_ in
                      let moment : Catalog.Prover.invariant_moment =
                        match p.local with
                        | Self -> Self_at_return
                        | _ -> Mut_parameter_at_return (Env.read_parameter_name p)
                      in
                      ignore
                        (Calls.assert_type_invariant ~deep:true inner runner store ~location ~moment
                           ty term))
                    (Locals.find_opt (Locals.Core_local p.local) store.locals))
              contract.parameters
          in
          let check_ensures inner ~location ~moment ~result ?final_result
              ?(predicate = fun _ -> true) store =
            List.iter
              (fun ((clauses : Contracts.clauses), clause_sub) ->
                let ctx =
                  make_clause_context runner clauses ~substitution:clause_sub
                    ~entry_parameters:contract.parameters ~entry_store ~exit_store:store ~result
                    ?final_result ()
                in
                List.iter
                  (fun (ensured : Mir.formula) ->
                    if predicate ensured then (
                      let ev = Spec.eval ctx ensured in
                      Vc.emit_evaluated inner ev;
                      Vc.emit_assert inner
                        (Vc.make_check ~holds_when:ensured.holds_when
                           ~cited:(clauses.callee.key, ensured.origin)
                           location
                           (Postcondition
                              {
                                clause = Env.quote clauses.callee ensured.origin;
                                promiser =
                                  (if clauses.inherited then
                                     Some (Contracts.find_promiser clauses.callee)
                                   else None);
                                moment;
                              })
                           ev.term)))
                  clauses.ensures)
              all_cases
          in
          let check_costs inner ~location ~result ?final_result store =
            if not is_specification_only then
              List.iter
                (fun (clause_sub, clause_entry_store, case_promises) ->
                  List.iter
                    (fun p ->
                      Cost_promises.check_promise inner runner ~substitution:clause_sub
                        clause_entry_store p ~at:store ~result ~final_result ~location)
                    case_promises)
                promise_cases
          in
          let lend_output =
            match signature with
            | Some { output = Lends (mode, ty); _ } ->
                Some (mode, Encoding.substitute_type env substitution ty)
            | _ -> None
          in
          let on_return inner _ ret_store ret_val ret_origin =
            let location = Env.locate env source ret_origin in
            Vc.emit_scope inner (fun b ->
                (match (ret_val, output) with
                | Some term, Some out_ty ->
                    ignore
                      (Calls.assert_type_invariant ~deep:true b runner ret_store ~location
                         ~moment:Returned_value out_ty term)
                | _ -> ());
                check_mut_params b ~location ret_store;
                check_ensures b ~location ~moment:At_return ~result:ret_val ret_store;
                check_costs b ~location ~result:ret_val ret_store)
          in
          let on_yield inner y_store mode value yielded y_origin =
            let location = Env.locate env source y_origin in
            let lend_ty = match lend_output with Some (_, ty) -> Some ty | None -> output in
            Vc.emit_scope inner (fun b ->
                Option.iter
                  (fun ty ->
                    ignore
                      (Calls.assert_type_invariant ~deep:true b runner y_store ~location
                         ~moment:Part_lent ty value))
                  lend_ty;
                check_ensures b ~location ~moment:Where_lent ~result:(Some value)
                  ~predicate:(fun e -> mode <> Language.Mode.Mut || not (Spec.holds_at_lend_end e))
                  y_store;
                if mode = Language.Mode.Mut then (
                  let final_ty = Option.value lend_ty ~default:Types.unit in
                  let final_term =
                    Logic.Symbol (Symbols.fresh symbols "final_result" (Encoding.sort_of final_ty))
                  in
                  Vc.emit_assume b (Validity_theory.make_valid_term env final_ty final_term);
                  let final_store =
                    Places.write_yielded b runner ~source ~substitution ~infos:mir.body.locals
                      y_store yielded final_term
                  in
                  let _, final_store = Store.pop_all_lends final_store in
                  check_mut_params b ~location final_store;
                  check_ensures b ~location ~moment:At_lend_end ~result:(Some value)
                    ~final_result:final_term ~predicate:Spec.holds_at_lend_end final_store);
                check_costs b ~location ~result:(Some value) y_store)
          in
          let bind_callback_param s index cb inherited =
            match List.nth_opt contract.parameters index with
            | Some (p : Mir.parameter) -> (
                match Locals.find_opt (Locals.Core_local p.local) s.Store.locals with
                | Some term ->
                    Store.record_callable s term
                      (Callback_parameter
                         { name = Env.read_parameter_name p; contract = cb; inherited })
                | None -> s)
            | None -> s
          in
          let entry_store =
            List.fold_left
              (fun s (index, cb) -> bind_callback_param s index cb None)
              entry_store own.callbacks
          in
          let entry_store =
            match inherited with
            | Some (trait_clauses, trait_sub) when env.inherits_precondition ->
                let trait_spec =
                  make_clause_context runner trait_clauses ~substitution:trait_sub
                    ~entry_parameters:contract.parameters ~entry_store ~exit_store:entry_store
                    ~result:None ()
                in
                let inherited_ctx : Store.callback_context =
                  {
                    cb_source = trait_clauses.callee;
                    cb_substitution = trait_sub;
                    cb_locals = trait_spec.locals;
                    cb_types = trait_spec.types;
                  }
                in
                List.iter
                  (fun (pos, own_cb) ->
                    match List.nth_opt contract.parameters pos with
                    | Some (p : Mir.parameter) -> (
                        match Encoding.substitute_type env substitution p.type_ with
                        | Types.Function function_type ->
                            let trait =
                              Option.map
                                (fun cb -> (inherited_ctx, cb))
                                (List.assoc_opt pos trait_clauses.callbacks)
                            in
                            Callbacks.check_impl_contract vc runner ~source ~substitution
                              ~store:entry_store ~parameter:(Env.read_parameter_name p)
                              ~function_type ~own:own_cb ~trait
                        | _ -> ())
                    | None -> ())
                  own.callbacks;
                List.fold_left
                  (fun s (index, trait_cb) ->
                    if Option.is_some (List.assoc_opt index own.callbacks) then s
                    else bind_callback_param s index trait_cb (Some inherited_ctx))
                  entry_store trait_clauses.callbacks
            | _ -> entry_store
          in
          Vc.emit_scope vc (fun body_vc ->
              Lower.lower_body body_vc runner ~lambda_costs ~source ~substitution
                ~is_ghost:is_specification_only ~lambdas:mir.lambdas ~charges:cost_tracker
                ~termination:(Some termination)
                ~exits:{ Places.no_exits with on_return; on_yield }
                entry_store mir.body);
          Vc.emit_block vc (Termination.check_body termination mir.body);
          runner)
    in
    let generated = Vc_gen.generate ~substitution ~only_conditional runner ~lambda_costs full_vc in
    (outcome_of_generated generated, generated.undecided)

let collect_conditional_runs (lookups : Lookups.t) ~(source : Env.source) ~path ~substitution
    (contract : Mir.contract) (mir : Mir.t) (signature : Types.signature option) =
  let base_env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let rec collect_loop_conditions acc (block : Mir.block) =
    List.fold_left
      (fun acc (stmt : Mir.statement) ->
        let acc =
          match stmt.kind with
          | While { loop; _ } | For { loop; _ } ->
              List.fold_left
                (fun acc -> function
                  | Mir.Cost c -> (substitution, c.holds_when) :: acc
                  | Mir.Invariant f -> (substitution, f.holds_when) :: acc
                  | Mir.Decreases fs ->
                      List.fold_left
                        (fun acc (f : Mir.formula) -> (substitution, f.holds_when) :: acc)
                        acc fs)
                acc loop.clauses
          | _ -> acc
        in
        List.fold_left collect_loop_conditions acc (Mir.list_nested_blocks stmt))
      acc block.statements
  in
  let raw_conditions =
    Option.fold ~none:[]
      ~some:(fun (s : Types.signature) ->
        List.filter_map
          (function
            | Types.Capability_unless { unless; _ } -> Some (Types.no_substitution, unless)
            | _ -> None)
          (Types.list_capabilities s.uses))
      signature
    @ List.map (fun (r : Mir.requirement) -> (substitution, r.clause.holds_when)) contract.requires
    @ List.map (fun (f : Mir.formula) -> (substitution, f.holds_when)) contract.ensures
    @ List.map (fun (f : Mir.formula) -> (substitution, f.holds_when)) contract.decreases
    @ List.map (fun (c : Mir.cost) -> (substitution, c.holds_when)) contract.costs
    @ List.rev (collect_loop_conditions [] mir.body.code)
    @ List.concat_map
        (fun ((cs : Contracts.clauses), sub) ->
          List.map (fun (f : Mir.formula) -> (sub, f.holds_when)) cs.ensures
          @ List.map (fun (f : Mir.formula) -> (sub, f.holds_when)) cs.decreases
          @ List.map (fun (c : Mir.cost) -> (sub, c.holds_when)) cs.costs)
        (Contracts.list_added_clauses base_env path)
  in
  List.fold_left
    (fun acc (sub, cond) ->
      match Conditions.decide base_env ~substitution:sub cond with
      | Elsewhere (Some undecided) when not (List.mem undecided acc) -> acc @ [ undecided ]
      | _ -> acc)
    [] raw_conditions

let verify_function ?(substitution = Types.no_substitution) (lookups : Lookups.t)
    (source : Env.source) ~path : Obligation.outcome =
  let contract =
    match Mir.read_contract lookups.mir path with
    | Some { form; _ } -> form
    | None -> Env.raise_bug "`%s` has no MIR of its contract" (Resolve.Names.show_key source.key)
  in
  let mir =
    match Mir.read_code lookups.mir path with
    | Some { form; _ } -> form
    | None -> Env.raise_bug "`%s` has a body and no MIR" (Resolve.Names.show_key source.key)
  in
  let signature =
    Option.map
      (Types.map_signature (Types.substitute_erased substitution))
      (Interface.Impls.read_signature lookups.interface path)
  in
  let base, dynamic_conditions =
    verify_function_under ~condition:[] ~only_conditional:false ~substitution lookups source ~path
      contract mir signature
  in
  let ruled_out_runs =
    Option.fold ~none:[]
      ~some:(fun (s : Types.signature) ->
        List.filter_map
          (function
            | Types.Capability_unless_values cap ->
                Some
                  (fst
                     (verify_function_under ~condition:[] ~only_conditional:false ~ruled_out:cap
                        ~substitution lookups source ~path contract mir (Some s)))
            | _ -> None)
          (Types.list_capabilities s.uses))
      signature
  in
  let static_conditions =
    collect_conditional_runs lookups ~source ~path ~substitution contract mir signature
  in
  let extra_conditions =
    List.fold_left
      (fun acc c -> if List.mem c acc then acc else acc @ [ c ])
      static_conditions dynamic_conditions
  in
  let extras =
    List.map
      (fun condition ->
        fst
          (verify_function_under ~condition ~only_conditional:true ~substitution lookups source
             ~path contract mir signature))
      extra_conditions
  in
  match ruled_out_runs @ extras with [] -> base | more -> merge_outcomes (base :: more)

let verify_constant (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let symbols = Symbols.create () and lambda_costs = Charges.create_lambda_costs () in
  let runner = Lower.make_runner env symbols in
  match Mir.read_initializer lookups.mir path with
  | Some { form = code; _ } ->
      let cycle_vc = Cycles.check_constant env source path code in
      if cycle_vc <> [] then outcome_of_generated (Vc_gen.generate runner ~lambda_costs cycle_vc)
      else
        let ty =
          Encoding.substitute_type env Types.no_substitution
            (Interface.Definition.read_constant_type lookups.interface path)
        in
        let vc =
          Vc.build_block (fun b ->
              Lower.lower_body b runner ~lambda_costs ~source ~substitution:Types.no_substitution
                ~is_ghost:false ~termination:None
                ~exits:
                  {
                    Places.no_exits with
                    on_return =
                      (fun inner _ ret_store ret_val ret_origin ->
                        Option.iter
                          (fun term ->
                            ignore
                              (Calls.assert_type_invariant ~deep:true inner runner ret_store
                                 ~location:(Env.locate env source ret_origin)
                                 ~moment:Returned_value ty term))
                          ret_val);
                  }
                Store.empty code.body)
        in
        outcome_of_generated (Vc_gen.generate runner ~lambda_costs vc)
  | None -> Env.raise_bug "the constant `%s` has no MIR" (Path.show path)

let verify_type (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let symbols = Symbols.create () and lambda_costs = Charges.create_lambda_costs () in
  let runner = Lower.make_runner env symbols in
  let ty =
    match Interface.Definition.find_interface lookups.interface path with
    | Some (Interface.Environment.Type_interface iface) ->
        Types.Named { path; arguments = Types.list_generic_arguments iface.type_generics }
    | _ -> Env.raise_bug "%s is not a type" (Path.show path)
  in
  let cycle_vc = Cycles.check_type env source path ty in
  if cycle_vc <> [] then outcome_of_generated (Vc_gen.generate runner ~lambda_costs cycle_vc)
  else
    let vc =
      Vc.build_block (fun b ->
          Option.iter
            (fun { Mir.form = { Mir.invariants; potential }; _ } ->
              Vc.emit_scope b (fun inner ->
                  let value = Logic.Symbol (Symbols.fresh symbols "value" (Encoding.sort_of ty)) in
                  let store =
                    Store.snapshot_old (Store.bind Store.empty (Locals.Core_local Self) ty value)
                  in
                  let valid_fields, valid_assumes =
                    Validity_theory.expand_validity env
                      ~eval_formula:(fun
                          ~source ~substitution ~self ~locals ~result ~binders formula ->
                        let t, assumes, notes =
                          Spec.eval_formula runner ~in_axiom:false ~source ~substitution ~self
                            ~locals ~result ~binders formula
                        in
                        Vc.emit_notes inner notes;
                        (t, assumes))
                      ~validating:[] ~includes_invariants:false ~includes_ranges:true ~deep:false
                      ~binders:[] ty value
                  in
                  Vc.emit_assumes inner valid_assumes;
                  Vc.emit_assume inner valid_fields;
                  let ctx =
                    Store.to_spec_context runner ~source ~substitution:Types.no_substitution store
                  in
                  List.iter
                    (fun (inv : Mir.requirement) ->
                      let ev = Spec.eval ctx inv.clause in
                      Vc.emit_evaluated inner ev;
                      Vc.emit_assume inner ev.term)
                    invariants;
                  Option.iter
                    (fun (written : Mir.formula) ->
                      let ev = Spec.eval ctx written in
                      Vc.emit_evaluated inner ev;
                      Vc.emit_assert inner
                        (Vc.make_check
                           (Env.locate env source written.origin)
                           (Negative_potential { type_ = ty })
                           (Logic.less_equal (Logic.int 0) ev.term)))
                    potential))
            (Mir.read_type_clauses lookups.mir path);
          verify_defaults b runner ~lambda_costs ~source ~substitution:Types.no_substitution ~path
            ~find_type:(fun ~variant ~name -> Encoding.find_field_type env ty variant name))
    in
    outcome_of_generated (Vc_gen.generate runner ~lambda_costs vc)

let verify_impl (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome option =
  match Interface.Definition.find_impl_interface lookups.interface path with
  | None -> None
  | Some interface -> (
      let trait_laws =
        match Env.find_source lookups interface.implements.trait with
        | Some (trait_source, _, _) ->
            let part = lookups.mir.read_contract_part trait_source.key in
            if part.laws = [] then None else Some (trait_source, part.laws)
        | None -> None
      in
      match trait_laws with
      | None -> None
      | Some (trait_source, laws) -> (
          match Contracts.list_impl_holes lookups source.key with
          | _ :: _ as holes -> Some { Obligation.obligations = []; holes; evaluated_constants = [] }
          | [] ->
              let explicit_proofs =
                Contracts.list_law_proofs lookups (Path.locate_package path) interface.implements
                  interface.for_type
              in
              let env =
                Env.make lookups ~home:source.key ~current:path
                  ~proven_laws:(interface.implements, interface.for_type)
                  ~terminates:false ~measures:[] ~inherits_precondition:false
              in
              let cycle_vc = Vc.scope (Cycles.check_impl env source path) in
              let substitution =
                Contracts.make_trait_substitution lookups interface.implements interface.for_type
              in
              let prove_law (law : Mir.law) is_first =
                let symbols = Symbols.create () and lambda_costs = Charges.create_lambda_costs () in
                let vc, runner =
                  Vc.build (fun b ->
                      if is_first then Vc.emit_block b cycle_vc;
                      let store, bound_values =
                        List.fold_left
                          (fun (s, vals) (local, param_ty) ->
                            let ty = Encoding.substitute_type env substitution param_ty in
                            let label = Option.value (Mir.find_local_name local) ~default:"law" in
                            let term =
                              Logic.Symbol (Symbols.fresh symbols label (Encoding.sort_of ty))
                            in
                            Vc.emit_assume b (Validity_theory.make_valid_term env ty term);
                            ( Store.note_valid
                                (Store.bind s (Locals.Core_local local) ty term)
                                ty term,
                              (ty, term) :: vals ))
                          (Store.empty, []) law.parameters
                      in
                      let store = Store.snapshot_old store
                      and bound_values = List.rev bound_values in
                      let induction_bound = Termination.find_induction_bound env bound_values in
                      let runner = Lower.make_runner ?induction_bound env symbols in
                      let ctx =
                        Store.to_spec_context runner ~source:trait_source ~substitution store
                      in
                      List.iter (fun req -> emit_assumed_eval b (Spec.eval ctx req)) law.requires;
                      let matching =
                        List.filter_map
                          (fun (n, p) -> if n = law.name then Some p else None)
                          explicit_proofs
                      in
                      let has_unfinished_return =
                        match matching with
                        | [] -> false
                        | proofs ->
                            let returned_any = ref false in
                            List.iter
                              (fun ((proof_source : Env.source), renaming) ->
                                Option.iter
                                  (fun (mir : Mir.t) ->
                                    let body_params =
                                      List.map
                                        (fun pl ->
                                          match mir.body.locals.(pl) with
                                          | { kind = Source { local; _ }; type_; _ } ->
                                              (local, type_)
                                          | { kind = Temporary | Lent _; _ } ->
                                              Env.raise_bug
                                                "a parameter of the proof `%s` is a temporary"
                                                (Resolve.Names.show_key proof_source.key))
                                        mir.body.parameters
                                    in
                                    let proof_store =
                                      List.fold_left2
                                        (fun s (local, param_ty) (_, term) ->
                                          let ty = Encoding.substitute_type env renaming param_ty in
                                          Store.note_valid
                                            (Store.bind s (Locals.Core_local local) ty term)
                                            ty term)
                                        Store.empty body_params
                                        (List.take (List.length body_params) bound_values)
                                    in
                                    let raw_vc =
                                      Vc.build_block (fun pb ->
                                          Lower.lower_body pb runner ~lambda_costs
                                            ~source:proof_source ~substitution:renaming
                                            ~is_ghost:true ~lambdas:mir.lambdas ~termination:None
                                            ~exits:
                                              {
                                                Places.no_exits with
                                                on_return = (fun _ _ _ _ _ -> returned_any := true);
                                              }
                                            (Store.snapshot_old proof_store) mir.body)
                                    in
                                    Vc.emit_block b
                                      (Vc.keep_only_bit_vector_checks ~cited_key:proof_source.key
                                         raw_vc))
                                  (Mir.find_code (lookups.mir.read_body_part proof_source.key)))
                              proofs;
                            not !returned_any
                      in
                      if not has_unfinished_return then (
                        let states_ev = Spec.eval ctx law.states in
                        Vc.emit_evaluated b states_ev;
                        Vc.emit_assert b
                          (Vc.make_check
                             ~cited:(trait_source.key, law.states.origin)
                             Whole_definition
                             (Law_may_fail
                                {
                                  trait = interface.implements;
                                  law = law.name;
                                  for_type = interface.for_type;
                                })
                             states_ev.term));
                      runner)
                in
                outcome_of_generated (Vc_gen.generate runner ~lambda_costs vc)
              in
              Some (merge_outcomes (List.mapi (fun idx law -> prove_law law (idx = 0)) laws))))

let verify_law_proof (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome option =
  let env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  match Cycles.check_impl env source path with
  | [] -> None
  | cycle_vc ->
      let symbols = Symbols.create () and lambda_costs = Charges.create_lambda_costs () in
      let runner = Lower.make_runner env symbols in
      Some (outcome_of_generated (Vc_gen.generate runner ~lambda_costs cycle_vc))
