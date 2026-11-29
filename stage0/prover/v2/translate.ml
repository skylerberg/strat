let merge_outcomes (outcomes : Obligation.outcome list) : Obligation.outcome =
  {
    obligations =
      List.concat_map (fun (outcome : Obligation.outcome) -> outcome.obligations) outcomes;
    holes =
      List.sort_uniq compare
        (List.concat_map (fun (outcome : Obligation.outcome) -> outcome.holes) outcomes);
    evaluated_constants =
      List.concat_map (fun (outcome : Obligation.outcome) -> outcome.evaluated_constants) outcomes;
  }

let bind_parameters (theory : Theory.t) substitution (parameters : Mir.parameter list) =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  let vc, store, entry_names =
    List.fold_left
      (fun (vc, store, names) (parameter : Mir.parameter) ->
        let ty = Encoding.substitute_type env substitution parameter.type_ in
        match parameter.local with
        | Self ->
            let sym = Symbols.fresh symbols "self" (Encoding.sort_of ty) in
            let term = Logic.Symbol sym in
            let valid = Theory.make_validity theory ty term in
            let store = Store.note_valid (Store.bind_self store ty term) ty term in
            ( vc @ Vc.assume (Encoding.make_in_range ty term) @ Vc.assume valid,
              store,
              (sym, None) :: names )
        | local ->
            let name = Env.read_parameter_name parameter in
            let sym = Symbols.fresh symbols ("parameter." ^ name) (Encoding.sort_of ty) in
            let term = Logic.Symbol sym in
            let valid = Theory.make_validity theory ty term in
            let store = Store.bind store (Locals.Core_local local) ty term in
            let store = Store.note_valid store ty term in
            ( vc @ Vc.assume (Encoding.make_in_range ty term) @ Vc.assume valid,
              store,
              (sym, Some name) :: names ))
      ([], Store.empty, []) parameters
  in
  Theory.set_entry_names theory (List.rev entry_names);
  (vc, Store.snapshot_old store)

let read_parameter_value (store : Store.t) (parameter : Mir.parameter) =
  match parameter.local with
  | Self -> store.self
  | local -> Locals.find_opt (Locals.Core_local local) store.locals

let make_clause_context theory (clauses : Contracts.clauses) ~substitution
    ~(entry_parameters : Mir.parameter list) ~(entry_store : Store.t) ~(exit_store : Store.t)
    ~result ?final_result () =
  let env = Theory.env theory in
  let list_values store =
    let raw = List.filter_map (read_parameter_value store) entry_parameters in
    match (entry_parameters, raw) with
    | { local = Self; _ } :: _, _ :: rest
      when not
             (List.exists
                (fun (parameter : Mir.parameter) -> parameter.local = Self)
                clauses.parameters) ->
        rest
    | _ -> raw
  in
  let entry_vals = list_values entry_store in
  let exit_vals = list_values exit_store in
  let self = ref None and old_self = ref None and self_type = ref None in
  let locals, old_locals, types =
    List.fold_left
      (fun (locals, old_locals, types) (index, (parameter : Mir.parameter)) ->
        let ty = Encoding.substitute_type env substitution parameter.type_ in
        let entry_val = List.nth_opt entry_vals index in
        let exit_val = List.nth_opt exit_vals index in
        match parameter.local with
        | Self ->
            self := exit_val;
            old_self := entry_val;
            self_type := Some ty;
            (locals, old_locals, types)
        | local ->
            let key = Locals.Core_local local in
            let locals =
              Option.fold ~none:locals ~some:(fun t -> Locals.add key t locals) exit_val
            in
            let old_locals =
              Option.fold ~none:old_locals ~some:(fun t -> Locals.add key t old_locals) entry_val
            in
            (locals, old_locals, Locals.add key ty types))
      (Locals.empty, Locals.empty, Locals.empty)
      (List.mapi (fun i p -> (i, p)) clauses.parameters)
  in
  {
    Spec.theory;
    source = clauses.callee;
    substitution;
    locals;
    types;
    old_locals;
    self = !self;
    old_self = !old_self;
    self_type = !self_type;
    result;
    final_result;
    visited = None;
    lambdas = [||];
    binders = [];
    holds_when = [];
  }

let eval_body_cost theory metric path ~substitution ~self_type =
  let env = Theory.env theory in
  match (Env.find_source env.lookups path, Mir.read_code env.lookups.mir path) with
  | Some (source, _, _), Some { form = code; _ } ->
      let counter = Costs.make_operand_counter metric in
      Lower.lower_body_for_cost theory ~source ~substitution ~counter self_type code.body
  | _ -> None

