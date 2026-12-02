type lambda_bound = {
  bound : Cost_bounds.Cost_expression.t;
  mutable obligations : Obligations.deferred list;
  mutable emitted : bool;
}

type lambda_record = {
  captures : Mir.source_local list;
  mutable assumes_recursive_costs : bool;
  mutable checked_bounds :
    ((Language.Metric.t * Cost_bounds.Cost_expression.t) list * Mir.source_local list) option;
  mutable costs : (Language.Metric.t * lambda_bound) list;
}

type private_state = {
  mutable recursive_costs_assumed : int;
  mutable unbounded_method_costs : (Logic.symbol * (Path.t * Types.ty)) list;
  lambdas : lambda_record Tables.Term_table.t;
}

let private_state =
  Private_state.make_key (fun () ->
      {
        recursive_costs_assumed = 0;
        unbounded_method_costs = [];
        lambdas = Tables.Term_table.create 8;
      })

let read_private_state query = Query.read_private_state query private_state
let count_recursive_costs_assumed query = (read_private_state query).recursive_costs_assumed

let note_recursive_cost_assumed query =
  let private_state = read_private_state query in
  private_state.recursive_costs_assumed <- private_state.recursive_costs_assumed + 1

let note_unbounded_method_cost query symbol method_ ~self_type =
  let private_state = read_private_state query in
  private_state.unbounded_method_costs <-
    (symbol, (method_, self_type)) :: private_state.unbounded_method_costs

let list_unbounded_method_costs query terms =
  let symbols = List.concat_map Logic.list_free_constants terms in
  List.sort_uniq compare
    (List.filter_map
       (fun (symbol, method_) -> if List.mem symbol symbols then Some method_ else None)
       (read_private_state query).unbounded_method_costs)

let find_lambda query lambda = Tables.Term_table.find_opt (read_private_state query).lambdas lambda

let find_lambda_captures query lambda =
  Option.map (fun record -> record.captures) (find_lambda query lambda)

let assumes_recursive_costs query lambda =
  Option.fold ~none:false
    ~some:(fun record -> record.assumes_recursive_costs)
    (find_lambda query lambda)

let read_lambda_cost query lambda metric =
  Option.bind (find_lambda query lambda) (fun record ->
      Option.map
        (fun cost ->
          if not cost.emitted then begin
            cost.emitted <- true;
            List.iter (Obligations.emit_deferred query) cost.obligations
          end;
          cost.bound)
        (List.assoc_opt metric record.costs))

let lookup_spent (symbolic_state : State.symbolic_state) counter =
  match List.assoc_opt counter symbolic_state.spent with
  | Some spent -> spent
  | None ->
      Facts.raise_bug "a symbolic state is asked for the amount of a counter that it does not count"

let read_condition (symbolic_state : State.symbolic_state) counter =
  if List.mem counter symbolic_state.conditional_counters then symbolic_state.environment.condition
  else []

let list_loop_counters (environment : State.environment) (query : Query.t) locals (body : Mir.body)
    =
  let counters = ref [] in
  let note (loop : Mir.loop) =
    List.iter
      (function
        | Mir.Cost cost -> (
            match
              Conditions.find_obligation_condition
                (Conditions.decide environment query ~substitution:Types.no_substitution
                   cost.holds_when)
            with
            | None -> ()
            | Some condition -> (
                match Costs.find_resource cost ~locals with
                | Some resource ->
                    counters :=
                      ( {
                          Costs.resource;
                          counting = Costs.classify_counting cost;
                          amortized = false;
                        },
                        condition )
                      :: !counters
                | None -> Facts.raise_unsupported Whole_definition Calls_target))
        | Invariant _ | Decreases _ -> ())
      loop.clauses
  in
  let rec visit (block : Mir.block) =
    List.iter
      (fun (statement : Mir.statement) ->
        (match statement.kind with
        | While { loop; _ } | For { loop; _ } -> note loop
        | Basic _ | Choose _ | Assert_by_bit_vector _ | Fork _ | Provide _ | Resume _ | Yield _
        | Jump _ ->
            ());
        List.iter visit (Mir.list_nested_blocks statement))
      block.statements
  in
  visit body.code;
  List.rev !counters

let deduplicate counters =
  List.fold_left
    (fun distinct counter -> if List.mem counter distinct then distinct else distinct @ [ counter ])
    [] counters

let count (symbolic_state : State.symbolic_state) (sources : (Costs.counter * Types.condition) list)
    =
  let counters = deduplicate (List.map fst sources) in
  State.set_costs
    ~conditional_counters:
      (List.filter (fun counter -> not (List.mem (counter, []) sources)) counters)
    symbolic_state
    (List.map (fun counter -> (counter, Cost_bounds.Path_cost.zero)) counters)

