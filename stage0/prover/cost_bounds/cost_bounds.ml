type owner = Named_function of Path.t | Function_value of Logic.term | Loop_clause of Path.t
type reference = { owner : owner; clause : int }
type domination_constant = Factor of reference | Offset of reference | Cycle_factor
type monomial = domination_constant list

let compare_constant : domination_constant -> domination_constant -> int = compare
let multiply_monomials left right = List.merge compare_constant left right

let rec append_missing items additions =
  match additions with
  | [] -> items
  | addition :: later ->
      append_missing (if List.mem addition items then items else items @ [ addition ]) later

let zero_coefficient = Logic.int 0

module Cost_expression = struct
  type t = { exact : Logic.term; terms : (monomial * Logic.term) list }
  type cost_term_value = { atom : Logic.symbol; value : t }

  let equal (left : t) right = left = right
  let zero = { exact = zero_coefficient; terms = [] }
  let of_exact exact = { exact; terms = [] }
  let exact expression = expression.exact
  let list_monomials expression = List.map fst expression.terms

  let find_coefficient expression monomial =
    match monomial with
    | [] -> expression.exact
    | _ -> Option.value (List.assoc_opt monomial expression.terms) ~default:zero_coefficient

  let of_monomial monomial coefficient =
    match monomial with
    | [] -> of_exact coefficient
    | _ -> { exact = zero_coefficient; terms = [ (monomial, coefficient) ] }

  let of_constant constant coefficient = of_monomial [ constant ] coefficient

  let combine operation left right =
    let monomials = append_missing (list_monomials left) (list_monomials right) in
    {
      exact = operation left.exact right.exact;
      terms =
        List.map
          (fun monomial ->
            (monomial, operation (find_coefficient left monomial) (find_coefficient right monomial)))
          monomials;
    }

  let plus = combine Logic.add
  let minus = combine Logic.subtract
  let most = combine Logic.larger

  let map_coefficients transform expression =
    {
      exact = transform expression.exact;
      terms =
        List.map (fun (monomial, coefficient) -> (monomial, transform coefficient)) expression.terms;
    }

  let times expression factor =
    map_coefficients (fun coefficient -> Logic.multiply coefficient factor) expression

  let positive_part = map_coefficients Logic.at_least_zero

  let choose condition ~when_true ~when_false =
    let monomials = append_missing (list_monomials when_true) (list_monomials when_false) in
    {
      exact = Logic.ite condition when_true.exact when_false.exact;
      terms =
        List.map
          (fun monomial ->
            ( monomial,
              Logic.ite condition
                (find_coefficient when_true monomial)
                (find_coefficient when_false monomial) ))
          monomials;
    }

  let times_monomial expression factor =
    let multiples =
      (match factor with [] -> [] | _ -> [ (factor, expression.exact) ])
      @ List.map
          (fun (monomial, coefficient) -> (multiply_monomials monomial factor, coefficient))
          expression.terms
    in
    let sum_where_equal monomial =
      List.fold_left
        (fun total (multiple, coefficient) ->
          if multiple = monomial then Logic.add total coefficient else total)
        zero_coefficient multiples
    in
    {
      exact = (match factor with [] -> expression.exact | _ -> zero_coefficient);
      terms =
        List.map
          (fun monomial -> (monomial, sum_where_equal monomial))
          (append_missing [] (List.map fst multiples));
    }

  let times_expression expression other =
    List.fold_left
      (fun product (monomial, coefficient) ->
        plus product (times_monomial (times other coefficient) monomial))
      (times other expression.exact) expression.terms

  let sum expressions = List.fold_left plus zero expressions
  let sum_terms terms = List.fold_left Logic.add zero_coefficient terms

  let constant_units expression =
    sum_terms (List.map (fun (_, coefficient) -> Logic.at_least_zero coefficient) expression.terms)

  let least first second =
    choose
      (Logic.less_equal
         (Logic.add (constant_units first) first.exact)
         (Logic.add (constant_units second) second.exact))
      ~when_true:first ~when_false:second

  let rec is_polynomial_in atoms term =
    if atoms = [] || not (Logic.mentions atoms term) then true
    else
      match term with
      | Logic.Symbol _ -> true
      | Logic.Operation ((Add | Subtract | Negate | Multiply), arguments) ->
          List.for_all (is_polynomial_in atoms) arguments
      | Logic.Operation (Ite, [ condition; when_true; when_false ]) ->
          (not (Logic.mentions atoms condition))
          && is_polynomial_in atoms when_true && is_polynomial_in atoms when_false
      | _ -> false

  let rec polynomial_of cost_terms atoms term =
    let convert = polynomial_of cost_terms atoms in
    match term with
    | Logic.Symbol symbol when List.exists (fun entry -> entry.atom = symbol) cost_terms ->
        (List.find (fun entry -> entry.atom = symbol) cost_terms).value
    | _ when not (Logic.mentions atoms term) -> of_exact term
    | Logic.Operation (Add, arguments) ->
        List.fold_left (fun total argument -> plus total (convert argument)) zero arguments
    | Logic.Operation (Subtract, first :: rest) ->
        List.fold_left
          (fun difference argument -> minus difference (convert argument))
          (convert first) rest
    | Logic.Operation (Negate, [ negated ]) -> times (convert negated) (Logic.int (-1))
    | Logic.Operation (Multiply, arguments) ->
        List.fold_left
          (fun product argument -> times_expression product (convert argument))
          (of_exact (Logic.int 1))
          arguments
    | Logic.Operation (Ite, [ condition; when_true; when_false ]) ->
        choose condition ~when_true:(convert when_true) ~when_false:(convert when_false)
    | _ -> of_exact term

  let from_term term cost_terms =
    let atoms = List.map (fun entry -> entry.atom) cost_terms in
    if not (is_polynomial_in atoms term) then None
    else if cost_terms = [] then Some (of_exact term)
    else Some (polynomial_of cost_terms atoms term)

  let coefficient_count expression = List.length expression.terms + 1
  let coefficients expression = expression.exact :: List.map snd expression.terms

  let aligned_coefficients expression ~template =
    expression.exact :: List.map (find_coefficient expression) (list_monomials template)

  let with_coefficients expression coefficients =
    match coefficients with
    | exact :: listed when List.length listed = List.length expression.terms ->
        {
          exact;
          terms =
            List.map2
              (fun (monomial, _) coefficient -> (monomial, coefficient))
              expression.terms listed;
        }
    | _ ->
        Compiler_bug.raise_bug ~stage:"Prover"
          "a cost expression with %d coefficients is given %d coefficients"
          (coefficient_count expression) (List.length coefficients)