let eval_initializer theory ~source ~substitution (code : Mir.t) =
  let returned_ref = ref None in
  let on_return _ returned _ =
    (match returned with Some term -> returned_ref := Some term | None -> ());
    []
  in
  try
    let vc =
      Lower.lower_body theory ~source ~substitution ~is_ghost:true ~lambdas:code.lambdas
        ~termination:None ~on_return Store.empty code.body
    in
    Option.map (fun term -> (term, Vc.collect_assumptions vc)) !returned_ref
  with Env.Unsupported _ -> None

let make_theory env =
  Theory.create env ~eval_formula:Spec.eval_for_axiom ~eval_body_cost ~eval_initializer ()

let is_capability_impl_method (lookups : Lookups.t) (path : Path.t) =
  match path with
  | Method { owner; _ } -> (
      match Interface.Definition.find_impl_interface lookups.interface owner with
      | Some interface ->
          Resolve.Names.find_kind lookups.interface.names interface.implements.trait
          = Some Resolve.Names.Capability
      | None -> false)
  | _ -> false

let list_capability_conditions ?(substitution = Types.no_substitution) capability
    (conditional_uses : Mir.conditional_use list) =
  List.concat_map
    (fun (conditional : Mir.conditional_use) ->
      if
        Types.may_use capability
          (Types.substitute_capabilities substitution
             (Types.make_capability_set [ conditional.capability ]))
      then conditional.unless
      else [])
    conditional_uses

