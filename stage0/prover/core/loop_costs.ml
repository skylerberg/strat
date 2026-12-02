type rule =
  | Clause_bound of Mir.cost
  | Per_iteration of { per : Logic.term; mutable one_iteration_bound : Logic.term option }

type loop_cost = {
  counter : Costs.counter;
  entry : Cost_bounds.Path_cost.t;
  rule : rule;
  holds_when : Types.condition;
  mutable per_iteration : Cost_bounds.Cost_expression.t option;
  mutable iteration_parameters : Cost_bounds.parameter list;
}

type t = {
  costs : loop_cost list;
  mark : Query.mark;
  recursive_costs_mark : int;
  changed : State.changed_part list;
}

let fold_potential (counter : Costs.counter) (path_cost : Cost_bounds.Path_cost.t) =
  Cost_bounds.Cost_expression.plus path_cost.charged
    (if counter.amortized then path_cost.step_potential_change
     else Cost_bounds.Cost_expression.positive_part path_cost.step_potential_change)

let find_exact_since counter ~start at =
  Cost_bounds.Cost_expression.exact (fold_potential counter (Costs.find_cost_since at ~entry:start))

let find_clause_node : Source.origin -> int = function
  | Written node | Desugared { construct = node; _ } -> node

let charge_loop_clause (symbolic_state : State.symbolic_state) (counter : Costs.counter)
    (written : Mir.cost) amount =
  let resource = Cost_promises.convert_resource symbolic_state.query counter.resource in
  let kind = Costs.convert_kind ~amortized:counter.amortized in
  (Cost_bounds.charge_call kind resource
     {
       bounds =
         [
           {
             reference =
               {
                 owner = Loop_clause symbolic_state.environment.current;
                 clause = find_clause_node written.origin;
               };
             bound =
               {
                 resource;
                 kind;
                 shape =
                   Asymptotic (Cost_bounds.Cost_expression.of_exact (Costs.reduce_constants amount));
                 condition = [];
               };
           };
         ];
       is_in_cycle = false;
       lent_or_transferred_parameters = [];
       reaches =
         (match resource with
         | Calls target ->
             [
               {
                 counted = target;
                 reach = Tracked { is_call_of_target = false; receiving_targets = [ target ] };
               };
             ]
         | Time | Allocations | Allocated_bytes -> []);
     })
    .charge

let list_loop_costs (symbolic_state : State.symbolic_state) (clauses : Mir.loop_clause list) =
  List.map
    (fun ((counter : Costs.counter), entry) ->
      let written =
        List.find_map
          (fun (clause : Mir.loop_clause) ->
            match clause with
            | Cost cost
              when Costs.is_same_resource cost ~locals:symbolic_state.locals counter
                   && Costs.classify_counting cost = counter.counting ->
                Some cost
            | _ -> None)
          clauses
      in
      let rule =
        match written with
        | Some written -> Clause_bound written
        | None ->
            Per_iteration
              {
                per = Facts.declare_fresh symbolic_state "per" Logic.Int;
                one_iteration_bound = None;
              }
      in
      let is_conditional_clause =
        match written with
        | Some written ->
            Conditions.find_obligation_condition
              (Conditions.decide symbolic_state.environment symbolic_state.query
                 ~substitution:Types.no_substitution written.holds_when)
            <> Some []
        | None -> false
      in
      let holds_when =
        if is_conditional_clause then symbolic_state.environment.condition
        else Counters.read_condition symbolic_state counter
      in
      { counter; entry; rule; holds_when; per_iteration = None; iteration_parameters = [] })
    symbolic_state.spent

let read_amount ?holds_when (at : State.symbolic_state) (cost : Mir.cost) =
  match cost.bound with
  | Order_of amount | At_most amount | Exactly amount ->
      snd (Validity.read_specification ?holds_when at amount)

