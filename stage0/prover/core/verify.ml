let merge_outcomes (outcomes : Obligation.outcome list) : Obligation.outcome =
  {
    obligations =
      List.concat_map (fun (outcome : Obligation.outcome) -> outcome.obligations) outcomes;
    holes =
      List.sort_uniq compare
        (List.concat_map (fun (outcome : Obligation.outcome) -> outcome.holes) outcomes);
    evaluated_constants =
      List.sort_uniq Path.compare
        (List.concat_map
           (fun (outcome : Obligation.outcome) -> outcome.evaluated_constants)
           outcomes);
  }

let eval_initializer ~axioms (env : Env.t) (symbols : Symbols.t) ~source ~substitution
    (code : Mir.t) =
  try
    let sink = Obligations.create_collector ~assume_asserts:false env symbols axioms in
    let state =
      State.create ~sink ~hooks:Lower.hooks ~lambda_costs:(State.create_lambda_costs ()) ~source
        ~substitution ~lambdas:code.lambdas ~is_ghost:false ()
    in
    let out = Lower.lower_body state code.body in
    Option.map
      (fun term -> (term, Obligations.collected_assumptions sink))
      (State.merge_return_values out.exits.returns)
  with Env.Unsupported _ -> None

let rec drop_parameter_branches parameter_symbols (term : Logic.term) =
  if not (Logic.mentions parameter_symbols term) then Some term
  else
    match term with
    | Logic.Operation (((Add | Subtract | Multiply | Negate) as op), args) ->
        let bounded = List.filter_map (drop_parameter_branches parameter_symbols) args in
        if List.length bounded = List.length args then Some (Logic.Operation (op, bounded))
        else None
    | Logic.Operation (Ite, [ _; left; right ]) -> (
        match
          ( drop_parameter_branches parameter_symbols left,
            drop_parameter_branches parameter_symbols right )
        with
        | Some left_bound, Some right_bound -> Some (Logic.larger left_bound right_bound)
        | _ -> None)
    | _ -> None

let eval_body_cost ~axioms (env : Env.t) (symbols : Symbols.t) metric path
    (signature : Types.signature) ~substitution ~self_type:_ =
  let has_mut =
    (match signature.receiver with Some (Language.Mode.Mut, _) -> true | _ -> false)
    || List.exists
         (fun (param : Types.parameter_info) -> param.mode = Language.Mode.Mut)
         signature.parameters
  in
  match
    ( has_mut || env.lookups.list_recursion_group path <> [],
      signature.output,
      Env.find_source env.lookups path,
      Mir.read_code env.lookups.mir path )
  with
  | false, Types.Returns declared_output, Some (source, _, _), Some { form = code; _ } -> (
      try
        let counter = Costs.make_operand_counter metric in
        let lambda_costs = State.create_lambda_costs () in
        let result_type = Encoding.substitute_type env substitution declared_output in
        let sink = Obligations.create_collector ~assume_asserts:false env symbols axioms in
        let tracker =
          Charges.create_tracker env symbols ~substitution ~promises:[] ~body:(Some code.body)
        in
        let base_state =
          State.init_costs
            (State.create ~sink ~hooks:Lower.hooks ~lambda_costs ~source ~substitution
               ~lambdas:code.lambdas ~charges:tracker ~is_ghost:false ())
            [ (counter, []) ]
        in
        let bound_state, param_syms =
          List.fold_left
            (fun (current, syms) param_id ->
              match code.body.locals.(param_id) with
              | { kind = Source { local; _ }; type_; _ } ->
                  let ty = Encoding.substitute_type env substitution type_ in
                  let sym = Symbols.fresh_constant symbols "parameter" (Encoding.sort_of ty) in
                  (State.bind current (Locals.Core_local local) ty (Logic.Symbol sym), sym :: syms)
              | { kind = Temporary | Lent _; _ } -> (current, syms))
            (base_state, []) code.body.parameters
        in
        let state = State.snapshot_old bound_state in
        Locals.iter
          (fun key term ->
            Option.iter
              (fun ty -> State.assume_raw state (Validity_theory.make_valid_term env ty term))
              (Locals.find_opt key state.types))
          state.locals;
        let out = Lower.lower_body state code.body in
        let spents =
          List.map
            (fun ({ state = ret_state; value; _ } : State.return_exit) ->
              let raw = State.lookup_spent ret_state counter in
              match (metric, value) with
              | Language.Metric.Time, Some res ->
                  Logic.add raw (Potentials.compute_potential env symbols result_type res)
              | _ -> raw)
            out.exits.returns
        in
        match spents with
        | [] -> None
        | first :: rest ->
            let most = List.fold_left Logic.larger first rest in
            Option.map
              (fun bound ->
                let bound =
                  match counter.counting with
                  | Units -> Costs.reduce_constants bound
                  | At_most | Exactly -> bound
                in
                (bound, Obligations.collected_assumptions sink))
              (drop_parameter_branches param_syms most)
      with Env.Unsupported _ -> None)
  | _ -> None