end

type target =
  | Function_parameter of int
  | Capability of Path.t
  | Capability_method of Path.t * string

type resource = Time | Allocations | Allocated_bytes | Calls of target
type kind = Plain | Amortized

type shape =
  | Asymptotic of Cost_expression.t
  | At_most of Cost_expression.t
  | Exactly of Cost_expression.t

type bound = { resource : resource; kind : kind; shape : shape; condition : Types.condition }

let may_hold_potential = function Calls _ -> false | Time | Allocations | Allocated_bytes -> true

let is_exact = function
  | Asymptotic expression | At_most expression | Exactly expression -> expression.terms = []

let factor_witness = Logic.Integer (Z.shift_left Z.one 17)
let offset_witness = Logic.Integer (Z.shift_left Z.one 16)

let budget = function
  | Asymptotic growth ->
      Logic.add (Logic.multiply factor_witness (Logic.at_least_zero growth.exact)) offset_witness
  | At_most limit | Exactly limit -> limit.exact

let charge_for reference shape ~is_in_cycle =
  match shape with
  | Asymptotic _ when is_in_cycle -> Cost_expression.of_constant Cycle_factor (budget shape)
  | Asymptotic growth ->
      Cost_expression.plus
        (Cost_expression.times_monomial (Cost_expression.positive_part growth) [ Factor reference ])
        (Cost_expression.of_constant (Offset reference) (Logic.int 1))
  | At_most limit | Exactly limit -> limit

let domination_constant reference =
  Cost_expression.plus
    (Cost_expression.of_constant (Factor reference) (Logic.int 1))
    (Cost_expression.of_constant (Offset reference) (Logic.int 1))

type callee_bound = { reference : reference; bound : bound }
type parameter = Explicit of int | Provider of Path.t

type call_reach =
  | Tracked of { is_call_of_target : bool; receiving_targets : target list }
  | Untracked

type target_reach = { counted : target; reach : call_reach }

type call_summary = {
  bounds : callee_bound list;
  is_in_cycle : bool;
  lent_or_transferred_parameters : parameter list;
  reaches : target_reach list;
}

type call_charge = { charge : Cost_expression.t option; spendable_parameters : parameter list }

let covers bounded counted =
  match (bounded, counted) with
  | ( Capability definition,
      (Capability counted_definition | Capability_method (counted_definition, _)) ) ->
      Path.equal definition counted_definition
  | Capability _, Function_parameter _ -> false
  | (Function_parameter _ | Capability_method _), _ -> bounded = counted

