type promise = {
  counter : Costs.counter;
  clause : Mir.cost;
  written_in : State.source;
  inherited : bool;
}

type private_state = {
  mutable call_targets : (Logic.term * Mir.source_local) list;
  mutable bounded_counters : Costs.counter list;
  mutable own_bound_atoms : Logic.symbol list;
}

let private_state =
  Private_state.make_key (fun () ->
      { call_targets = []; bounded_counters = []; own_bound_atoms = [] })

let find_call_target query target =
  List.assoc_opt target (Query.read_private_state query private_state).call_targets

let is_bounded query counter =
  List.mem counter (Query.read_private_state query private_state).bounded_counters

let is_own_bound_atom query atom =
  List.mem atom (Query.read_private_state query private_state).own_bound_atoms

let rec find_index item ~position = function
  | [] -> position
  | (listed, _) :: rest ->
      if listed = item then position else find_index item ~position:(position + 1) rest

let convert_target query : Costs.target -> Cost_bounds.target = function
  | Through term ->
      Function_parameter
        (find_index term ~position:0 (Query.read_private_state query private_state).call_targets)
  | Capability capability -> Capability capability
  | Capability_method (capability, name) -> Capability_method (capability, name)

let convert_resource query : Costs.resource -> Cost_bounds.resource = function
  | Metric metric -> Costs.convert_metric metric
  | Calls target -> Calls (convert_target query target)

let make_counter_bound query (counter : Costs.counter) amount ~condition =
  Costs.make_bound ~resource:(convert_resource query counter.resource) counter amount ~condition