let create_session ?symbols ?substitution ?only_conditional ?induction_bound (env : Env.t) =
  let symbols = match symbols with Some existing -> existing | None -> Symbols.create () in
  let lambda_costs = State.create_lambda_costs () in
  let empty_callbacks : Axioms.callbacks =
    {
      eval_formula =
        (fun ~limiting:_ ~source:_ ~substitution:_ ~self:_ ~locals:_ ~result:_ ~binders:_ _ ->
          Env.raise_bug "axiom callbacks used before initialization");
      eval_initializer = (fun ~source:_ ~substitution:_ _ -> None);
      eval_body_cost = (fun _ _ _ ~substitution:_ ~self_type:_ -> None);
      find_lambda_cost = (fun _ _ -> None);
      induction_bound;
      find_induction_premise = None;
    }
  in
  let axioms = Axioms.create env symbols empty_callbacks in
  let make_callbacks ?find_induction_premise () : Axioms.callbacks =
    {
      eval_formula =
        (fun ~limiting ~source ~substitution ~self ~locals ~result ~binders formula ->
          Lower.eval_formula_for_axiom ~axioms ~lambda_costs env symbols ~in_axiom:true ~limiting
            ~source ~substitution ~self ~locals ~result ~binders formula);
      eval_initializer = eval_initializer ~axioms env symbols;
      eval_body_cost = eval_body_cost ~axioms env symbols;
      find_lambda_cost = State.find_lambda_cost lambda_costs;
      induction_bound;
      find_induction_premise;
    }
  in
  Axioms.set_callbacks axioms (make_callbacks ());
  let sink = Obligations.create ?substitution ?only_conditional env symbols axioms in
  (symbols, lambda_costs, axioms, sink, make_callbacks)

let bind_parameters (base_state : State.t) (parameters : Mir.parameter list) =
  let env = base_state.env and symbols = State.symbols base_state in
  let state =
    List.fold_left
      (fun current (parameter : Mir.parameter) ->
        let ty = Encoding.substitute_type env base_state.substitution parameter.type_ in
        let label =
          match parameter.local with
          | Self -> "self"
          | _ -> "parameter." ^ Env.read_parameter_name parameter
        in
        let term = Symbols.fresh symbols label (Encoding.sort_of ty) in
        State.assume_raw current (Encoding.make_in_range ty term);
        State.assume_raw current (Validity_theory.make_valid_term env ty term);
        State.note_valid (State.bind current (Locals.Core_local parameter.local) ty term) ty term)
      base_state parameters
  in
  State.snapshot_old state

let make_clause_state (clauses : Contracts.clauses) ~substitution
    ~(entry_parameters : Mir.parameter list) ~(entry_state : State.t) ~(exit_state : State.t)
    ~result ?final_result ?evaluating_requires () =
  let list_values (state : State.t) =
    let raw =
      List.filter_map
        (fun (parameter : Mir.parameter) ->
          Locals.find_opt (Locals.Core_local parameter.local) state.locals)
        entry_parameters
    in
    let values =
      match (entry_parameters, raw) with
      | { local = Self; _ } :: _, _ :: rest
        when not
               (List.exists (fun (param : Mir.parameter) -> param.local = Self) clauses.parameters)
        ->
          rest
      | _ -> raw
    in
    List.mapi (fun index value -> (index, value)) values
  in
  State.bind_clauses exit_state clauses ~substitution ~entries:(list_values entry_state)
    ~exits:(list_values exit_state) ~result ?final_result ?evaluating_requires ()

let make_entry_clause_state clauses ~substitution ~parameters ~entry_state ?evaluating_requires () =
  make_clause_state clauses ~substitution ~entry_parameters:parameters ~entry_state
    ~exit_state:entry_state ~result:None ?evaluating_requires ()

let list_capability_conditions ~substitution capability
    (conditional_uses : Mir.conditional_use list) =
  List.concat_map
    (fun (clause : Mir.conditional_use) ->
      let capability_set =
        Types.substitute_capabilities substitution (Types.make_capability_set [ clause.capability ])
      in
      if Types.may_use capability capability_set then clause.unless else [])
    conditional_uses