let spend (symbolic_state : State.symbolic_state) (amount_of : Costs.counter -> Logic.term) =
  State.set_costs symbolic_state
    (List.map
       (fun (counter, path_cost) ->
         (counter, Cost_bounds.Path_cost.charge_steps path_cost (amount_of counter)))
       symbolic_state.spent)

let spend_charges (symbolic_state : State.symbolic_state) ?(note = fun _ _ -> ())
    (charge_of : Costs.counter -> Costs.charge) =
  State.set_costs symbolic_state
    (List.map
       (fun (counter, path_cost) ->
         let charge = charge_of counter in
         note counter charge;
         ( counter,
           Cost_bounds.Path_cost.charge_call path_cost charge.amount charge.spendable_parameters ))
       symbolic_state.spent)

let counts_metric (symbolic_state : State.symbolic_state) =
  List.exists
    (fun ((counter : Costs.counter), _) ->
      match counter.resource with Metric _ -> true | Calls _ -> false)
    symbolic_state.spent

let record_potential_change (symbolic_state : State.symbolic_state) ~before ~after =
  if Cost_bounds.Cost_expression.equal before after then symbolic_state
  else
    State.set_costs symbolic_state
      (List.map
         (fun ((counter : Costs.counter), path_cost) ->
           match counter.resource with
           | Metric _ ->
               (counter, Cost_bounds.Path_cost.record_step_potential_change path_cost ~before ~after)
           | Calls _ -> (counter, path_cost))
         symbolic_state.spent)

let declare_unknown_amount (symbolic_state : State.symbolic_state) (counter : Costs.counter) =
  let amount = Facts.declare_fresh symbolic_state "spent" Logic.Int in
  Facts.assume symbolic_state (Logic.less_equal (Costs.least_amount counter.resource) amount);
  amount

let find_cost_since (symbolic_state : State.symbolic_state) ~(entry : State.symbolic_state) counter
    =
  match (List.assoc_opt counter entry.spent, List.assoc_opt counter symbolic_state.spent) with
  | Some at_entry, Some at_end -> Costs.find_cost_since at_end ~entry:at_entry
  | _ -> Cost_bounds.Path_cost.zero

let spend_quantifier (symbolic_state : State.symbolic_state) ~count ~mark ~bound
    ~(before : State.symbolic_state) ~(after : State.symbolic_state) =
  State.set_costs symbolic_state
    (List.map
       (fun ((counter : Costs.counter), path_cost) ->
         let iteration = find_cost_since after ~entry:before counter in
         let varies =
           List.exists
             (fun term ->
               Query.mentions_fresh_since symbolic_state.query mark term
               || Logic.mentions [ bound ] term)
             (Costs.list_cost_terms iteration)
         in
         let spend_unknown () =
           Cost_bounds.Path_cost.charge_steps path_cost
             (declare_unknown_amount symbolic_state counter)
         in
         ( counter,
           if varies then spend_unknown ()
           else
             match counter.counting with
             | Units ->
                 let repetitions = Logic.at_least_zero count in
                 Cost_bounds.Path_cost.charge_steps
                   (Cost_bounds.Path_cost.append path_cost
                      (Cost_bounds.Path_cost.repeated iteration repetitions))
                   (Logic.add repetitions (Logic.int 1))
             | At_most | Exactly ->
                 if Costs.is_cost_zero iteration then path_cost else spend_unknown () ))
       symbolic_state.spent)

let enter_body (symbolic_state : State.symbolic_state) sources ~body =
  count symbolic_state
    (sources
    @
    match body with
    | Some body ->
        list_loop_counters symbolic_state.environment symbolic_state.query symbolic_state.locals
          body
    | None -> [])

type lambda_counters = {
  promised : (Costs.counter * Types.cost_bound) list;
  operand_counters : (Language.Metric.t * Costs.counter) list;
  recursive_costs_mark : int;
}

let enter_lambda (inside : State.symbolic_state) (function_type : Types.function_type)
    (body : Mir.body) =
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
            let counter =
              { Costs.resource = Metric metric; counting; amortized = cost.amortized }
            in
            Some (counter, cost.bound)
        | Calls _ -> None)
      function_type.costs
  in
  let operand_counters =
    List.filter_map
      (fun metric ->
        let counter = Costs.make_operand_counter metric in
        let is_counted =
          List.exists
            (fun ((enclosing : Costs.counter), _) -> enclosing.resource = counter.resource)
            inside.spent
        in
        if is_counted && Option.is_none (Costs.find_stated_operand function_type.costs metric) then
          Some (metric, counter)
        else None)
      Language.Metric.all
  in
  ( {
      promised;
      operand_counters;
      recursive_costs_mark = (read_private_state inside.query).recursive_costs_assumed;
    },
    count inside
      (List.map
         (fun (_, (counter : Costs.counter)) ->
           let is_conditional =
             List.for_all
               (fun ((enclosing : Costs.counter), _) ->
                 enclosing.resource <> counter.resource
                 || List.mem enclosing inside.conditional_counters)
               inside.spent
           in
           (counter, if is_conditional then inside.environment.condition else []))
         operand_counters
      @ List.map (fun (counter, _) -> (counter, [])) promised
      @ list_loop_counters inside.environment inside.query inside.locals body) )

