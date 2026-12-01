type promise = {
  counter : Costs.counter;
  clause : Mir.cost;
  written_in : State.source;
  inherited : bool;
}

type private_state = {
  mutable call_targets : (Logic.term * Mir.source_local) list;
  mutable bounded_counters : Costs.counter list;
}

let private_state = Private_state.make_key (fun () -> { call_targets = []; bounded_counters = [] })

let find_call_target query target =
  List.assoc_opt target (Query.read_private_state query private_state).call_targets

let is_bounded query counter =
  List.mem counter (Query.read_private_state query private_state).bounded_counters

let list_promises (environment : State.environment) (query : Query.t) (source : State.source) locals
    (costs : Mir.cost list) ~inherited ~counts_provider_potential =
  List.filter_map
    (fun (cost : Mir.cost) ->
      match Costs.find_resource cost ~locals with
      | None ->
          Facts.raise_unsupported (Facts.locate_source environment source cost.origin) Calls_target
      | Some resource ->
          let counting = Costs.classify_counting cost in
          let counter =
            {
              Costs.resource;
              counting;
              amortized =
                (cost.amortized
                || counts_provider_potential && counting = Units
                   && match resource with Metric _ -> true | Calls _ -> false);
            }
          in
          let private_state = Query.read_private_state query private_state in
          (match (cost.resource, resource) with
          | Calls (Function_parameter local), Calls (Through term) ->
              private_state.call_targets <- (term, local) :: private_state.call_targets
          | _ -> ());
          if counter.counting = Units && not (List.mem counter private_state.bounded_counters) then
            private_state.bounded_counters <- counter :: private_state.bounded_counters;
          Some { counter; clause = cost; written_in = source; inherited })
    costs

let enter_definition (symbolic_state : State.symbolic_state) promises ~body =
  Counters.enter_body symbolic_state
    (List.map (fun promise -> (promise.counter, promise.clause.holds_when)) promises)
    ~body

let check_promise_amounts (start : State.symbolic_state) promises ~output =
  List.iter
    (fun promise ->
      if not promise.inherited then
        match promise.clause.bound with
        | Order_of amount | At_most amount | Exactly amount ->
            let at_return =
              match output with
              | Some output when Contracts.mentions_result amount ->
                  let _, returned = Facts.suppose start "returned" in
                  let result = Encoding.arrive returned "result" output in
                  Validity.assume_valid returned output result;
                  State.with_result returned (Some result)
              | Some _ | None -> start
            in
            Validity.check_defined at_return ~holds_when:promise.clause.holds_when amount)
    promises

let check_promise ?cited (symbolic_state : State.symbolic_state) promise
    ~(at : State.symbolic_state) ~location =
  let spent = Counters.lookup_spent symbolic_state promise.counter in
  let amount =
    match promise.clause.bound with
    | Order_of amount | At_most amount | Exactly amount ->
        snd (Validity.read_specification (State.without_obligations at) amount)
  in
  let goal =
    match promise.counter.counting with
    | Units -> Logic.less_equal spent (Costs.bound amount)
    | Exactly -> Logic.equal spent amount
    | At_most -> Logic.less_equal spent amount
  in
  let unstated =
    List.filter
      (fun unbounded ->
        not (List.mem unbounded (Counters.list_unbounded_method_costs symbolic_state.query amount)))
      (Counters.list_unbounded_method_costs symbolic_state.query spent)
  in
  let goal = if unstated = [] then goal else Logic.Boolean false in
  let counting : Catalog.Prover.counting =
    match promise.counter.counting with Units | At_most -> Upper_bound | Exactly -> Exact
  and clause = Facts.quote promise.written_in promise.clause.origin in
  Obligations.oblige ?cited symbolic_state location ~holds_when:promise.clause.holds_when
    (Cost_promise
       {
         unstated;
         promise =
           (if promise.inherited then
              Inherited_promise
                { counting; promiser = Contracts.find_promiser promise.written_in; clause }
            else Own_promise { counting; clause });
       })
    goal