let check_preconditions (entry_state : State.t) ~path ~parameters ~(own : Contracts.clauses)
    ~inherited ~ruled_out =
  let env = entry_state.env
  and source = entry_state.source
  and substitution = entry_state.substitution in
  let make_req_state (target_state : State.t) clauses clause_sub =
    let bound =
      make_entry_clause_state clauses ~substitution:clause_sub ~parameters ~entry_state
        ~evaluating_requires:[ path ] ()
    in
    {
      bound with
      sink = target_state.sink;
      condition = target_state.condition;
      termination = entry_state.termination;
    }
  in
  let assume_reqs target_state ~emit_checks clauses clause_sub =
    let req_state = make_req_state target_state clauses clause_sub in
    List.iter
      (fun (req : Mir.requirement) ->
        let term = State.eval_formula req_state ~emit_checks req.clause in
        State.assume target_state term)
      clauses.requires
  in
  (match (inherited, own.requires) with
  | Some (trait_clauses, trait_sub), [] when env.inherits_precondition ->
      assume_reqs entry_state ~emit_checks:false trait_clauses trait_sub
  | Some (trait_clauses, trait_sub), first_own :: _ when env.inherits_precondition ->
      State.scoped entry_state (fun impl_state ->
          assume_reqs impl_state ~emit_checks:false trait_clauses trait_sub;
          let own_state = make_req_state impl_state own substitution in
          List.iter
            (fun (req : Mir.requirement) ->
              let term = State.eval_formula own_state ~emit_checks:true req.clause in
              State.assert_ impl_state
                (Check.make ~holds_when:req.clause.holds_when
                   (Env.locate env source req.clause.origin)
                   (Impl_precondition { clause = Env.quote source req.clause.origin })
                   term))
            own.requires);
      assume_reqs entry_state ~emit_checks:true own substitution;
      let trait_state = make_req_state entry_state trait_clauses trait_sub in
      List.iter
        (fun (req : Mir.requirement) ->
          let term = State.eval_formula trait_state ~emit_checks:false req.clause in
          State.assert_ entry_state
            (Check.make
               (Env.locate env source first_own.clause.origin)
               (Trait_precondition { clause = Env.quote trait_clauses.callee req.clause.origin })
               term))
        trait_clauses.requires
  | _ -> assume_reqs entry_state ~emit_checks:true own substitution);
  (match inherited with
  | Some (trait_clauses, trait_sub) when own.conditional_uses <> [] ->
      List.iter
        (fun (conditional : Mir.conditional_use) ->
          match
            list_capability_conditions ~substitution:trait_sub conditional.capability
              trait_clauses.conditional_uses
          with
          | [] -> ()
          | trait_conditions ->
              State.scoped entry_state (fun cap_state ->
                  assume_reqs cap_state ~emit_checks:false trait_clauses trait_sub;
                  let trait_state = make_req_state cap_state trait_clauses trait_sub
                  and own_state = make_req_state cap_state own substitution in
                  List.iter
                    (fun (req : Mir.requirement) ->
                      let term = State.eval_formula trait_state ~emit_checks:false req.clause in
                      State.assume cap_state term)
                    trait_conditions;
                  List.iter
                    (fun (req : Mir.requirement) ->
                      let term = State.eval_formula own_state ~emit_checks:true req.clause in
                      State.assert_ cap_state
                        (Check.make
                           (Env.locate env source req.clause.origin)
                           (Impl_capability_condition
                              {
                                capability = conditional.capability;
                                clause = Env.quote source req.clause.origin;
                              })
                           term))
                    conditional.unless))
        own.conditional_uses
  | _ -> ());
  Option.iter
    (fun capability ->
      let assume_from (clauses : Contracts.clauses) clause_sub =
        match
          list_capability_conditions ~substitution:clause_sub capability clauses.conditional_uses
        with
        | [] -> false
        | conditions ->
            let req_state = make_req_state entry_state clauses clause_sub in
            List.iter
              (fun (req : Mir.requirement) ->
                let term = State.eval_formula req_state ~emit_checks:false req.clause in
                State.assume entry_state term)
              conditions;
            true
      in
      if not (assume_from own substitution) then
        Option.iter (fun (tc, ts) -> ignore (assume_from tc ts)) inherited)
    ruled_out

let check_trait_no_allocation_abort (state : State.t) ~condition ~path =
  let env = state.env in
  let lookups = env.lookups in
  let trait_decl =
    match (Interface.Impls.find_implemented_method lookups.interface path, path) with
    | Some { declaration; _ }, _ -> Some declaration
    | None, Method { owner; name }
      when Option.is_some (Interface.Definition.find_trait_method lookups.interface owner ~name) ->
        Some path
    | _ -> None
  in
  match Option.bind trait_decl (Interface.Impls.read_signature lookups.interface) with
  | Some declared
    when condition = [] && lookups.may_abort env.node && Types.states_no_allocation declared.costs
    ->
      State.assert_ state
        (Check.make Whole_definition (May_not_return_under_no_allocation This_method)
           (Logic.Boolean false))
  | _ -> ()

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

