let zero = Logic.Integer Z.zero

type target = Through of Logic.term | Capability of Path.t | Capability_method of Path.t * string
type resource = Metric of Language.Metric.t | Calls of target
type counting = Units | At_most | Exactly
type counter = { resource : resource; counting : counting; amortized : bool }

type charge = {
  amount : Cost_bounds.Cost_expression.t;
  spendable_parameters : Cost_bounds.parameter list;
}

let make_exact_charge amount =
  { amount = Cost_bounds.Cost_expression.of_exact amount; spendable_parameters = [] }

let list_cost_terms (path_cost : Cost_bounds.Path_cost.t) =
  Cost_bounds.Cost_expression.coefficients path_cost.charged
  @ Cost_bounds.Cost_expression.coefficients path_cost.step_potential_change

let is_cost_zero (path_cost : Cost_bounds.Path_cost.t) =
  path_cost.spendable_parameters = []
  && List.for_all (fun term -> term = zero) (list_cost_terms path_cost)

let with_charged_exact (path_cost : Cost_bounds.Path_cost.t) exact =
  match Cost_bounds.Cost_expression.coefficients path_cost.charged with
  | _ :: monomial_coefficients ->
      {
        path_cost with
        charged =
          Cost_bounds.Cost_expression.with_coefficients path_cost.charged
            (exact :: monomial_coefficients);
      }
  | [] -> path_cost

let without_exact_part expression =
  match Cost_bounds.Cost_expression.coefficients expression with
  | _ :: monomial_coefficients ->
      Cost_bounds.Cost_expression.with_coefficients expression (zero :: monomial_coefficients)
  | [] -> expression

let rec simplify_difference = function
  | Logic.Operation (Subtract, [ Logic.Operation (Ite, [ condition; left; right ]); start ]) ->
      Logic.ite condition
        (simplify_difference (Logic.subtract left start))
        (simplify_difference (Logic.subtract right start))
  | term -> Logic.normalize_linear term

let simplify_coefficients expression =
  Cost_bounds.Cost_expression.with_coefficients expression
    (List.map simplify_difference (Cost_bounds.Cost_expression.coefficients expression))

let find_cost_since path_cost ~entry =
  let since = Cost_bounds.Path_cost.since path_cost ~entry in
  {
    since with
    charged = simplify_coefficients since.charged;
    step_potential_change = simplify_coefficients since.step_potential_change;
  }

let convert_metric : Language.Metric.t -> Cost_bounds.resource = function
  | Time -> Time
  | Allocations -> Allocations
  | Allocated_bytes -> Allocated_bytes

let convert_kind ~amortized : Cost_bounds.kind = if amortized then Amortized else Plain

let make_shape counting amount : Cost_bounds.shape =
  match counting with
  | Units -> Asymptotic amount
  | At_most -> At_most amount
  | Exactly -> Exactly amount

let make_bound ~resource (counter : counter) amount ~condition =
  {
    Cost_bounds.resource;
    kind = convert_kind ~amortized:counter.amortized;
    shape = make_shape counter.counting (Cost_bounds.Cost_expression.of_exact amount);
    condition;
  }

type goal_formula = { goal : Catalog.Prover.cost_goal; formula : Logic.term }

let decide_ground_comparison : Logic.term -> Logic.term = function
  | Operation (Less_equal, [ Integer left; Integer right ]) -> Boolean (Z.leq left right)
  | formula -> formula

let find_goal_formula (goal : Cost_bounds.domination_goal) =
  let goal, formula =
    match goal with
    | Constant_charges_fit formula -> (Catalog.Prover.Constant_charges_fit, formula)
    | All_charges_fit formula -> (All_charges_fit, formula)
    | No_constant_charges formula -> (No_constant_charges, formula)
    | Exact_charges_fit formula -> (Exact_charges_fit, formula)
    | Exact_charges_equal formula -> (Exact_charges_equal, formula)
  in
  { goal; formula = decide_ground_comparison formula }

let read_potential_goal_formula : Cost_bounds.potential_goal -> Logic.term = function
  | Coefficient_is_nonnegative formula | Published_bound_covers formula ->
      decide_ground_comparison formula

let list_domination_formulas plan path parameters =
  match plan with
  | None -> [ { goal = All_charges_fit; formula = Logic.Boolean false } ]
  | Some plan -> (
      match Cost_bounds.domination_for plan path parameters with
      | Ok goals -> List.map find_goal_formula goals
      | Error (Unreadable_potential _) ->
          [ { goal = Readable_potential; formula = Logic.Boolean false } ])