let translate_function_under ~condition ~only_conditional ?ruled_out ~substitution
    (lookups : Lookups.t) (source : Env.source) ~path (contract : Mir.contract) (mir : Mir.t)
    (signature : Types.signature option) : Obligation.outcome * Types.condition list =
  let is_specification_only =
    match signature with Some signature -> signature.specification_only | None -> false
  in
  let uses =
    match signature with
    | Some signature -> signature.uses
    | None -> Types.make_capability_set [ Built_in Run_forever ]
  in
  let base_available = Conditions.decide_available lookups ~current:path ~condition uses in
  let available =
    match ruled_out with
    | Some cap ->
        Types.make_capability_set
          (List.filter (fun c -> Types.find_base c <> cap) (Types.list_capabilities base_available))
    | None -> base_available
  in
  let ruled_out_record =
    Option.map
      (fun cap : Env.ruled_out ->
        let reqs = list_capability_conditions ~substitution cap contract.conditional_uses in
        {
          capability = cap;
          condition = List.map (fun r -> Env.quote source r.Mir.clause.origin) reqs;
        })
      ruled_out
  in
  let terminates = is_specification_only || not (Types.may_use (Built_in Run_forever) available) in
  let env =
    Env.make lookups ~home:source.key ~current:path ~condition ~available ~declared_uses:uses
      ?ruled_out:ruled_out_record
      ~node:
        (Mir.Call_edges.resolve_node
           { interface = lookups.interface; mir = lookups.mir }
           path substitution)
      ~terminates ~measures:contract.decreases
      ~inherits_precondition:
        (Option.is_some (Interface.Impls.find_implemented_method lookups.interface path))
  in
  let theory = make_theory env in
  let cycle_vc =
    if only_conditional || Option.is_some ruled_out then []
    else Cycles.check_function env source path
  in
  if cycle_vc <> [] then
    ( {
        Obligation.obligations = Vc_gen.generate ~substitution theory cycle_vc;
        holes = [];
        evaluated_constants = [];
      },
      [] )
  else (
    Theory.ensure_assumed_laws theory;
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
    let param_vc, entry_store = bind_parameters theory substitution contract.parameters in
    let counts_provider_potential = is_capability_impl_method lookups path in
    let promise_cases =
      List.map
        (fun ((clauses : Contracts.clauses), clause_sub) ->
          let locals =
            List.fold_left
              (fun map (param_index, (param : Mir.parameter)) ->
                match List.nth_opt contract.parameters param_index with
                | Some entry_param -> (
                    match read_parameter_value entry_store entry_param with
                    | Some term -> Locals.add (Locals.Core_local param.local) term map
                    | None -> map)
                | None -> map)
              entry_store.locals
              (List.mapi (fun i p -> (i, p)) clauses.parameters)
          in
          let clause_entry_store = { entry_store with locals } in
          let case_promises =
            Charges.list_promises env clauses.callee locals clauses.costs
              ~inherited:clauses.inherited ~counts_provider_potential
          in
          (clause_sub, clause_entry_store, case_promises))
        all_cases
    in
    let promises = List.concat_map (fun (_, _, ps) -> ps) promise_cases in
    let cost_tracker =
      Charges.create_tracker theory ~substitution ~locals:entry_store.locals ~promises
        ~body:(Some mir.body)
    in
    let promise_sources =
      List.map (fun (p : Charges.promise) -> (p.counter, p.clause.holds_when)) promises
    in
    let loop_sources =
      if is_specification_only then []
      else Charges.list_loop_counters env entry_store.locals mir.body
    in
    let entry_store =
      if is_specification_only then entry_store
      else Store.init_costs entry_store (promise_sources @ loop_sources)
    in
    let no_alloc_vc =
      let trait_declaration =
        match (Interface.Impls.find_implemented_method lookups.interface path, path) with
        | Some { declaration; _ }, _ -> Some declaration
        | None, Method { owner; name; receiver }
          when Option.is_some
                 (Interface.Definition.find_trait_method lookups.interface owner ~name ~receiver) ->
            Some path
        | None, _ -> None
      in
      match Option.bind trait_declaration (Interface.Impls.read_signature lookups.interface) with
      | Some declared
        when condition = [] && lookups.may_abort env.node
             && Types.states_no_allocation declared.costs ->
          Vc.assert_check
            (Vc.make_check Whole_definition (May_not_return_under_no_allocation This_method)
               (Logic.Boolean false))
      | Some _ | None -> []
    in
    let promise_amounts_vc =
      if is_specification_only then []
      else Charges.check_promise_amounts theory ~substitution entry_store promises ~output
    in
    let active_decreases =
      if own.decreases <> [] then own.decreases
      else
        match inherited with
        | Some (trait_clauses, _) -> trait_clauses.decreases
        | None -> contract.decreases
    in
    let term_entry_vc, termination =
      Termination.create theory ~source ~substitution ~parameters:contract.parameters ~entry_store
        ~decreases:active_decreases ~conditional_uses:contract.conditional_uses
    in
    let eval_reqs (clauses : Contracts.clauses) clause_sub =
      let ctx =
        make_clause_context theory clauses ~substitution:clause_sub
          ~entry_parameters:contract.parameters ~entry_store ~exit_store:entry_store ~result:None ()
      in
      Spec.with_evaluating_requires path (fun () ->
          List.map (fun (req : Mir.requirement) -> (req, Spec.eval ctx req.clause)) clauses.requires)
    in
    let pre_vc =
      let own_reqs = eval_reqs own substitution in
      match (inherited, own_reqs) with
      | Some (trait_clauses, trait_sub), [] when env.inherits_precondition ->
          let trait_reqs = eval_reqs trait_clauses trait_sub in
          List.concat_map
            (fun (_, ev) -> Vc.assume_all ev.Spec.assumptions @ Vc.assume ev.term)
            trait_reqs
      | Some (trait_clauses, trait_sub), (first_own, _) :: _ when env.inherits_precondition ->
          let trait_reqs = eval_reqs trait_clauses trait_sub in
          let trait_assumes =
            List.concat_map (fun (_, ev) -> Vc.assume_all ev.Spec.assumptions) trait_reqs
          in
          let trait_guard = Logic.conjunction (List.map (fun (_, ev) -> ev.Spec.term) trait_reqs) in
          let impl_checks =
            Vc.scope
              (trait_assumes @ Vc.assume trait_guard
              @ List.concat_map
                  (fun ((req : Mir.requirement), ev) ->
                    Vc.assert_all ev.Spec.checks @ Vc.assume_all ev.assumptions
                    @ Vc.assert_check
                        (Vc.make_check ~holds_when:req.clause.holds_when
                           (Env.locate env source req.clause.origin)
                           (Impl_precondition { clause = Env.quote source req.clause.origin })
                           ev.term))
                  own_reqs)
          in
          let own_assumes =
            List.concat_map
              (fun (_, ev) ->
                Vc.assert_all ev.Spec.checks @ Vc.assume_all ev.assumptions @ Vc.assume ev.term)
              own_reqs
          in
          let trait_checks =
            trait_assumes
            @ List.concat_map
                (fun ((req : Mir.requirement), ev) ->
                  Vc.assert_check
                    (Vc.make_check
                       (Env.locate env source first_own.clause.origin)
                       (Trait_precondition
                          { clause = Env.quote trait_clauses.callee req.clause.origin })
                       ev.Spec.term))
                trait_reqs
          in
          impl_checks @ own_assumes @ trait_checks
      | _ ->
          List.concat_map
            (fun ((req : Mir.requirement), ev) ->
              let checks =
                List.map
                  (fun (c : Vc.check) ->
                    { c with fixes = Fixes.place_before_requires env req.clause.origin c.fixes })
                  ev.Spec.checks
              in
              Vc.assert_all checks @ Vc.assume_all ev.assumptions @ Vc.assume ev.term)
            own_reqs
    in
    let on_return (exit_store : Store.t) (returned : Logic.term option)
        (return_origin : Core.origin) =
      let exit_location = Env.locate env source return_origin in
      let ret_valid_vc =
        match (returned, output) with
        | Some term, Some out_ty
          when Theory.has_invariants theory out_ty
               && not (Store.is_known_valid exit_store out_ty term) -> (
            let goal, assumes = Theory.make_validity_with_assumptions theory out_ty term in
            match goal with
            | Logic.Boolean true -> []
            | goal ->
                Vc.assume_all assumes
                @ Vc.assert_check
                    (Vc.make_check exit_location
                       (Invariant_may_fail { type_ = out_ty; moment = Returned_value })
                       goal))
        | _ -> []
      in
      let mut_valid_vc =
        List.concat_map
          (fun (parameter : Mir.parameter) ->
            if parameter.mode <> Language.Mode.Mut then []
            else
              let ty = Encoding.substitute_type env substitution parameter.type_ in
              if not (Theory.has_invariants theory ty) then []
              else
                match (parameter.local, read_parameter_value exit_store parameter) with
                | Self, Some term -> (
                    if Store.is_known_valid exit_store ty term then []
                    else
                      let goal, assumes =
                        Theory.make_validity_with_assumptions theory ~includes_ranges:false ty term
                      in
                      match goal with
                      | Logic.Boolean true -> []
                      | goal ->
                          Vc.assume_all assumes
                          @ Vc.assert_check
                              (Vc.make_check exit_location
                                 (Invariant_may_fail { type_ = ty; moment = Self_at_return })
                                 goal))
                | _, Some term -> (
                    if Store.is_known_valid exit_store ty term then []
                    else
                      let goal, assumes =
                        Theory.make_validity_with_assumptions theory ~includes_ranges:false ty term
                      in
                      match goal with
                      | Logic.Boolean true -> []
                      | goal ->
                          Vc.assume_all assumes
                          @ Vc.assert_check
                              (Vc.make_check exit_location
                                 (Invariant_may_fail
                                    {
                                      type_ = ty;
                                      moment =
                                        Mut_parameter_at_return (Env.read_parameter_name parameter);
                                    })
                                 goal))
                | _, None -> [])
          contract.parameters
      in
      let ensures_vc =
        List.concat_map
          (fun ((clauses : Contracts.clauses), clause_sub) ->
            let ctx =
              make_clause_context theory clauses ~substitution:clause_sub
                ~entry_parameters:contract.parameters ~entry_store ~exit_store ~result:returned ()
            in
            List.concat_map
              (fun (ensured : Mir.formula) ->
                let ev = Spec.eval ctx ensured in
                let check =
                  Vc.make_check ~holds_when:ensured.holds_when
                    ~cited:(clauses.callee.key, ensured.origin)
                    exit_location
                    (Postcondition
                       {
                         clause = Env.quote clauses.callee ensured.origin;
                         promiser =
                           (if clauses.inherited then Some (Contracts.find_promiser clauses.callee)
                            else None);
                         moment = At_return;
                       })
                    ev.term
                in
                Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check)
              clauses.ensures)
          all_cases
      in
      let cost_promises_vc =
        if is_specification_only then []
        else
          List.concat_map
            (fun (clause_sub, clause_entry_store, case_promises) ->
              List.concat_map
                (fun (promise : Charges.promise) ->
                  Charges.check_promise
                    ~cited:(promise.written_in.key, promise.clause.origin)
                    theory ~substitution:clause_sub exit_store promise ~at:clause_entry_store
                    ~result:returned ~final_result:None ~location:exit_location)
                case_promises)
            promise_cases
      in
      ret_valid_vc @ mut_valid_vc @ ensures_vc @ cost_promises_vc
    in
    let lend_output =
      match signature with
      | Some { output = Lends (mode, ty); _ } ->
          Some (mode, Encoding.substitute_type env substitution ty)
      | _ -> None
    in
    let on_yield (exit_store : Store.t) (mode : Language.Mode.t) (lent_term : Logic.term) write_back
        (yield_origin : Core.origin) =
      let exit_location = Env.locate env source yield_origin in
      let lend_ty = match lend_output with Some (_, ty) -> Some ty | None -> output in
      let part_valid_vc =
        match lend_ty with
        | Some ty
          when Theory.has_invariants theory ty && not (Store.is_known_valid exit_store ty lent_term)
          -> (
            let goal, assumes =
              Theory.make_validity_with_assumptions theory ~includes_ranges:false ty lent_term
            in
            match goal with
            | Logic.Boolean true -> []
            | goal ->
                Vc.assume_all assumes
                @ Vc.assert_check
                    (Vc.make_check exit_location
                       (Invariant_may_fail { type_ = ty; moment = Part_lent })
                       goal))
        | _ -> []
      in
      let check_ensures_for ~moment ~final_result ~predicate store =
        List.concat_map
          (fun ((clauses : Contracts.clauses), clause_sub) ->
            let ctx =
              make_clause_context theory clauses ~substitution:clause_sub
                ~entry_parameters:contract.parameters ~entry_store ~exit_store:store
                ~result:(Some lent_term) ?final_result ()
            in
            List.concat_map
              (fun (ensured : Mir.formula) ->
                if not (predicate ensured) then []
                else
                  let ev = Spec.eval ctx ensured in
                  let check =
                    Vc.make_check ~holds_when:ensured.holds_when
                      ~cited:(clauses.callee.key, ensured.origin)
                      exit_location
                      (Postcondition
                         {
                           clause = Env.quote clauses.callee ensured.origin;
                           promiser =
                             (if clauses.inherited then
                                Some (Contracts.find_promiser clauses.callee)
                              else None);
                           moment;
                         })
                      ev.term
                  in
                  Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check)
              clauses.ensures)
          all_cases
      in
      let where_lent_vc =
        check_ensures_for ~moment:Where_lent ~final_result:None
          ~predicate:(fun ensured ->
            mode <> Language.Mode.Mut || not (Spec.holds_at_lend_end ensured))
          exit_store
      in
      let lend_end_vc =
        if mode <> Language.Mode.Mut then []
        else
          let final_ty = Option.value lend_ty ~default:Types.unit in
          let final_term =
            Logic.Symbol
              (Symbols.fresh (Theory.symbols theory) "final_result" (Encoding.sort_of final_ty))
          in
          let final_valid = Theory.make_validity theory final_ty final_term in
          let write_vc, final_store =
            match write_back with
            | Some write -> write exit_store final_term
            | None -> ([], exit_store)
          in
          let finish_vc, final_store = Store.finish_all_lends final_store in
          let mut_valid_vc =
            List.concat_map
              (fun (parameter : Mir.parameter) ->
                if parameter.mode <> Language.Mode.Mut then []
                else
                  let ty = Encoding.substitute_type env substitution parameter.type_ in
                  if not (Theory.has_invariants theory ty) then []
                  else
                    match (parameter.local, read_parameter_value final_store parameter) with
                    | Self, Some term -> (
                        if Store.is_known_valid final_store ty term then []
                        else
                          let goal, assumes =
                            Theory.make_validity_with_assumptions theory ~includes_ranges:false ty
                              term
                          in
                          match goal with
                          | Logic.Boolean true -> []
                          | goal ->
                              Vc.assume_all assumes
                              @ Vc.assert_check
                                  (Vc.make_check exit_location
                                     (Invariant_may_fail { type_ = ty; moment = Self_at_return })
                                     goal))
                    | _, Some term -> (
                        if Store.is_known_valid final_store ty term then []
                        else
                          let goal, assumes =
                            Theory.make_validity_with_assumptions theory ~includes_ranges:false ty
                              term
                          in
                          match goal with
                          | Logic.Boolean true -> []
                          | goal ->
                              Vc.assume_all assumes
                              @ Vc.assert_check
                                  (Vc.make_check exit_location
                                     (Invariant_may_fail
                                        {
                                          type_ = ty;
                                          moment =
                                            Mut_parameter_at_return
                                              (Env.read_parameter_name parameter);
                                        })
                                     goal))
                    | _, None -> [])
              contract.parameters
          in
          let at_lend_end_vc =
            check_ensures_for ~moment:At_lend_end ~final_result:(Some final_term)
              ~predicate:Spec.holds_at_lend_end final_store
          in
          Vc.assume final_valid @ write_vc @ finish_vc @ mut_valid_vc @ at_lend_end_vc
      in
      let yield_cost_vc =
        if is_specification_only then []
        else
          List.concat_map
            (fun (clause_sub, clause_entry_store, case_promises) ->
              List.concat_map
                (fun (promise : Charges.promise) ->
                  Charges.check_promise
                    ~cited:(promise.written_in.key, promise.clause.origin)
                    theory ~substitution:clause_sub exit_store promise ~at:clause_entry_store
                    ~result:(Some lent_term) ~final_result:None ~location:exit_location)
                case_promises)
            promise_cases
      in
      part_valid_vc @ where_lent_vc @ lend_end_vc @ yield_cost_vc
    in
    let callbacks =
      List.filter_map
        (fun (index, cb) ->
          match List.nth_opt contract.parameters index with
          | Some parameter ->
              Some (Locals.Core_local parameter.local, Env.read_parameter_name parameter, cb)
          | None -> None)
        contract.callbacks
    in
    let entry_store =
      List.fold_left
        (fun store (key, name, contract) ->
          Store.record_callable store key (Callback_parameter { name; contract }))
        entry_store callbacks
    in
    let impl_cap_vc =
      match inherited with
      | Some (trait_clauses, trait_sub) when own.conditional_uses <> [] ->
          let trait_reqs = eval_reqs trait_clauses trait_sub in
          let trait_req_assumes =
            List.concat_map
              (fun (_, ev) -> Vc.assume_all ev.Spec.assumptions @ Vc.assume ev.term)
              trait_reqs
          in
          let trait_ctx =
            make_clause_context theory trait_clauses ~substitution:trait_sub
              ~entry_parameters:contract.parameters ~entry_store ~exit_store:entry_store
              ~result:None ()
          in
          let own_ctx =
            make_clause_context theory own ~substitution ~entry_parameters:contract.parameters
              ~entry_store ~exit_store:entry_store ~result:None ()
          in
          List.concat_map
            (fun (conditional : Mir.conditional_use) ->
              match
                list_capability_conditions ~substitution:trait_sub conditional.capability
                  trait_clauses.conditional_uses
              with
              | [] -> []
              | trait_conditions ->
                  let trait_cond_vc =
                    List.concat_map
                      (fun (req : Mir.requirement) ->
                        let ev = Spec.eval trait_ctx req.clause in
                        Vc.assume_all ev.assumptions @ Vc.assume ev.term)
                      trait_conditions
                  in
                  let own_checks =
                    List.concat_map
                      (fun (req : Mir.requirement) ->
                        let ev = Spec.eval own_ctx req.clause in
                        Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
                        @ Vc.assert_check
                            (Vc.make_check
                               (Env.locate env source req.clause.origin)
                               (Impl_capability_condition
                                  {
                                    capability = conditional.capability;
                                    clause = Env.quote source req.clause.origin;
                                  })
                               ev.term))
                      conditional.unless
                  in
                  Vc.scope (trait_req_assumes @ trait_cond_vc @ own_checks))
            own.conditional_uses
      | _ -> []
    in
    let ruled_out_assumes_vc =
      match ruled_out with
      | Some cap -> (
          let assume_from (clauses : Contracts.clauses) clause_sub =
            let clause_ctx =
              make_clause_context theory clauses ~substitution:clause_sub
                ~entry_parameters:contract.parameters ~entry_store ~exit_store:entry_store
                ~result:None ()
            in
            Spec.with_evaluating_requires path (fun () ->
                List.concat_map
                  (fun (req : Mir.requirement) ->
                    let ev = Spec.eval clause_ctx req.clause in
                    Vc.assume_all ev.assumptions @ Vc.assume ev.term)
                  (list_capability_conditions ~substitution:clause_sub cap clauses.conditional_uses))
          in
          let own_vc = assume_from own substitution in
          if own_vc <> [] then own_vc
          else
            match inherited with
            | Some (trait_clauses, trait_sub) -> assume_from trait_clauses trait_sub
            | None -> [])
      | None -> []
    in
    let defaults_vc =
      if only_conditional || Option.is_some ruled_out then []
      else
        match Mir.read_defaults lookups.mir path with
        | Some { form = defaults; _ } ->
            List.concat_map
              (fun ({ variant; name; value = { tree; _ } } : Mir.code Mir.default) ->
                let default_path = Path.Default { owner = path; variant; name } in
                let default_cycle_vc = Cycles.check_constant env source default_path tree in
                if default_cycle_vc <> [] then Vc.scope default_cycle_vc
                else
                  let param_ty =
                    List.find_map
                      (fun (param : Mir.parameter) ->
                        if Env.read_parameter_name param = name then
                          Some (Encoding.substitute_type env substitution param.type_)
                        else None)
                      contract.parameters
                  in
                  let on_default_return exit_store returned return_origin =
                    match (returned, param_ty) with
                    | Some term, Some ty
                      when Theory.has_invariants theory ty
                           && not (Store.is_known_valid exit_store ty term) -> (
                        let goal, assumes = Theory.make_validity_with_assumptions theory ty term in
                        match goal with
                        | Logic.Boolean true -> []
                        | goal ->
                            Vc.assume_all assumes
                            @ Vc.assert_check
                                (Vc.make_check
                                   (Env.locate env source return_origin)
                                   (Invariant_may_fail { type_ = ty; moment = Built_here })
                                   goal))
                    | _ -> []
                  in
                  Vc.scope
                    (Lower.lower_body theory ~source ~substitution ~is_ghost:false
                       ~lambdas:tree.lambdas ~termination:None ~on_return:on_default_return
                       Store.empty tree.body))
              defaults
        | None -> []
    in
    let body_vc =
      Lower.lower_body theory ~source ~substitution ~is_ghost:is_specification_only
        ~lambdas:mir.lambdas ~callbacks ~charges:cost_tracker ~termination:(Some termination)
        ~on_return ~on_yield entry_store mir.body
    in
    let body_rec_vc = Termination.check_body termination mir.body in
    let full_vc =
      defaults_vc @ param_vc @ pre_vc @ impl_cap_vc @ ruled_out_assumes_vc @ no_alloc_vc
      @ promise_amounts_vc @ term_entry_vc @ body_vc @ body_rec_vc
    in
    ( {
        Obligation.obligations = Vc_gen.generate ~substitution ~only_conditional theory full_vc;
        holes = Theory.list_holes theory;
        evaluated_constants = Theory.list_evaluated_constants theory;
      },
      Theory.list_undecided_conditions theory ))