let bind_callback_parameters (entry_state : State.t) ~parameters ~(own : Contracts.clauses)
    ~inherited =
  let env = entry_state.env in
  let bind_param state index callback inherited_ctx =
    match List.nth_opt parameters index with
    | Some (parameter : Mir.parameter) -> (
        match Locals.find_opt (Locals.Core_local parameter.local) state.State.locals with
        | Some term ->
            let ty = Encoding.substitute_type env state.substitution parameter.type_ in
            State.record_callable state term
              (Callback_parameter
                 {
                   name = Env.read_parameter_name parameter;
                   type_ = ty;
                   contract = callback;
                   inherited = inherited_ctx;
                 })
        | None -> state)
    | None -> state
  in
  let state =
    List.fold_left
      (fun current (index, cb) -> bind_param current index cb None)
      entry_state own.callbacks
  in
  match inherited with
  | Some ((trait_clauses : Contracts.clauses), trait_sub) when env.inherits_precondition ->
      let trait_state =
        make_entry_clause_state trait_clauses ~substitution:trait_sub ~parameters ~entry_state ()
      in
      let inherited_ctx : State.callback_context =
        {
          cb_source = trait_clauses.callee;
          cb_substitution = trait_sub;
          cb_locals = trait_state.locals;
          cb_types = trait_state.types;
        }
      in
      List.iter
        (fun (position, own_cb) ->
          match List.nth_opt parameters position with
          | Some (parameter : Mir.parameter) -> (
              match Encoding.substitute_type env entry_state.substitution parameter.type_ with
              | Types.Function function_type ->
                  let trait =
                    Option.map
                      (fun cb -> (inherited_ctx, cb))
                      (List.assoc_opt position trait_clauses.callbacks)
                  in
                  Callbacks.check_impl_contract entry_state
                    ~parameter:(Env.read_parameter_name parameter)
                    ~function_type ~own:own_cb ~trait
              | _ -> ())
          | None -> ())
        own.callbacks;
      List.fold_left
        (fun current (index, trait_cb) ->
          if Option.is_some (List.assoc_opt index own.callbacks) then current
          else bind_param current index trait_cb (Some inherited_ctx))
        state trait_clauses.callbacks
  | _ -> state

let check_mut_parameters ~parameters ~location (state : State.t) =
  List.iter
    (fun (parameter : Mir.parameter) ->
      if parameter.mode = Language.Mode.Mut then
        Option.iter
          (fun term ->
            let ty = Encoding.substitute_type state.env state.substitution parameter.type_ in
            let moment : Catalog.Prover.invariant_moment =
              match parameter.local with
              | Self -> Self_at_return
              | _ -> Mut_parameter_at_return (Env.read_parameter_name parameter)
            in
            ignore (Calls.assert_type_invariant ~deep:true state ~location ~moment ty term))
          (Locals.find_opt (Locals.Core_local parameter.local) state.locals))
    parameters

let check_ensures ~parameters ~entry_state ~all_cases ~location ~moment ~result ?final_result
    ?(predicate = fun _ -> true) (exit_state : State.t) =
  List.iter
    (fun ((clauses : Contracts.clauses), clause_sub) ->
      let clause_state =
        make_clause_state clauses ~substitution:clause_sub ~entry_parameters:parameters ~entry_state
          ~exit_state ~result ?final_result ()
      in
      let clause_state = { clause_state with termination = exit_state.termination } in
      List.iter
        (fun (ensured : Mir.formula) ->
          if predicate ensured then
            let eval_state = State.in_spec ~holds_when:ensured.holds_when clause_state in
            let term = State.eval_formula eval_state ~emit_checks:true ensured in
            State.assert_ exit_state
              (Check.make ~holds_when:ensured.holds_when
                 ~cited:(clauses.callee.key, ensured.origin)
                 location
                 (Postcondition
                    {
                      clause = Env.quote clauses.callee ensured.origin;
                      promiser =
                        (if clauses.inherited then Some (Contracts.find_promiser clauses.callee)
                         else None);
                      moment;
                    })
                 term))
        clauses.ensures)
    all_cases

let lower_checked_value (state : State.t) ~moment expected_type (code : Mir.t) =
  let out = Lower.lower_body { state with is_ghost = false; lambdas = code.lambdas } code.body in
  List.iter
    (fun ({ state = ret_state; value; origin } : State.return_exit) ->
      match (value, expected_type) with
      | Some term, Some ty ->
          ignore
            (Calls.assert_type_invariant ~deep:true ret_state
               ~location:(Env.locate state.env state.source origin)
               ~moment ty term)
      | _ -> ())
    out.exits.returns

let verify_defaults (root_state : State.t) ~path ~find_type =
  let env = root_state.env in
  Option.iter
    (fun { Mir.form = defaults; _ } ->
      List.iter
        (fun ({ variant; name; value = { tree; _ } } : Mir.code Mir.default) ->
          let default_path = Path.Default { owner = path; variant; name } in
          let cycle_checks = Cycles.check_constant env root_state.source default_path tree in
          if cycle_checks <> [] then State.asserts root_state cycle_checks
          else
            State.scoped root_state (fun def_state ->
                lower_checked_value def_state ~moment:Built_here (find_type ~variant ~name) tree))
        defaults)
    (Mir.read_defaults env.lookups.mir path)

let make_function_env (lookups : Lookups.t) ~(source : Env.source) ~path ~condition ~ruled_out
    ~substitution (contract : Mir.contract) (signature : Types.signature option) =
  let is_specification_only =
    match signature with Some sig_ -> sig_.specification_only | None -> false
  in
  let uses =
    match signature with
    | Some sig_ -> sig_.uses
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
              (fun (req : Mir.requirement) -> Env.quote source req.clause.origin)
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
  (env, is_specification_only)