let counts (bound : bound) resource =
  match (resource, bound.resource) with
  | Calls counted, Calls bounded -> covers bounded counted
  | Calls _, (Time | Allocations | Allocated_bytes) -> false
  | (Time | Allocations | Allocated_bytes), _ -> bound.resource = resource

let has_bound bounds resource kind =
  List.exists (fun callee -> counts callee.bound resource && callee.bound.kind = kind) bounds

let find_charged_kind kind resource bounds =
  let other_kind = match kind with Plain -> Amortized | Amortized -> Plain in
  if has_bound bounds resource kind then Some kind
  else if has_bound bounds resource other_kind then Some other_kind
  else None

let list_candidate_charges kind resource call =
  let charged_kind = find_charged_kind kind resource call.bounds in
  List.filter_map
    (fun callee ->
      if counts callee.bound resource && Some callee.bound.kind = charged_kind then
        Some (charge_for callee.reference callee.bound.shape ~is_in_cycle:call.is_in_cycle)
      else None)
    call.bounds

let find_least_charge = function
  | [] -> None
  | first :: rest -> Some (List.fold_left Cost_expression.least first rest)

let find_reach reaches counted =
  match List.find_opt (fun listed -> listed.counted = counted) reaches with
  | Some listed -> listed.reach
  | None -> Untracked

let charge_receiving_targets kind call = function
  | Untracked -> None
  | Tracked { is_call_of_target; receiving_targets } ->
      List.fold_left
        (fun total target ->
          match (total, find_least_charge (list_candidate_charges kind (Calls target) call)) with
          | Some total, Some charge -> Some (Cost_expression.plus total charge)
          | _ -> None)
        (Some (Cost_expression.of_exact (Logic.int (if is_call_of_target then 1 else 0))))
        receiving_targets

let select_charge kind resource call =
  match resource with
  | Calls counted -> charge_receiving_targets kind call (find_reach call.reaches counted)
  | Time | Allocations | Allocated_bytes ->
      find_least_charge (list_candidate_charges kind resource call)

let charges_parameter_potential kind resource call =
  kind = Plain && may_hold_potential resource
  && find_charged_kind kind resource call.bounds = Some Amortized

let charge_call kind resource call =
  {
    charge = select_charge kind resource call;
    spendable_parameters =
      (if charges_parameter_potential kind resource call then call.lent_or_transferred_parameters
       else []);
  }

type ownership = { package : Path.package; has_public_fields : bool; has_published_bound : bool }
type visibility = Defined | Published | Hidden

let find_visibility ~reader ownership =
  if Path.compare_package ownership.package reader = 0 || ownership.has_public_fields then Defined
  else if ownership.has_published_bound then Published
  else Hidden

type plan = { bound : bound; budget : Logic.term }

let plan_bound (bound : bound) =
  let is_asymptotic =
    match bound.shape with Asymptotic _ -> true | At_most _ | Exactly _ -> false
  in
  if
    (bound.kind = Plain || (is_asymptotic && may_hold_potential bound.resource))
    && is_exact bound.shape
  then Some { bound; budget = budget bound.shape }
  else None

module Path_cost = struct
  type t = {
    charged : Cost_expression.t;
    step_potential_change : Cost_expression.t;
    spendable_parameters : parameter list;
  }

  let zero =
    {
      charged = Cost_expression.zero;
      step_potential_change = Cost_expression.zero;
      spendable_parameters = [];
    }

  let charge_steps path steps =
    { path with charged = Cost_expression.plus path.charged (Cost_expression.of_exact steps) }

  let charge_call path charge spendable_parameters =
    {
      path with
      charged = Cost_expression.plus path.charged charge;
      spendable_parameters = append_missing path.spendable_parameters spendable_parameters;
    }

  let append path later =
    {
      charged = Cost_expression.plus path.charged later.charged;
      step_potential_change =
        Cost_expression.plus path.step_potential_change later.step_potential_change;
      spendable_parameters = append_missing path.spendable_parameters later.spendable_parameters;
    }

  let most first second =
    {
      charged = Cost_expression.most first.charged second.charged;
      step_potential_change =
        Cost_expression.most first.step_potential_change second.step_potential_change;
      spendable_parameters = append_missing first.spendable_parameters second.spendable_parameters;
    }

  let record_step_potential_change path ~before ~after =
    {
      path with
      step_potential_change =
        Cost_expression.plus path.step_potential_change (Cost_expression.minus after before);
    }

  let join ~when_true ~when_false condition =
    {
      charged =
        Cost_expression.choose condition ~when_true:when_true.charged ~when_false:when_false.charged;
      step_potential_change =
        Cost_expression.choose condition ~when_true:when_true.step_potential_change
          ~when_false:when_false.step_potential_change;
      spendable_parameters =
        append_missing when_true.spendable_parameters when_false.spendable_parameters;
    }

  let since path ~entry =
    {
      charged = Cost_expression.minus path.charged entry.charged;
      step_potential_change =
        Cost_expression.minus path.step_potential_change entry.step_potential_change;
      spendable_parameters =
        List.filter
          (fun parameter -> not (List.mem parameter entry.spendable_parameters))
          path.spendable_parameters;
    }

  let repeated path iterations =
    {
      path with
      charged = Cost_expression.times path.charged iterations;
      step_potential_change = Cost_expression.times path.step_potential_change iterations;
    }