let least_amount = function
  | Metric Time -> Logic.Integer Z.one
  | Metric (Allocations | Allocated_bytes) | Calls _ -> zero

let make_operand_counter (metric : Language.Metric.t) =
  {
    resource = Metric metric;
    counting = (match metric with Time -> Units | Allocations | Allocated_bytes -> At_most);
    amortized = false;
  }

let classify_counting (cost : Mir.cost) : counting =
  match cost.bound with Order_of _ -> Units | At_most _ -> At_most | Exactly _ -> Exactly

let find_resource (cost : Mir.cost) ~locals : resource option =
  match cost.resource with
  | Metric metric -> Some (Metric metric)
  | Calls (Function_parameter local) ->
      Option.map (fun term -> Calls (Through term)) (Locals.find_opt (Core_local local) locals)
  | Calls (Capability path) -> Some (Calls (Capability path))
  | Calls (Capability_method (path, name)) -> Some (Calls (Capability_method (path, name)))

let covers ~(clause : target) ~(counter : target) =
  match (clause, counter) with
  | Capability path, Capability_method (owner, _) -> Path.equal path owner
  | Through left, Through right -> left = right
  | Capability left, Capability right -> Path.equal left right
  | Capability_method (left, left_method), Capability_method (right, right_method) ->
      Path.equal left right && left_method = right_method
  | _ -> false

let is_same_resource (cost : Mir.cost) ~locals (counter : counter) =
  match (cost.resource, counter.resource) with
  | Metric bounded, Metric counted -> bounded = counted
  | Calls _, Calls counted -> (
      match find_resource cost ~locals with
      | Some (Calls target) -> covers ~clause:target ~counter:counted
      | _ -> false)
  | _ -> false

let make_conditional_amount condition amount =
  match condition with
  | Logic.Boolean true -> amount
  | Logic.Boolean false -> zero
  | condition -> Logic.ite condition amount zero

let list_stated_bounds (costs : Types.cost list) (metric : Language.Metric.t) ~amortized =
  List.filter_map
    (fun (cost : Types.cost) ->
      if cost.resource = Types.Metric metric && cost.amortized = amortized && not cost.expected then
        Some cost.bound
      else None)
    costs

let find_stated_operand costs metric =
  let counting = (make_operand_counter metric).counting in
  List.find_map
    (fun (bound : Types.cost_bound) ->
      match (counting, bound) with
      | Units, Order_of -> Some (Logic.Integer Z.one)
      | At_most, (No_more_than limit | Exactly_cost limit) -> Some (Logic.Integer limit)
      | (Units | At_most | Exactly), (Order_of | No_more_than _ | Exactly_cost _) -> None)
    (list_stated_bounds costs metric ~amortized:false)

let reduce_constants amount =
  let sums, constant = Logic.linearize amount in
  let factor =
    List.fold_left (fun factor (_, coefficient) -> Z.gcd factor coefficient) Z.zero sums
  in
  if Z.leq factor Z.one && Z.leq (Z.abs constant) Z.one then amount
  else
    Logic.combine_linear
      ( List.map (fun (atom, coefficient) -> (atom, Z.divexact coefficient factor)) sums,
        Z.of_int (Z.sign constant) )

type polarity = Grows | Shrinks | Both

let flip = function Grows -> Shrinks | Shrinks -> Grows | Both -> Both

let rewrite_choices_as_most =
  Logic.map_bottom_up (function
    | Logic.Operation (Ite, [ _; left; right ]) ->
        Logic.Apply (Logic.Symbol.Cost_most, [ left; right ])
    | other -> other)

let rewrite_most_as_choices =
  Logic.map_bottom_up (function
    | Logic.Apply (Logic.Symbol.Cost_most, [ left; right ]) -> Logic.larger left right
    | other -> other)

let list_varying_parts varies term =
  let parts = ref [] in
  let add part polarity =
    match List.assoc_opt part !parts with
    | None -> parts := !parts @ [ (part, polarity) ]
    | Some existing when existing = polarity -> ()
    | Some _ ->
        parts :=
          List.map
            (fun (existing_part, existing_polarity) ->
              if existing_part = part then (existing_part, Both)
              else (existing_part, existing_polarity))
            !parts
  in
  let rec walk polarity term =
    if varies term then
      match term with
      | Logic.Operation (Add, arguments) -> List.iter (walk polarity) arguments
      | Logic.Operation (Negate, [ inner ]) -> walk (flip polarity) inner
      | Logic.Operation (Subtract, first :: rest) ->
          walk polarity first;
          List.iter (walk (flip polarity)) rest
      | Logic.Operation (Multiply, [ Logic.Integer factor; inner ])
      | Logic.Operation (Multiply, [ inner; Logic.Integer factor ]) ->
          walk (if Z.sign factor >= 0 then polarity else flip polarity) inner
      | Logic.Operation (Multiply, arguments)
      | Logic.Apply
          ( (Logic.Symbol.Cost_most | Logic.Symbol.Integer_log | Logic.Symbol.Integer_power),
            arguments ) ->
          List.iter (walk polarity) arguments
      | _ -> add term polarity
  in
  walk Grows term;
  !parts