let make_promise_cases env ~(parameters : Mir.parameter list) ~(entry_state : State.t)
    ~counts_provider_potential all_cases =
  List.map
    (fun ((clauses : Contracts.clauses), clause_sub) ->
      let locals =
        List.fold_left
          (fun map (index, (param : Mir.parameter)) ->
            match
              Option.bind (List.nth_opt parameters index) (fun entry_param ->
                  Locals.find_opt (Locals.Core_local entry_param.local) entry_state.locals)
            with
            | Some term -> Locals.add (Locals.Core_local param.local) term map
            | None -> map)
          entry_state.locals
          (List.mapi (fun index param -> (index, param)) clauses.parameters)
      in
      ( clause_sub,
        locals,
        Charges.list_promises env clauses.callee locals clauses.costs ~inherited:clauses.inherited
          ~counts_provider_potential ))
    all_cases

let verify_function_under ~condition ~only_conditional ?ruled_out ~substitution
    (lookups : Lookups.t) (source : Env.source) ~path (contract : Mir.contract) (mir : Mir.t)
    (signature : Types.signature option) : Obligation.outcome * Types.condition list =
  let env, is_specification_only =
    make_function_env lookups ~source ~path ~condition ~ruled_out ~substitution contract signature
  in
  let symbols, lambda_costs, axioms, sink, make_callbacks =
    create_session ~substitution ~only_conditional env
  in
  let cycle_checks =
    if condition <> [] || Option.is_some ruled_out then []
    else Cycles.check_function env source path
  in
  if cycle_checks <> [] then (
    Obligations.asserts sink ~under:(Logic.Boolean true) cycle_checks;
    (fst (Obligations.finish sink), []))
  else
    let output =
      match signature with
      | Some { output = Returns ty; _ } -> Some (Encoding.substitute_type env substitution ty)
      | _ -> None
    and lend_output =
      match signature with
      | Some { output = Lends (mode, ty); _ } ->
          Some (mode, Encoding.substitute_type env substitution ty)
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
      else
        match inherited with Some (clauses, _) -> clauses.decreases | None -> contract.decreases
    in
    let root_state = State.create ~sink ~hooks:Lower.hooks ~lambda_costs ~source ~substitution () in
    if (not only_conditional) && Option.is_none ruled_out then
      verify_defaults root_state ~path ~find_type:(fun ~variant:_ ~name ->
          List.find_map
            (fun (param : Mir.parameter) ->
              if Env.read_parameter_name param = name then
                Some (Encoding.substitute_type env substitution param.type_)
              else None)
            contract.parameters);
    let entry_state = bind_parameters root_state contract.parameters in
    let termination, termination_hooks, find_induction_premise, emit_decreases_checks =
      Termination.create entry_state ~parameters:contract.parameters ~decreases:active_decreases
    in
    Axioms.set_callbacks axioms (make_callbacks ~find_induction_premise ());
    let raw_promise_cases =
      make_promise_cases env ~parameters:contract.parameters ~entry_state
        ~counts_provider_potential:(is_capability_impl_method lookups path)
        all_cases
    in
    let promises = List.concat_map (fun (_, _, ps) -> ps) raw_promise_cases in
    let cost_tracker =
      Charges.create_tracker env symbols ~substitution ~promises ~body:(Some mir.body)
    in
    let entry_state =
      {
        entry_state with
        termination = Some termination_hooks;
        charges = Some cost_tracker;
        lambdas = mir.lambdas;
        is_ghost = is_specification_only;
      }
    in
    let entry_state =
      if is_specification_only then entry_state
      else
        State.init_costs entry_state
          (List.map
             (fun (promise : Charges.promise) -> (promise.counter, promise.clause.holds_when))
             promises
          @ Charges.list_loop_counters env entry_state.locals mir.body)
    in
    let promise_cases =
      List.map (fun (sub, locals, ps) -> (sub, { entry_state with locals }, ps)) raw_promise_cases
    in
    check_preconditions entry_state ~path ~parameters:contract.parameters ~own ~inherited ~ruled_out;
    check_trait_no_allocation_abort entry_state ~condition ~path;
    if not is_specification_only then Charges.check_promise_amounts entry_state promises ~output;
    emit_decreases_checks entry_state;
    let check_costs ~location ~result ?final_result state =
      if not is_specification_only then
        List.iter
          (fun (clause_sub, clause_entry_state, case_promises) ->
            List.iter
              (fun promise ->
                Charges.check_promise ~substitution:clause_sub clause_entry_state promise ~at:state
                  ~result ~final_result ~location)
              case_promises)
          promise_cases
    in
    let check_return ({ state = ret_state; value; origin } : State.return_exit) =
      let location = Env.locate env source origin in
      State.scoped ret_state (fun post_state ->
          (match (value, output) with
          | Some term, Some out_ty ->
              ignore
                (Calls.assert_type_invariant ~deep:true post_state ~location ~moment:Returned_value
                   out_ty term)
          | _ -> ());
          check_mut_parameters ~parameters:contract.parameters ~location post_state;
          check_ensures ~parameters:contract.parameters ~entry_state ~all_cases ~location
            ~moment:At_return ~result:value post_state);
      State.scoped ret_state (fun cost_state -> check_costs ~location ~result:value cost_state)
    in
    let check_yield ({ state = yld_state; mode; value; yielded; origin } : State.yield_exit) =
      let location = Env.locate env source origin in
      let lend_ty = match lend_output with Some (_, ty) -> Some ty | None -> output in
      State.scoped yld_state (fun yield_state ->
          Option.iter
            (fun ty ->
              ignore
                (Calls.assert_type_invariant ~deep:true yield_state ~location ~moment:Part_lent ty
                   value))
            lend_ty;
          check_ensures ~parameters:contract.parameters ~entry_state ~all_cases ~location
            ~moment:Where_lent ~result:(Some value)
            ~predicate:(fun ensured ->
              mode <> Language.Mode.Mut || not (State.holds_at_lend_end ensured))
            yield_state;
          if mode = Language.Mode.Mut then (
            let final_ty = Option.value lend_ty ~default:Types.unit in
            let final_term = Symbols.fresh symbols "final_result" (Encoding.sort_of final_ty) in
            State.assume yield_state (Validity_theory.make_valid_term env final_ty final_term);
            let final_state =
              Calls.write_yielded { yield_state with infos = mir.body.locals } yielded final_term
            in
            let _, final_state = State.pop_all_lends final_state in
            check_mut_parameters ~parameters:contract.parameters ~location final_state;
            check_ensures ~parameters:contract.parameters ~entry_state ~all_cases ~location
              ~moment:At_lend_end ~result:(Some value) ~final_result:final_term
              ~predicate:State.holds_at_lend_end final_state));
      State.scoped yld_state (fun cost_state ->
          check_costs ~location ~result:(Some value) cost_state)
    in
    let entry_state =
      bind_callback_parameters entry_state ~parameters:contract.parameters ~own ~inherited
    in
    State.scoped entry_state (fun body_state ->
        let out = Lower.lower_body body_state mir.body in
        List.iter check_return out.exits.returns;
        List.iter check_yield out.exits.yields);
    Termination.check_body termination entry_state mir;
    Obligations.finish sink

