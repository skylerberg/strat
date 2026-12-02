let run_in_specification state (env : State.env) (value : Syntax.expression) check =
  let env = { env with specification = true } in
  Solver.run_in_statement state env (Written value.id) (fun () -> check env)

let check_condition state env value =
  run_in_specification state env value (fun env -> Hooks.check state env value Types.bool)

let require_integer state env (value : Syntax.expression) ~subject =
  ignore
    (Solver.require_within state (Hooks.check_expression state env value)
       (Types.integer_types @ [ Language.Builtin_type.Integer ]) ~reason:(fun excluded ->
         State.add_diagnostic state
           (Not_an_integer
              { at = Written value.id; subject; excluded = State.make_shown state excluded })))

let check_integer state env (value : Syntax.expression) ~subject =
  run_in_specification state env value (fun env -> require_integer state env value ~subject)

let check_measures state env measures =
  List.iter (check_integer state env ~subject:Decreases_measure) measures

let check_resource state (resource : Syntax.resource) =
  let check_capability (path : Syntax.path_type) (method_ : Syntax.name option) =
    match State.find_target state path.path.last with
    | Some (Definition (Capability, capability)) -> (
        match method_ with
        | Some method_
          when Option.is_none
                 (state.lookups.names.find_key
                    (Path.Method { owner = capability; name = method_.text })) ->
            State.report state
              (No_method
                 { at = Written method_.id; owner = Path_owner capability; name = method_.text })
        | _ -> ())
    | _ ->
        State.report state
          (Counted_not_a_capability { at = Written path.id; written = Names.cover_path path.path })
  in
  match resource with
  | Metric _ -> ()
  | Calls (Call_capability path) -> check_capability path None
  | Calls (Call_method (path, method_)) -> check_capability path (Some method_)
  | Calls (Call_parameter name) -> (
      match (State.find_target state name, State.find_local_type state name) with
      | Some (Local _), (Some (Types.Function _ | Types.Error _ | Types.Hole) | None) -> ()
      | Some (Local _), Some local_type ->
          State.report state
            (Counted_not_a_function { at = Written name.id; name = name.text; type_ = local_type })
      | _ -> State.report state (Counted_neither { at = Written name.id; name = name.text }))

let describe_operand (operand : Interface.Elaborator.cost_operand) : Catalog.Inference.cost_operand
    =
  {
    cost_function = operand.metric;
    callee =
      (match operand.callee with
      | Named name -> Written_callee { covering = [ Written name.id ] }
      | Method { type_; method_ } ->
          Written_callee { covering = [ Written type_.id; Written method_.id ] }
      | Not_a_callee -> Unknown_callee);
  }

let check_cost_operand state (cost : Syntax.cost) (operand : Interface.Elaborator.cost_operand) =
  let at : Core.origin = Written operand.written.id in
  let described = describe_operand operand in
  (match cost.resource with
  | Metric bounded when bounded = operand.metric -> ()
  | Metric bounded -> State.report state (Cost_of_other_metric { at; operand = described; bounded })
  | Calls _ -> State.report state (Cost_of_calls { at; operand = described }));
  match cost.bound with
  | Exactly _ -> State.report state (Upper_bound_in_exact_bound { at; operand = described })
  | Big_o _ | At_most _ -> ()

let read_metric_bounds (state : State.state) path =
  match state.lookups.names.find_key path with
  | Some key -> (state.lookups.read_elaborated_interface key).metric_bounds
  | None -> []

let list_callee_metric_bounds state (callee : Tables.callee) =
  match callee with
  | Function { path; _ } -> read_metric_bounds state path
  | Trait_method { trait; name; self_type; _ } -> (
      read_metric_bounds state (Method { owner = trait.trait; name })
      @
      match State.find_evidence state self_type trait with
      | Some (Evidence (Impl { impl; _ })) ->
          read_metric_bounds state (Method { owner = impl; name })
      | Some (Evidence (Derived_for_view _ | Bound) | Built_in | Accepted _) | None -> [])
  | Capability_method _ | Constructor _ | Indirect | Intrinsic _ -> []

let is_bound_method state (callee : Tables.callee) =
  match callee with
  | Trait_method { self_type; _ } -> (
      match State.zonk state self_type with Parameter _ | Projection _ -> true | _ -> false)
  | Function _ | Capability_method _ | Constructor _ | Indirect | Intrinsic _ -> false

let is_callee_cost_defined state metric callee (clause : Catalog.Inference.callee_cost_clause) =
  let states_bound ~satisfying =
    List.exists
      (fun (bound : Interface.Environment.metric_bound) ->
        bound.metric = metric && satisfying bound)
      (list_callee_metric_bounds state callee)
  in
  match clause with
  | In_cost_bound ->
      is_bound_method state callee
      || states_bound ~satisfying:(fun bound -> not bound.mentions_parameter)
  | In_potential -> states_bound ~satisfying:(fun bound -> bound.is_asymptotic)

let check_callee_costs (state : State.state) operands clause =
  List.iter
    (fun (operand : Interface.Elaborator.cost_operand) ->
      match state.tables.elaborations.(operand.written.id) with
      | Some (Specification_call (Callee_cost { metric; callee }))
        when not (is_callee_cost_defined state metric callee clause) ->
          State.report state
            (Undefined_callee_cost
               { at = Written operand.written.id; operand = describe_operand operand; clause })
      | _ -> ())
    operands

let check_cost state env (cost : Syntax.cost) =
  check_resource state cost.resource;
  match cost.bound with
  | Big_o bound | At_most bound | Exactly bound ->
      let operands = Interface.Elaborator.list_cost_operands (State.read_context state) bound in
      List.iter (check_cost_operand state cost) operands;
      check_integer state env bound ~subject:Cost_bound;
      check_callee_costs state operands In_cost_bound

let check_potential state env value ~subject =
  check_integer state env value ~subject;
  check_callee_costs state
    (Interface.Elaborator.list_cost_operands (State.read_context state) value)
    In_potential

let check_time_terminates state (clause : Syntax.clause) ~uses =
  match Types.find_unless (Built_in Run_forever) uses with
  | Some unless
    when not
           (Types.has_capability (Built_in Run_forever) uses
           || Interface.Impls.decide_condition state.State.lookups.interface
                ~list_bounds:(State.lookup_bounds state) unless
              = Some []) ->
      State.report state (Unbounded_time { clause = Written clause.id; condition = unless })
  | _ -> ()

let check_under_condition state ~id (written : Syntax.condition) check =
  match (written, State.record_condition state id written) with
  | _, Some condition -> State.with_added_condition state condition check
  | _ :: _, None -> State.report state (Clause_never_holds { at = Written id })
  | [], None -> State.raise_bug "a clause without a condition never holds"