let make_clause_bound (symbolic_state : State.symbolic_state) (counter : Costs.counter) ~since
    ~amount =
  match counter.counting with
  | Units -> (
      match
        Cost_bounds.plan_bound
          (Cost_promises.make_counter_bound symbolic_state.query counter amount ~condition:[])
      with
      | Some plan -> Logic.less_equal since plan.budget
      | None -> Logic.Boolean false)
  | Exactly -> Logic.equal since amount
  | At_most -> Logic.less_equal since amount

let oblige_clause (symbolic_state : State.symbolic_state) cost (written : Mir.cost) ~moment ~since =
  let amount = read_amount ~holds_when:cost.holds_when symbolic_state written in
  Obligations.oblige ~holds_when:cost.holds_when symbolic_state
    (Facts.locate symbolic_state written.origin)
    (Loop_cost_clause { clause = Facts.quote symbolic_state.source written.origin; moment })
    (make_clause_bound symbolic_state cost.counter ~since ~amount)

let make_count_bound ~(counter : Costs.counter) ~at ~bound =
  if counter.counting = Exactly then Logic.equal at bound else Logic.less_equal at bound

let check_entry (symbolic_state : State.symbolic_state) costs =
  List.iter
    (fun cost ->
      match cost.rule with
      | Clause_bound written ->
          oblige_clause symbolic_state cost written ~moment:On_entry ~since:Costs.zero
      | Per_iteration _ -> ())
    costs

let enter (symbolic_state : State.symbolic_state) ~entry clauses ~changed =
  let costs = list_loop_costs symbolic_state clauses in
  check_entry entry costs;
  {
    costs;
    mark = Query.mark symbolic_state.query;
    recursive_costs_mark = Counters.count_recursive_costs_assumed symbolic_state.query;
    changed;
  }

let declare_iterations (head : State.symbolic_state) loop =
  if loop.costs <> [] then begin
    let iterations = Facts.declare_fresh head "iterations" Logic.Int in
    Facts.assume head (Logic.less_equal (Logic.int 0) iterations);
    Some iterations
  end
  else None

let enter_head (head : State.symbolic_state) loop ~iterations =
  let iterations = Option.value iterations ~default:Costs.zero in
  let head =
    State.set_costs head
      (List.map
         (fun cost ->
           ( cost.counter,
             Costs.with_charged_exact cost.entry (Facts.declare_fresh head "spent" Logic.Int) ))
         loop.costs)
  in
  List.iter
    (fun cost ->
      let entry_exact = Cost_bounds.Cost_expression.exact cost.entry.charged in
      let at_head =
        Cost_bounds.Cost_expression.exact (Counters.lookup_spent head cost.counter).charged
      in
      match cost.rule with
      | Clause_bound written ->
          let amount = read_amount (State.without_obligations head) written in
          Facts.assume head
            (make_clause_bound head cost.counter
               ~since:(Logic.subtract at_head entry_exact)
               ~amount)
      | Per_iteration { per; _ } ->
          Facts.assume head
            (make_count_bound ~counter:cost.counter ~at:at_head
               ~bound:(Logic.add entry_exact (Logic.multiply iterations per))))
    loop.costs;
  head

let make_step_cost (counter : Costs.counter) =
  match counter.resource with
  | Metric Time -> Logic.int 1
  | Metric (Allocations | Allocated_bytes) | Calls _ -> Costs.zero

let spend_step (symbolic_state : State.symbolic_state) =
  Counters.spend symbolic_state make_step_cost

let find_constant_count bounds =
  List.find_map
    (fun bound ->
      match Logic.normalize_linear bound with
      | Logic.Integer count when Z.gt count Z.one -> Some count
      | _ -> None)
    bounds

let is_written_in_home_package (environment : State.environment) callee =
  match Interface.find_form_origin environment.lookups.interface callee with
  | Some (Written key, _) ->
      Path.compare_package (Path.locate_package key.path)
        (Path.locate_package environment.home.path)
      = 0
  | Some (Inherited _, _) | None -> false

let describe_part (part : State.changed_part) : Catalog.Prover.changed_part =
  { root = part.root_description; fields = part.fields }