let collect_conditional_runs (lookups : Lookups.t) ~(source : Env.source) ~path ~substitution
    (contract : Mir.contract) (mir : Mir.t) (signature : Types.signature option) =
  let base_env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let clauses_conditions sub ~requires ~ensures ~decreases ~costs ~callbacks =
    List.map (fun (req : Mir.requirement) -> (sub, req.clause.holds_when)) requires
    @ List.map (fun (formula : Mir.formula) -> (sub, formula.holds_when)) (ensures @ decreases)
    @ List.map (fun (cost : Mir.cost) -> (sub, cost.holds_when)) costs
    @ List.concat_map
        (fun (_, (cb : Mir.callback)) ->
          List.map
            (fun (formula : Mir.formula) -> (sub, formula.holds_when))
            (cb.requires @ cb.ensures))
        callbacks
  in
  let body_conditions = ref [] in
  Mir.iter_code
    (fun (stmt : Mir.statement) ->
      match stmt.kind with
      | Basic (Ghost_assert { condition; _ }) ->
          body_conditions := (substitution, condition.holds_when) :: !body_conditions
      | While { loop; _ } | For { loop; _ } ->
          List.iter
            (function
              | Mir.Cost cost ->
                  body_conditions := (substitution, cost.holds_when) :: !body_conditions
              | Mir.Invariant formula ->
                  body_conditions := (substitution, formula.holds_when) :: !body_conditions
              | Mir.Decreases formulas ->
                  List.iter
                    (fun (formula : Mir.formula) ->
                      body_conditions := (substitution, formula.holds_when) :: !body_conditions)
                    formulas)
            loop.clauses
      | _ -> ())
    mir;
  let uses_conditions sub = function
    | None -> []
    | Some (sig_ : Types.signature) ->
        List.filter_map
          (function Types.Capability_unless { unless; _ } -> Some (sub, unless) | _ -> None)
          (Types.list_capabilities sig_.uses)
  in
  let inherited_cap_conditions =
    match Interface.Impls.find_implemented_method lookups.interface path with
    | Some implemented ->
        uses_conditions
          (Types.substitute_substitution substitution implemented.implementation.substitution)
          (Interface.Impls.read_signature lookups.interface implemented.declaration)
    | None -> []
  in
  let extra_clause_sets =
    Option.to_list (Contracts.find_inherited_clauses base_env path)
    @ Contracts.list_added_clauses base_env path
  in
  let raw_conditions =
    uses_conditions substitution signature
    @ inherited_cap_conditions
    @ clauses_conditions substitution ~requires:contract.requires ~ensures:contract.ensures
        ~decreases:contract.decreases ~costs:contract.costs ~callbacks:contract.callbacks
    @ List.rev !body_conditions
    @ List.concat_map
        (fun ((clauses : Contracts.clauses), sub) ->
          let composed = Types.substitute_substitution substitution sub in
          clauses_conditions composed ~requires:clauses.requires ~ensures:clauses.ensures
            ~decreases:clauses.decreases ~costs:clauses.costs ~callbacks:clauses.callbacks)
        extra_clause_sets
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
  and mir =
    match Mir.read_code lookups.mir path with
    | Some { form; _ } -> form
    | None -> Env.raise_bug "`%s` has a body and no MIR" (Resolve.Names.show_key source.key)
  and signature =
    Option.map
      (Types.map_signature (Types.substitute_erased substitution))
      (Interface.Impls.read_signature lookups.interface path)
  in
  let run ~condition ~only_conditional ?ruled_out () =
    verify_function_under ~condition ~only_conditional ?ruled_out ~substitution lookups source ~path
      contract mir signature
  in
  let base, dynamic_conditions = run ~condition:[] ~only_conditional:false () in
  let ruled_out_runs =
    Option.fold ~none:[]
      ~some:(fun (sig_ : Types.signature) ->
        List.filter_map
          (function
            | Types.Capability_unless_values cap ->
                Some (fst (run ~condition:[] ~only_conditional:false ~ruled_out:cap ()))
            | _ -> None)
          (Types.list_capabilities sig_.uses))
      signature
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
    List.map (fun condition -> fst (run ~condition ~only_conditional:true ())) extra_conditions
  in
  match ruled_out_runs @ extras with [] -> base | more -> merge_outcomes (base :: more)