let collect_conditional_runs (lookups : Lookups.t) ~(source : Env.source) ~path ~substitution
    (contract : Mir.contract) (mir : Mir.t) (signature : Types.signature option) =
  let base_env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let loop_conditions =
    let conds = ref [] in
    let rec visit (block : Mir.block) =
      List.iter
        (fun (stmt : Mir.statement) ->
          (match stmt.kind with
          | While { loop; _ } | For { loop; _ } ->
              List.iter
                (function
                  | Mir.Cost cost -> conds := (substitution, cost.holds_when) :: !conds
                  | Mir.Invariant formula -> conds := (substitution, formula.holds_when) :: !conds
                  | Mir.Decreases formulas ->
                      List.iter
                        (fun (f : Mir.formula) -> conds := (substitution, f.holds_when) :: !conds)
                        formulas)
                loop.clauses
          | _ -> ());
          List.iter visit (Mir.list_nested_blocks stmt))
        block.statements
    in
    visit mir.body.code;
    !conds
  in
  let raw_conditions =
    (match signature with
      | Some signature ->
          List.filter_map
            (function
              | Types.Capability_unless { unless; _ } -> Some (Types.no_substitution, unless)
              | _ -> None)
            (Types.list_capabilities signature.uses)
      | None -> [])
    @ List.map
        (fun (req : Mir.requirement) -> (substitution, req.clause.holds_when))
        contract.requires
    @ List.map (fun (clause : Mir.formula) -> (substitution, clause.holds_when)) contract.ensures
    @ List.map (fun (clause : Mir.formula) -> (substitution, clause.holds_when)) contract.decreases
    @ List.map (fun (cost : Mir.cost) -> (substitution, cost.holds_when)) contract.costs
    @ loop_conditions
    @ List.concat_map
        (fun ((clauses : Contracts.clauses), sub) ->
          List.map (fun (clause : Mir.formula) -> (sub, clause.holds_when)) clauses.ensures
          @ List.map (fun (clause : Mir.formula) -> (sub, clause.holds_when)) clauses.decreases
          @ List.map (fun (cost : Mir.cost) -> (sub, cost.holds_when)) clauses.costs)
        (Contracts.list_added_clauses base_env path)
  in
  List.fold_left
    (fun acc (sub, cond) ->
      match Conditions.decide base_env ~substitution:sub cond with
      | Elsewhere (Some undecided) when not (List.mem undecided acc) -> acc @ [ undecided ]
      | _ -> acc)
    [] raw_conditions