let explain_changing_cost (head : State.symbolic_state) (call : Amounts.call_amount)
    ~(changed : State.changed_part list) ~parts : Catalog.Prover.unbounded =
  let is_mentioned = function
    | Some (_, term) -> List.exists (fun part -> Costs.mentions_part ~part:term part) parts
    | None -> false
  in
  Changing_cost
    {
      is_amortized = List.exists Costs.mentions_potential parts;
      call = call.call;
      values =
        List.filter_map
          (fun part ->
            if is_mentioned (Encoding.find_changed_part head part) then Some (describe_part part)
            else None)
          changed;
    }

let explain_unbounded_iteration (head : State.symbolic_state) (counter : Costs.counter) ~changed
    ~parts : Catalog.Prover.unbounded =
  let list_call_parts (call : Amounts.call_amount) =
    if call.counter = counter then
      List.filter
        (fun part ->
          List.exists (Costs.mentions_part ~part)
            (Cost_bounds.Cost_expression.coefficients call.charge))
        parts
    else []
  in
  let calls =
    List.filter (fun call -> list_call_parts call <> []) (Amounts.list_call_amounts head.query)
  in
  let unstated =
    List.fold_left
      (fun callees (call : Amounts.call_amount) ->
        if call.states_cost || List.exists (Path.equal call.callee) callees then callees
        else callees @ [ call.callee ])
      [] calls
  in
  match (counter.resource, unstated, calls) with
  | Metric metric, _ :: _, _ ->
      Unstated_costs
        {
          metric;
          callees = unstated;
          editable = List.filter (is_written_in_home_package head.environment) unstated;
          counts_units = counter.counting = Units;
        }
  | Metric _, [], call :: _ ->
      explain_changing_cost head call ~changed ~parts:(list_call_parts call)
  | (Metric _ | Calls _), _, _ -> Unbounded_iteration

let assumes_recursive_costs (query : Query.t) loop =
  Counters.count_recursive_costs_assumed query > loop.recursive_costs_mark

let oblige_unbounded_iteration (head : State.symbolic_state) location loop cost ~varies ~facts
    unbounded =
  Obligations.oblige ~holds_when:cost.holds_when head location
    (Unbounded_iteration_cost
       (explain_unbounded_iteration head cost.counter ~changed:loop.changed
          ~parts:(Costs.list_unbounded_parts ~varies ~facts unbounded)))
    (Logic.Boolean false)

let bound_exact_iterations (head : State.symbolic_state) location loop cost ~per ~constant_count
    ~varies ~facts symbolic_states =
  let head_cost = Counters.lookup_spent head cost.counter in
  let iteration_costs =
    List.map
      (fun symbolic_state ->
        find_exact_since cost.counter ~start:head_cost
          (Counters.lookup_spent symbolic_state cost.counter))
      symbolic_states
  in
  let spends_potential = List.exists Costs.mentions_potential iteration_costs in
  let most =
    match iteration_costs with
    | [] -> Costs.zero
    | first :: rest -> List.fold_left Logic.larger first rest
  in
  match Costs.find_cost_bound ~varies ~facts most with
  | Some bound ->
      Facts.define head per bound;
      List.iter2
        (fun (symbolic_state : State.symbolic_state) iteration_cost ->
          Obligations.oblige ~holds_when:cost.holds_when symbolic_state location
            Iteration_above_inferred_bound
            (make_count_bound ~counter:cost.counter ~at:iteration_cost ~bound:per))
        symbolic_states iteration_costs;
      begin match constant_count with
      | Some (iterations, count) when cost.counter.counting = Units && not spends_potential ->
          let spent_at_head = Cost_bounds.Cost_expression.exact head_cost.charged in
          let bound =
            Logic.add
              (Cost_bounds.Cost_expression.exact cost.entry.charged)
              (Logic.at_least_zero per)
          in
          Facts.assume head
            Logic.(less_equal iterations (Integer count) ==> less_equal spent_at_head bound);
          Some bound
      | _ -> None
      end
  | None ->
      oblige_unbounded_iteration head location loop cost ~varies ~facts most;
      None