let make_item_env lookups ?proven_laws (source : Env.source) ~path =
  Env.make lookups ~home:source.key ~current:path ?proven_laws ~terminates:false ~measures:[]
    ~inherits_precondition:false

let run_item_check env ~source ~cycle_checks run_body =
  let _, lambda_costs, _, sink, _ = create_session env in
  (if cycle_checks <> [] then Obligations.asserts sink ~under:(Logic.Boolean true) cycle_checks
   else
     let root_state =
       State.create ~sink ~hooks:Lower.hooks ~lambda_costs ~source
         ~substitution:Types.no_substitution ()
     in
     run_body root_state);
  fst (Obligations.finish sink)

let verify_constant (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let env = make_item_env lookups source ~path in
  match Mir.read_initializer lookups.mir path with
  | None -> Env.raise_bug "the constant `%s` has no MIR" (Path.show path)
  | Some { form = code; _ } ->
      let expected_type =
        Encoding.substitute_type env Types.no_substitution
          (Interface.Definition.read_constant_type lookups.interface path)
      in
      run_item_check env ~source ~cycle_checks:(Cycles.check_constant env source path code)
        (fun root_state ->
          lower_checked_value root_state ~moment:Returned_value (Some expected_type) code)

let verify_type_clauses (root_state : State.t) ty ({ invariants; potential } : Mir.type_clauses) =
  let env = root_state.env and symbols = State.symbols root_state in
  let value = Symbols.fresh symbols "value" (Encoding.sort_of ty) in
  State.scoped root_state (fun base_state ->
      let state = State.snapshot_old (State.bind base_state (Locals.Core_local Self) ty value) in
      let valid_fields, valid_assumptions =
        Validity_theory.expand_validity env ~eval_formula:(State.eval_theory_formula state)
          ~validating:[] ~includes_invariants:false ~includes_ranges:true ~deep:false ~binders:[] ty
          value
      in
      State.assumes state valid_assumptions;
      State.assume state valid_fields;
      let spec_state = State.in_spec state in
      List.iter
        (fun (invariant : Mir.requirement) ->
          let term = State.eval_formula spec_state ~emit_checks:true invariant.clause in
          State.assume state term)
        invariants;
      Option.iter
        (fun (written : Mir.formula) ->
          let term = State.eval_formula spec_state ~emit_checks:true written in
          State.assert_ state
            (Check.make
               (Env.locate env root_state.source written.origin)
               (Negative_potential { type_ = ty })
               (Logic.less_equal (Logic.int 0) term)))
        potential)

let verify_type (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let env = make_item_env lookups source ~path in
  let ty =
    match Interface.Definition.find_interface lookups.interface path with
    | Some (Interface.Environment.Type_interface iface) ->
        Types.Named { path; arguments = Types.list_generic_arguments iface.type_generics }
    | _ -> Env.raise_bug "%s is not a type" (Path.show path)
  in
  run_item_check env ~source ~cycle_checks:(Cycles.check_type env source path ty) (fun root_state ->
      Option.iter
        (fun { Mir.form = clauses; _ } -> verify_type_clauses root_state ty clauses)
        (Mir.read_type_clauses lookups.mir path);
      verify_defaults root_state ~path ~find_type:(fun ~variant ~name ->
          Encoding.find_field_type env ty variant name))

let run_explicit_law_proofs (root_state : State.t) ~bound_values ~check_law proofs =
  let env = root_state.env in
  let rec bind_params state params values =
    match (params, values) with
    | (local, ty) :: param_rest, (_, term) :: value_rest ->
        let state = State.note_valid (State.bind state (Locals.Core_local local) ty term) ty term in
        bind_params state param_rest value_rest
    | _ -> state
  in
  let ran_any = ref false in
  List.iter
    (fun ((proof_source : Env.source), renaming) ->
      Option.iter
        (fun (mir : Mir.t) ->
          ran_any := true;
          let body_parameters =
            List.map
              (fun param_local ->
                match mir.body.locals.(param_local) with
                | { kind = Source { local; _ }; type_; _ } ->
                    (local, Encoding.substitute_type env renaming type_)
                | { kind = Temporary | Lent _; _ } ->
                    Env.raise_bug "a parameter of the proof `%s` is a temporary"
                      (Resolve.Names.show_key proof_source.key))
              mir.body.parameters
          in
          Obligations.with_cited_key root_state.sink proof_source.key (fun () ->
              State.scoped root_state (fun proof_base ->
                  let proof_state =
                    {
                      (State.enter_ghost_block
                         (bind_params proof_base body_parameters bound_values)
                         ~infos:mir.body.locals ~lambdas:mir.lambdas)
                      with
                      source = proof_source;
                      substitution = renaming;
                    }
                  in
                  let out = Lower.lower_body (State.snapshot_old proof_state) mir.body in
                  List.iter
                    (fun ({ state = ret_state; _ } : State.return_exit) -> check_law ret_state)
                    out.exits.returns)))
        (Mir.find_code (env.lookups.mir.read_body_part proof_source.key)))
    proofs;
  !ran_any

let prove_trait_law env ~source ~trait_source ~implements ~for_type ~substitution ~explicit_proofs
    ~cycle_checks (law : Mir.law) is_first =
  let symbols = Symbols.create () in
  let param_terms =
    List.map
      (fun (local, param_ty) ->
        let ty = Encoding.substitute_type env substitution param_ty in
        let label = Option.value (Mir.find_local_name local) ~default:"law" in
        (local, ty, Symbols.fresh symbols label (Encoding.sort_of ty)))
      law.parameters
  in
  let bound_values = List.map (fun (_, ty, term) -> (ty, term)) param_terms in
  let induction_bound = Termination.find_induction_bound env bound_values in
  let _, lambda_costs, _, sink, _ = create_session ~symbols ?induction_bound env in
  let root_state = State.create ~sink ~hooks:Lower.hooks ~lambda_costs ~source ~substitution () in
  if is_first then State.asserts root_state cycle_checks;
  let state =
    List.fold_left
      (fun current (local, ty, term) ->
        State.assume_raw current (Validity_theory.make_valid_term env ty term);
        State.note_valid (State.bind current (Locals.Core_local local) ty term) ty term)
      root_state param_terms
  in
  let law_state = State.snapshot_old state in
  let law_spec_state = State.in_spec ~source:trait_source ~substitution law_state in
  List.iter
    (fun req ->
      let term = State.eval_formula law_spec_state ~emit_checks:false req in
      State.assume law_state term)
    law.requires;
  let check_law (target_state : State.t) =
    let eval_state =
      { law_spec_state with sink = target_state.sink; condition = target_state.condition }
    in
    let term = State.eval_formula eval_state ~emit_checks:true law.states in
    State.assert_ target_state
      (Check.make
         ~cited:(trait_source.key, law.states.origin)
         Whole_definition
         (Law_may_fail { trait = implements; law = law.name; for_type })
         term)
  in
  let matching_proofs =
    List.filter_map
      (fun (name, proof) -> if name = law.name then Some proof else None)
      explicit_proofs
  in
  let ran_proof =
    matching_proofs <> []
    && run_explicit_law_proofs root_state ~bound_values ~check_law matching_proofs
  in
  if not ran_proof then check_law root_state;
  fst (Obligations.finish sink)

let verify_impl ?(substitution = Types.no_substitution) (lookups : Lookups.t) (source : Env.source)
    ~path : Obligation.outcome option =
  Option.bind (Interface.Definition.find_impl_interface lookups.interface path) (fun interface ->
      let for_type = Types.substitute_erased substitution interface.for_type
      and implements = Types.substitute_trait_erased substitution interface.implements in
      Option.bind (Env.find_source lookups implements.trait) (fun (trait_source, _, _) ->
          match (lookups.mir.read_contract_part trait_source.key).laws with
          | [] -> None
          | laws -> (
              match Contracts.list_impl_holes lookups source.key with
              | _ :: _ as holes ->
                  Some { Obligation.obligations = []; holes; evaluated_constants = [] }
              | [] ->
                  let explicit_proofs =
                    Contracts.list_law_proofs lookups (Path.locate_package path) implements for_type
                  in
                  let env =
                    make_item_env lookups ~proven_laws:(implements, for_type) source ~path
                  in
                  let cycle_checks = Cycles.check_impl env source path in
                  let law_substitution =
                    Types.substitute_substitution substitution
                      (Contracts.make_trait_substitution lookups implements for_type)
                  in
                  Some
                    (merge_outcomes
                       (List.mapi
                          (fun index law ->
                            prove_trait_law env ~source ~trait_source ~implements ~for_type
                              ~substitution:law_substitution ~explicit_proofs ~cycle_checks law
                              (index = 0))
                          laws)))))

let verify_law_proof (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome option =
  let env = make_item_env lookups source ~path in
  match Cycles.check_impl env source path with
  | [] -> None
  | cycle_checks -> Some (run_item_check env ~source ~cycle_checks (fun _ -> ()))