let make_lambda_bound (counter : Costs.counter) (bound : Types.cost_bound) =
  let amount =
    match bound with
    | Order_of -> Logic.int 1
    | No_more_than limit | Exactly_cost limit -> Logic.Integer limit
  in
  match counter.resource with
  | Metric metric ->
      Some (Costs.make_bound ~resource:(Costs.convert_metric metric) counter amount ~condition:[])
  | Calls _ -> None

let count_with_potential_increase (path_cost : Cost_bounds.Path_cost.t) =
  Cost_bounds.Cost_expression.plus path_cost.charged
    (Cost_bounds.Cost_expression.positive_part path_cost.step_potential_change)

let check_lambda_exits (query : Query.t) counters (exits : State.symbolic_state list) location
    ~type_ ~mark =
  List.iter
    (fun (exit_ : State.symbolic_state) ->
      List.iter
        (fun ((counter : Costs.counter), (bound : Types.cost_bound)) ->
          let plan = Option.bind (make_lambda_bound counter bound) Cost_bounds.plan_bound in
          List.iter
            (fun ({ formula; _ } : Costs.goal_formula) ->
              Obligations.oblige exit_ location
                (Lambda_cost
                   {
                     counting =
                       (match counter.counting with
                       | Units | At_most -> Upper_bound
                       | Exactly -> Exact);
                     type_;
                   })
                formula)
            (Costs.list_domination_formulas plan (lookup_spent exit_ counter) []))
        counters.promised)
    exits;
  let facts =
    Query.list_facts_since query mark
    @ List.map (fun (exit_ : State.symbolic_state) -> exit_.condition) exits
  in
  let varies = Query.mentions_fresh_since query mark in
  List.filter_map
    (fun ((metric : Language.Metric.t), counter) ->
      let totals =
        List.map (fun exit_ -> count_with_potential_increase (lookup_spent exit_ counter)) exits
      in
      let most =
        match totals with
        | [] -> Cost_bounds.Cost_expression.zero
        | first :: rest -> List.fold_left Cost_bounds.Cost_expression.most first rest
      in
      let bounds =
        List.map
          (Costs.find_cost_bound ~varies ~facts)
          (Cost_bounds.Cost_expression.coefficients most)
      in
      if List.exists Option.is_none bounds then None
      else
        let bounds = List.filter_map Fun.id bounds in
        Some
          ( metric,
            {
              bound = Cost_bounds.Cost_expression.with_coefficients most bounds;
              obligations =
                List.concat_map
                  (fun ((exit_ : State.symbolic_state), total) ->
                    List.filter_map
                      (fun (coefficient, bound) ->
                        Obligations.make_deferred ~holds_when:(read_condition exit_ counter) exit_
                          location
                          (Lambda_call_above_bound { metric })
                          (Logic.less_equal coefficient bound))
                      (List.combine
                         (Cost_bounds.Cost_expression.aligned_coefficients total ~template:most)
                         bounds))
                  (List.combine exits totals);
              emitted = false;
            } ))
    counters.operand_counters

let list_bound_terms bounds = List.map (fun (metric, cost) -> (metric, cost.bound)) bounds

let has_another_cost (query : Query.t) term ~captures ~bounds =
  match Option.bind (find_lambda query term) (fun record -> record.checked_bounds) with
  | Some noted -> noted <> (list_bound_terms bounds, captures)
  | None -> false

let note_lambda (symbolic_state : State.symbolic_state) counters term ~captures ~bounds =
  let private_state = read_private_state symbolic_state.query in
  let assumes_recursive_costs =
    private_state.recursive_costs_assumed > counters.recursive_costs_mark
  in
  let checked_bounds =
    if symbolic_state.makes_obligations then Some (list_bound_terms bounds, captures) else None
  in
  match Tables.Term_table.find_opt private_state.lambdas term with
  | None ->
      Tables.Term_table.replace private_state.lambdas term
        { captures; assumes_recursive_costs; checked_bounds; costs = bounds }
  | Some record ->
      if Option.is_none record.checked_bounds then record.checked_bounds <- checked_bounds;
      if assumes_recursive_costs then record.assumes_recursive_costs <- true;
      List.iter
        (fun (metric, incoming) ->
          match List.assoc_opt metric record.costs with
          | Some existing when existing.bound = incoming.bound ->
              if existing.emitted then
                List.iter (Obligations.emit_deferred symbolic_state.query) incoming.obligations
              else existing.obligations <- existing.obligations @ incoming.obligations
          | Some _ | None ->
              record.costs <- (metric, incoming) :: List.remove_assoc metric record.costs)
        bounds