let bound_iteration_monomials (head : State.symbolic_state) location loop cost ~varies ~facts
    symbolic_states =
  let head_cost = Counters.lookup_spent head cost.counter in
  let iterations =
    List.map
      (fun symbolic_state ->
        fold_potential cost.counter
          (Costs.find_cost_since
             (Counters.lookup_spent symbolic_state cost.counter)
             ~entry:head_cost))
      symbolic_states
  in
  let most =
    List.fold_left Cost_bounds.Cost_expression.most Cost_bounds.Cost_expression.zero iterations
  in
  match Cost_bounds.Cost_expression.coefficients most with
  | [] | [ _ ] -> ()
  | _ :: monomial_coefficients -> (
      let bounds =
        List.map
          (fun coefficient -> (coefficient, Costs.find_cost_bound ~varies ~facts coefficient))
          monomial_coefficients
      in
      match List.find_opt (fun (_, bound) -> Option.is_none bound) bounds with
      | Some (unbounded, _) ->
          oblige_unbounded_iteration head location loop cost ~varies ~facts unbounded
      | None ->
          let bounds = List.filter_map snd bounds in
          List.iter2
            (fun (symbolic_state : State.symbolic_state) iteration ->
              match Cost_bounds.Cost_expression.aligned_coefficients iteration ~template:most with
              | _ :: monomial_coefficients ->
                  List.iter2
                    (fun coefficient bound ->
                      Obligations.oblige ~holds_when:cost.holds_when symbolic_state location
                        Iteration_above_inferred_bound
                        (Logic.less_equal coefficient bound))
                    monomial_coefficients bounds
              | [] -> ())
            symbolic_states iterations;
          cost.per_iteration <-
            Some (Cost_bounds.Cost_expression.with_coefficients most (Costs.zero :: bounds)))

let check_iterations loop_at (head : State.symbolic_state) loop ~iterations ~iteration_bounds
    ~(inside : State.symbolic_state) ~ends ~breaks =
  let location = Facts.locate head loop_at in
  let facts = Query.list_facts_since head.query loop.mark @ [ inside.condition ] in
  let symbolic_states = ends @ breaks
  and varies = Query.mentions_fresh_since head.query loop.mark in
  let constant_count =
    if assumes_recursive_costs head.query loop then None
    else
      Option.bind iterations (fun iterations ->
          Option.map (fun count -> (iterations, count)) (find_constant_count iteration_bounds))
  in
  let state_facts =
    facts
    @ List.map
        (fun (symbolic_state : State.symbolic_state) -> symbolic_state.condition)
        symbolic_states
  in
  List.iter
    (fun cost ->
      (match cost.rule with
      | Clause_bound written ->
          List.iter
            (fun (symbolic_state, moment) ->
              oblige_clause symbolic_state cost written ~moment
                ~since:
                  (find_exact_since cost.counter ~start:cost.entry
                     (Counters.lookup_spent symbolic_state cost.counter)))
            (List.map (fun exit_state -> (exit_state, Catalog.Prover.After_iteration)) ends
            @ List.map (fun exit_state -> (exit_state, Catalog.Prover.Where_left)) breaks)
      | Per_iteration per_iteration ->
          per_iteration.one_iteration_bound <-
            bound_exact_iterations head location loop cost ~per:per_iteration.per ~constant_count
              ~varies ~facts:state_facts symbolic_states);
      bound_iteration_monomials head location loop cost ~varies ~facts:state_facts symbolic_states;
      cost.iteration_parameters <-
        List.concat_map
          (fun symbolic_state ->
            (Counters.lookup_spent symbolic_state cost.counter).spendable_parameters)
          symbolic_states)
    loop.costs