let translate_function ?(substitution = Types.no_substitution) (lookups : Lookups.t)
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
    translate_function_under ~condition:[] ~only_conditional:false ~substitution lookups source
      ~path contract mir signature
  in
  let ruled_out_runs =
    match signature with
    | Some signature ->
        List.filter_map
          (function
            | Types.Capability_unless_values cap ->
                Some
                  (fst
                     (translate_function_under ~condition:[] ~only_conditional:false ~ruled_out:cap
                        ~substitution lookups source ~path contract mir (Some signature)))
            | _ -> None)
          (Types.list_capabilities signature.uses)
    | None -> []
  in
  let static_conditions =
    collect_conditional_runs lookups ~source ~path ~substitution contract mir signature
  in
  let extra_conditions =
    List.fold_left
      (fun acc cond -> if List.mem cond acc then acc else acc @ [ cond ])
      static_conditions dynamic_conditions
  in
  let extras =
    List.map
      (fun condition ->
        fst
          (translate_function_under ~condition ~only_conditional:true ~substitution lookups source
             ~path contract mir signature))
      extra_conditions
  in
  match ruled_out_runs @ extras with [] -> base | more -> merge_outcomes (base :: more)

let translate_type (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let theory = make_theory env in
  let interface, ty =
    match Interface.Definition.find_interface lookups.interface path with
    | Some (Interface.Environment.Type_interface interface) ->
        ( interface,
          Types.Named { path; arguments = Types.list_generic_arguments interface.type_generics } )
    | _ -> Env.raise_bug "%s is not a type" (Path.show path)
  in
  let cycle_vc = Cycles.check_type env source path ty in
  if cycle_vc <> [] then
    {
      Obligation.obligations = Vc_gen.generate theory cycle_vc;
      holes = [];
      evaluated_constants = [];
    }
  else (
    Theory.ensure_assumed_laws theory;
    let clause_vc =
      match Mir.read_type_clauses lookups.mir path with
      | Some { form = { invariants; potential }; _ } ->
          let sym = Symbols.fresh (Theory.symbols theory) "value" (Encoding.sort_of ty) in
          let value = Logic.Symbol sym in
          let store = Store.snapshot_old (Store.bind_self Store.empty ty value) in
          let valid_fields = Theory.make_validity theory ~includes_invariants:false ty value in
          let inv_vc =
            List.concat_map
              (fun (invariant : Mir.requirement) ->
                let ctx =
                  Store.to_spec_context theory ~source ~substitution:Types.no_substitution store
                in
                let ev = Spec.eval ctx invariant.clause in
                Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assume ev.term)
              invariants
          in
          let pot_vc =
            match potential with
            | Some written ->
                let ctx =
                  Store.to_spec_context theory ~source ~substitution:Types.no_substitution store
                in
                let ev = Spec.eval ctx written in
                let check =
                  Vc.make_check
                    (Env.locate env source written.origin)
                    (Negative_potential { type_ = ty })
                    (Logic.less_equal (Logic.int 0) ev.term)
                in
                Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check
            | None -> []
          in
          Vc.scope (Vc.assume valid_fields @ inv_vc @ pot_vc)
      | None -> []
    in
    let defaults_vc =
      match Mir.read_defaults lookups.mir path with
      | Some { form = defaults; _ } ->
          List.concat_map
            (fun ({ variant; name; value = { tree; _ } } : Mir.code Mir.default) ->
              let field_ty = Encoding.find_field_type env ty variant name in
              let on_return exit_store returned return_origin =
                match (returned, field_ty) with
                | Some term, Some field_ty
                  when Theory.has_invariants theory field_ty
                       && not (Store.is_known_valid exit_store field_ty term) -> (
                    let goal, assumes =
                      Theory.make_validity_with_assumptions theory field_ty term
                    in
                    match goal with
                    | Logic.Boolean true -> []
                    | goal ->
                        Vc.assume_all assumes
                        @ Vc.assert_check
                            (Vc.make_check
                               (Env.locate env source return_origin)
                               (Invariant_may_fail { type_ = field_ty; moment = Built_here })
                               goal))
                | _ -> []
              in
              Vc.scope
                (Lower.lower_body theory ~source ~substitution:Types.no_substitution ~is_ghost:false
                   ~termination:None ~on_return Store.empty tree.body))
            defaults
      | None -> []
    in
    let derived_default_vc =
      if
        List.exists (Path.equal (Well_known.make_path Default)) interface.derives
        && Theory.has_invariants theory ty
      then
        let derived_path =
          Path.Method
            {
              owner = Path.Derived { type_ = path; trait = Well_known.make_path Default };
              name = "default";
              receiver = Static;
            }
        in
        match Mir.read_code lookups.mir derived_path with
        | Some { form = code; _ } ->
            let on_return _ _ _ = [] in
            Vc.scope
              (Lower.lower_body theory ~source ~substitution:Types.no_substitution ~is_ghost:false
                 ~derived_default_for:ty ~termination:None ~on_return Store.empty code.body)
        | None -> []
      else []
    in
    let vc = clause_vc @ defaults_vc @ derived_default_vc in
    {
      Obligation.obligations = Vc_gen.generate theory vc;
      holes = Theory.list_holes theory;
      evaluated_constants = Theory.list_evaluated_constants theory;
    })

let translate_constant (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let theory = make_theory env in
  match Mir.read_initializer lookups.mir path with
  | Some { form = code; _ } ->
      let cycle_vc = Cycles.check_constant env source path code in
      if cycle_vc <> [] then
        {
          Obligation.obligations = Vc_gen.generate theory cycle_vc;
          holes = [];
          evaluated_constants = [];
        }
      else (
        Theory.ensure_assumed_laws theory;
        let ty =
          Encoding.substitute_type env Types.no_substitution
            (Interface.Definition.read_constant_type lookups.interface path)
        in
        let on_return exit_store returned return_origin =
          match returned with
          | Some term
            when Theory.has_invariants theory ty && not (Store.is_known_valid exit_store ty term)
            -> (
              let goal, assumes = Theory.make_validity_with_assumptions theory ty term in
              match goal with
              | Logic.Boolean true -> []
              | goal ->
                  Vc.assume_all assumes
                  @ Vc.assert_check
                      (Vc.make_check
                         (Env.locate env source return_origin)
                         (Invariant_may_fail { type_ = ty; moment = Returned_value })
                         goal))
          | _ -> []
        in
        let vc =
          Lower.lower_body theory ~source ~substitution:Types.no_substitution ~is_ghost:false
            ~termination:None ~on_return Store.empty code.body
        in
        {
          Obligation.obligations = Vc_gen.generate theory vc;
          holes = Theory.list_holes theory;
          evaluated_constants = Theory.list_evaluated_constants theory;
        })
  | None -> Env.raise_bug "the constant `%s` has no MIR" (Path.show path)