let rec list_comparisons fact =
  match fact with
  | Logic.Operation (And, parts) -> List.concat_map list_comparisons parts
  | Logic.Operation (Implies, [ _; conclusion ]) -> list_comparisons conclusion
  | Logic.Operation ((Less_equal | Less), [ left; right ]) -> [ (left, right) ]
  | Logic.Operation ((Greater_equal | Greater), [ left; right ]) -> [ (right, left) ]
  | Logic.Operation (Equal, [ left; right ]) -> [ (left, right); (right, left) ]
  | _ -> []

let is_type_end = function
  | Logic.Integer value ->
      List.exists
        (fun bits ->
          let power = Z.shift_left Z.one bits in
          Z.equal value (Z.pred power)
          || Z.equal value (Z.pred (Z.shift_right power 1))
          || Z.equal value (Z.neg (Z.shift_right power 1)))
        [ 8; 16; 32; 64 ]
      || List.exists
           (fun (_, high) -> Z.equal value high)
           (Types.list_value_ranges (Types.make_builtin Character))
  | _ -> false

let find_part_bound ~varies ~facts part polarity =
  let candidates =
    List.filter_map
      (fun (smaller, larger) ->
        match polarity with
        | Grows when smaller = part && larger <> part -> Some larger
        | Shrinks when larger = part && smaller <> part -> Some smaller
        | _ -> None)
      (List.concat_map list_comparisons facts)
  in
  let rank candidate = if varies candidate then 2 else if is_type_end candidate then 1 else 0 in
  match List.stable_sort (fun left right -> compare (rank left) (rank right)) candidates with
  | best :: _ -> Some best
  | [] -> None

let find_cost_bound ~varies ~facts cost =
  let rec find_bound_within_depth depth cost =
    if not (varies cost) then Some cost
    else if depth = 0 then None
    else
      let parts = list_varying_parts varies cost in
      let replaced =
        List.find_map
          (fun (part, polarity) ->
            if polarity = Both then None
            else
              match find_part_bound ~varies ~facts part polarity with
              | Some bound ->
                  Some
                    (Logic.normalize_linear
                       (Logic.replace ~from:part ~into:(rewrite_choices_as_most bound) cost))
              | None -> None)
          parts
      in
      match replaced with
      | Some next when next <> cost -> find_bound_within_depth (depth - 1) next
      | _ -> None
  in
  Option.map rewrite_most_as_choices
    (find_bound_within_depth 12 (Logic.normalize_linear (rewrite_choices_as_most cost)))

let list_unbounded_parts ~varies ~facts cost =
  let rec list_within_depth depth cost =
    List.concat_map
      (fun (part, polarity) ->
        let bound =
          if depth = 0 || polarity = Both then None
          else
            Option.map
              (fun bound -> if polarity = Shrinks then Logic.negate bound else bound)
              (find_part_bound ~varies ~facts part polarity)
        in
        match bound with
        | None -> [ part ]
        | Some bound -> (
            match
              list_within_depth (depth - 1) (Logic.normalize_linear (rewrite_choices_as_most bound))
            with
            | [] -> []
            | parts -> part :: parts))
      (list_varying_parts varies cost)
  in
  List.fold_left
    (fun parts part -> if List.mem part parts then parts else parts @ [ part ])
    []
    (list_within_depth 12 (Logic.normalize_linear (rewrite_choices_as_most cost)))

let mentions_part ~part amount =
  Logic.exists_subterm
    (fun term -> term = part)
    (Logic.normalize_linear (rewrite_choices_as_most amount))

let list_upper_bounds ~varies ~facts term =
  List.filter_map
    (fun (smaller, larger) -> if smaller = term && not (varies larger) then Some larger else None)
    (List.concat_map list_comparisons facts)

let is_potential = function
  | Logic.Apply ((Logic.Symbol.Potential _ | Logic.Symbol.Slack _), _) -> true
  | Logic.Apply (_, arguments) ->
      List.exists
        (function Logic.Symbol (Logic.Symbol.Potential_measure _) -> true | _ -> false)
        arguments
  | _ -> false

let mentions_potential = Logic.exists_subterm is_potential