let list_promises (environment : State.environment) (query : Query.t) (source : State.source) locals
    (costs : Mir.cost list) ~inherited =
  List.filter_map
    (fun (cost : Mir.cost) ->
      match Costs.find_resource cost ~locals with
      | None ->
          Facts.raise_unsupported (Facts.locate_source environment source cost.origin) Calls_target
      | Some resource ->
          let counter =
            { Costs.resource; counting = Costs.classify_counting cost; amortized = cost.amortized }
          in
          let private_state = Query.read_private_state query private_state in
          (match (cost.resource, resource) with
          | Calls (Function_parameter local), Calls (Through term) ->
              if not (List.mem_assoc term private_state.call_targets) then
                private_state.call_targets <- private_state.call_targets @ [ (term, local) ]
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
            let _, evaluated =
              Validity.read_specification ~holds_when:promise.clause.holds_when at_return amount
            in
            let private_state = Query.read_private_state start.query private_state in
            List.iter
              (fun (symbol : Logic.symbol) ->
                match symbol with
                | Callee_cost _ when not (List.mem symbol private_state.own_bound_atoms) ->
                    private_state.own_bound_atoms <- symbol :: private_state.own_bound_atoms
                | _ -> ())
              (Logic.list_free_constants evaluated))
    promises

let check_promise ?cited (symbolic_state : State.symbolic_state) promise
    ~(at : State.symbolic_state) ~location =
  let promise_condition = promise.clause.holds_when in
  let spent = Counters.lookup_spent symbolic_state promise.counter in
  let amount =
    match promise.clause.bound with
    | Order_of amount | At_most amount | Exactly amount ->
        snd (Validity.read_specification (State.without_obligations at) amount)
  in
  let query = symbolic_state.query in
  let unstated =
    List.filter
      (fun unbounded ->
        not (List.mem unbounded (Counters.list_unbounded_method_costs query [ amount ])))
      (Counters.list_unbounded_method_costs query (Costs.list_cost_terms spent))
  in
  let goals : Costs.goal_formula list =
    match unstated with
    | [] ->
        Costs.list_domination_formulas
          (Cost_bounds.plan_bound
             (make_counter_bound query promise.counter amount ~condition:promise.clause.holds_when))
          spent
          (Potentials.list_entry_potentials symbolic_state spent)
    | _ :: _ -> [ { goal = All_charges_fit; formula = Logic.Boolean false } ]
  in
  let counting : Catalog.Prover.counting =
    match promise.counter.counting with Units | At_most -> Upper_bound | Exactly -> Exact
  and clause = Facts.quote promise.written_in promise.clause.origin in
  let promise : Catalog.Prover.promise =
    if promise.inherited then
      Inherited_promise { counting; promiser = Contracts.find_promiser promise.written_in; clause }
    else Own_promise { counting; clause }
  in
  List.iter
    (fun ({ goal; formula } : Costs.goal_formula) ->
      Obligations.oblige ?cited symbolic_state location ~holds_when:promise_condition
        (Cost_promise { unstated; promise; goal })
        formula)
    goals

let seed_count =
  let modulus = Z.of_string "2305843009213693951" in
  Logic.Integer (Z.mul modulus (Z.mul modulus modulus))

let is_seed_call = function
  | Logic.Apply ((Logic.Symbol.Function { callee; _ } | Limited { callee; _ }), []) ->
      Well_known.is Run_seed callee
  | _ -> false

let mentions_seed = Logic.exists_subterm is_seed_call

let rec reveal_seed term =
  Logic.map_bottom_up
    (function
      | Logic.Symbol (Logic.Symbol.Named_term named) as symbol ->
          let revealed = reveal_seed named in
          if mentions_seed revealed then revealed else symbol
      | other -> other)
    term

let total_over_seeds (symbolic_state : State.symbolic_state) bound =
  let total_path = Well_known.make_path Seed_total in
  let measure_type =
    match Contracts.read_signature symbolic_state.environment total_path with
    | Some { parameters = [ { type_ = Types.Function measure_type; _ } ]; _ } -> measure_type
    | Some _ | None -> Facts.raise_bug "`core.seed_total` takes no measure of a seed"
  in
  let seed_sort =
    match measure_type.inputs with
    | [ (_, seed_type) ] -> Encoding.sort_of seed_type
    | _ -> Facts.raise_bug "a measure of a seed takes one seed"
  in
  let parameter = Query.make_variable "parameter" ~numbers:[ 0 ] in
  let definition =
    Logic.map_bottom_up
      (fun term -> if is_seed_call term then Logic.Symbol parameter else term)
      bound
  in
  let measure_sort = Encoding.sort_of (Types.Function measure_type) in
  let measure =
    Facts.declare_value_symbol symbolic_state
      (Logic.Symbol.Lambda { sorts = [ seed_sort ]; definition })
      measure_sort
  in
  Facts.add_theorem symbolic_state ~because:(Defines measure)
    (Logic.forall
       ( [ (parameter, seed_sort) ],
         Logic.equal
           (Callbacks.apply_function measure_type measure [ Logic.Symbol parameter ])
           definition ));
  let total =
    Contract_axioms.declare_function symbolic_state.query ~path:total_path ~type_arguments:[]
      ~sorts:[ measure_sort ] ~result_type:Types.Integer
  in
  Logic.Apply (total, [ measure ])

type monomial = { coefficient : Z.t; factors : Logic.term list }

let negate_monomial monomial = { monomial with coefficient = Z.neg monomial.coefficient }

let multiply_monomials left right =
  { coefficient = Z.mul left.coefficient right.coefficient; factors = left.factors @ right.factors }

let rec expand_monomials (term : Logic.term) =
  match term with
  | Logic.Integer value -> [ { coefficient = value; factors = [] } ]
  | Operation (Add, operands) -> List.concat_map expand_monomials operands
  | Operation (Subtract, [ left; right ]) ->
      expand_monomials left @ List.map negate_monomial (expand_monomials right)
  | Operation (Negate, [ operand ]) -> List.map negate_monomial (expand_monomials operand)
  | Operation (Multiply, operands) ->
      List.fold_left
        (fun products operand ->
          List.concat_map
            (fun product -> List.map (multiply_monomials product) (expand_monomials operand))
            products)
        [ { coefficient = Z.one; factors = [] } ]
        operands
  | atom -> [ { coefficient = Z.one; factors = [ atom ] } ]

let total_of_average (symbolic_state : State.symbolic_state) bound =
  List.fold_left
    (fun total { coefficient; factors } ->
      let seeded, constant = List.partition mentions_seed factors in
      let scale = List.fold_left Logic.multiply (Logic.Integer coefficient) constant in
      let averaged =
        match seeded with
        | [] -> seed_count
        | _ ->
            total_over_seeds symbolic_state
              (List.fold_left Logic.multiply (Logic.Integer Z.one) seeded)
      in
      Logic.add total (Logic.multiply scale averaged))
    (Logic.Integer Z.zero) (expand_monomials bound)

let check_expected_promise (symbolic_state : State.symbolic_state) ~(at : State.symbolic_state)
    ~location ~(written_in : State.source) ~(costs : Mir.cost list) (expected : Mir.cost) =
  let clause = Facts.quote written_in expected.origin in
  let reading = State.without_obligations at in
  let plain_bounds =
    List.filter_map
      (fun (cost : Mir.cost) ->
        match cost.bound with
        | Order_of amount
          when cost.resource = expected.resource && cost.amortized = expected.amortized ->
            Some (cost, reveal_seed (snd (Validity.read_specification reading amount)))
        | Order_of _ | At_most _ | Exactly _ -> None)
      costs
  in
  let plain =
    match List.find_opt (fun (_, term) -> mentions_seed term) plain_bounds with
    | None -> List.nth_opt plain_bounds 0
    | seeded -> seeded
  in
  match (plain, expected.bound) with
  | Some (plain_cost, plain_term), Order_of expected_amount ->
      let _, expected_term = Validity.read_specification reading expected_amount in
      Obligations.oblige symbolic_state location ~holds_when:expected.holds_when
        (Expected_cost_promise { clause; plain = Some (Facts.quote written_in plain_cost.origin) })
        (Logic.less_equal
           (total_of_average symbolic_state plain_term)
           (Logic.multiply expected_term seed_count))
  | _ ->
      Obligations.oblige symbolic_state location ~holds_when:expected.holds_when
        (Expected_cost_promise { clause; plain = None })
        (Logic.Boolean false)