let repeat_iteration_monomials monomials ~iterations ~most =
  match (iterations, most) with
  | Some count, _ -> Some (Cost_bounds.Cost_expression.times monomials (Logic.at_least_zero count))
  | None, upper_bound :: _ ->
      Some
        (Cost_bounds.Cost_expression.times
           (Cost_bounds.Cost_expression.positive_part monomials)
           (Logic.at_least_zero upper_bound))
  | None, [] -> None

let leave ~(clause_at : State.symbolic_state) (exit_ : State.symbolic_state) loop ~iterations ~most
    =
  let iterations_term = Option.value iterations ~default:Costs.zero in
  let spent =
    List.map
      (fun cost ->
        let exit_cost = Counters.lookup_spent exit_ cost.counter in
        let entry_exact = Cost_bounds.Cost_expression.exact cost.entry.charged in
        let spent_at_exit =
          Logic.add entry_exact (find_exact_since cost.counter ~start:cost.entry exit_cost)
        in
        let partial_cost =
          fold_potential cost.counter
            (Costs.find_cost_since exit_cost ~entry:(Counters.lookup_spent clause_at cost.counter))
        in
        let partial = Cost_bounds.Cost_expression.exact partial_cost in
        let loop_charge =
          match cost.rule with
          | Clause_bound written -> (
              let amount = read_amount (State.without_obligations clause_at) written in
              match cost.counter.counting with
              | Units -> (
                  match charge_loop_clause clause_at cost.counter written amount with
                  | Some charge ->
                      Cost_bounds.Cost_expression.plus charge
                        (Cost_bounds.Cost_expression.of_exact partial)
                  | None ->
                      Cost_bounds.Cost_expression.of_exact
                        (Counters.declare_unknown_amount exit_ cost.counter))
              | At_most ->
                  Cost_bounds.Cost_expression.of_exact
                    (Logic.add (Amounts.declare_bounded_amount exit_ amount) partial)
              | Exactly -> Cost_bounds.Cost_expression.of_exact (Logic.add amount partial))
          | Per_iteration { per; one_iteration_bound } ->
              if cost.counter.counting <> Exactly then
                List.iter
                  (fun most ->
                    Facts.add_theorem exit_ ~because:Lemma
                      Logic.(
                        conjunction
                          [
                            less_equal spent_at_exit
                              (add entry_exact (multiply iterations_term per));
                            less_equal (int 0) iterations_term;
                            less_equal iterations_term most;
                            less_equal (int 0) per;
                          ]
                        ==> less_equal spent_at_exit (add entry_exact (multiply most per))))
                  most;
              Cost_bounds.Cost_expression.of_exact
                (Logic.subtract
                   (match one_iteration_bound with
                   | Some bound -> Logic.add bound partial
                   | None -> spent_at_exit)
                   entry_exact)
        in
        let loop_charge =
          Cost_bounds.Cost_expression.plus loop_charge (Costs.without_exact_part partial_cost)
        in
        let loop_charge =
          match cost.per_iteration with
          | None -> loop_charge
          | Some per_iteration -> (
              let monomials = Costs.without_exact_part per_iteration in
              match repeat_iteration_monomials monomials ~iterations ~most with
              | Some repeated -> Cost_bounds.Cost_expression.plus loop_charge repeated
              | None ->
                  Cost_bounds.Cost_expression.plus loop_charge
                    (Cost_bounds.Cost_expression.of_exact
                       (Counters.declare_unknown_amount exit_ cost.counter)))
        in
        ( cost.counter,
          Cost_bounds.Path_cost.charge_call cost.entry loop_charge
            (exit_cost.spendable_parameters @ cost.iteration_parameters) ))
      loop.costs
  in
  State.set_costs exit_ spent

let leave_counted (query : Query.t) ~clause_at exit_ loop ~iterations ~most ~count ~since =
  let facts = Query.list_facts_since query since @ Query.list_facts_since query loop.mark in
  leave ~clause_at exit_ loop ~iterations
    ~most:
      (most
      @ Costs.list_upper_bounds ~varies:(Query.mentions_fresh_since query loop.mark) ~facts count)