end

type parameter_potential = { parameter : parameter; entry_potential : Cost_expression.t }

type domination_goal =
  | Constant_charges_fit of Logic.term
  | All_charges_fit of Logic.term
  | No_constant_charges of Logic.term
  | Exact_charges_fit of Logic.term
  | Exact_charges_equal of Logic.term

type bound_error = Unreadable_potential of parameter list
type comparison = Dominated | At_most_budget | Equal_to_budget

let find_comparison = function
  | Asymptotic _ -> Dominated
  | At_most _ -> At_most_budget
  | Exactly _ -> Equal_to_budget

let list_goals comparison ~constant_units ~exact ~budget =
  match comparison with
  | Dominated ->
      [
        Constant_charges_fit (Logic.less_equal constant_units budget);
        All_charges_fit (Logic.less_equal (Logic.add constant_units exact) budget);
      ]
  | At_most_budget ->
      [
        No_constant_charges (Logic.less_equal constant_units (Logic.int 0));
        Exact_charges_fit (Logic.less_equal exact budget);
      ]
  | Equal_to_budget ->
      [
        No_constant_charges (Logic.less_equal constant_units (Logic.int 0));
        Exact_charges_equal (Logic.equal exact budget);
      ]

let potential_term kind change =
  match kind with Plain -> Cost_expression.positive_part change | Amortized -> change

let domination_for (plan : plan) (path : Path_cost.t) parameters =
  match
    List.filter
      (fun parameter -> not (List.exists (fun listed -> listed.parameter = parameter) parameters))
      path.spendable_parameters
  with
  | _ :: _ as unread -> Error (Unreadable_potential unread)
  | [] ->
      let entry_potentials =
        List.filter_map
          (fun parameter ->
            Option.map
              (fun listed -> listed.entry_potential)
              (List.find_opt (fun listed -> listed.parameter = parameter) parameters))
          path.spendable_parameters
      in
      let total =
        Cost_expression.plus
          (Cost_expression.plus path.charged
             (potential_term plan.bound.kind path.step_potential_change))
          (Cost_expression.sum entry_potentials)
      in
      Ok
        (list_goals
           (find_comparison plan.bound.shape)
           ~constant_units:(Cost_expression.constant_units total)
           ~exact:total.exact ~budget:plan.budget)

type potential_goal =
  | Coefficient_is_nonnegative of Logic.term
  | Published_bound_covers of Logic.term

let nonnegative_potential_goals potential =
  List.map
    (fun coefficient -> Coefficient_is_nonnegative (Logic.less_equal (Logic.int 0) coefficient))
    (Cost_expression.coefficients potential)

let published_bound_goals potential ~published_bound =
  List.map
    (fun coefficient -> Published_bound_covers (Logic.less_equal (Logic.int 0) coefficient))
    (Cost_expression.coefficients (Cost_expression.minus published_bound potential))

module For_testing = struct
  type nonrec monomial = monomial
  type nonrec comparison = comparison = Dominated | At_most_budget | Equal_to_budget

  let factor reference = [ Factor reference ]
  let offset reference = [ Offset reference ]
  let cycle_factor = [ Cycle_factor ]
  let multiply_monomials = multiply_monomials
  let coefficient = Cost_expression.find_coefficient
  let count_monomials (expression : Cost_expression.t) = List.length expression.terms
  let minus = Cost_expression.minus
  let of_monomial = Cost_expression.of_monomial
  let times_monomial = Cost_expression.times_monomial
  let choose = Cost_expression.choose
  let constant_units = Cost_expression.constant_units
  let least = Cost_expression.least
  let charge_for = charge_for
  let budget = budget
  let factor_witness = factor_witness
  let offset_witness = offset_witness
  let list_goals = list_goals
end
