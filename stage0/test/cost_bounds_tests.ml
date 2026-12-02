open Cost_bounds
module Testing = Cost_bounds.For_testing

let make_variable label = Logic.Symbol (Logic.Symbol.Variable { label; numbers = [] })
let callee_path index = Path.make_standard_path [ "costs" ] (Printf.sprintf "callee_%d" index)
let reference_to index = { owner = Named_function (callee_path index); clause = 0 }
let factor_of index = Testing.factor (reference_to index)
let offset_of index = Testing.offset (reference_to index)

let expect_term what ~expected actual =
  if actual <> expected then
    Harness.fail "%s: expected %s, got %s" what (Logic.show_term expected) (Logic.show_term actual)

let expect_count what ~expected actual =
  if actual <> expected then Harness.fail "%s: expected %d, got %d" what expected actual

let time_bound kind shape = { resource = Time; kind; shape; condition = [] }

let call_at bounds lent_or_transferred_parameters =
  { bounds; is_in_cycle = false; lent_or_transferred_parameters; reaches = [] }

let calls_bound target growth =
  {
    resource = Calls target;
    kind = Plain;
    shape = Asymptotic (Cost_expression.of_exact growth);
    condition = [];
  }

let calls_bound_of index target =
  { reference = reference_to index; bound = calls_bound target (Logic.int 1) }

let reaching_call bounds ~counted ~reach =
  {
    bounds;
    is_in_cycle = false;
    lent_or_transferred_parameters = [];
    reaches = [ { counted; reach } ];
  }

let counting_parameter index = calls_bound (Function_parameter index) (make_variable "length")
let charge (caller : bound) call = charge_call caller.kind caller.resource call

let add_call path call =
  match call.charge with
  | Some charged -> Path_cost.charge_call path charged call.spendable_parameters
  | None -> Harness.fail "the call was not charged"

let expect_charge call =
  match call.charge with Some charge -> charge | None -> Harness.fail "the call was not charged"

let constant_bound_of index kind =
  {
    reference = reference_to index;
    bound = time_bound kind (Asymptotic (Cost_expression.of_exact (Logic.int 1)));
  }

let linear_bound kind =
  time_bound kind (Asymptotic (Cost_expression.of_exact (make_variable "length")))

let checked_plan bound =
  match plan_bound bound with
  | Some plan -> plan
  | None -> Harness.fail "plan_bound does not plan this bound"

let expect_unreadable bound path parameter =
  match domination_for (checked_plan bound) path [] with
  | Error (Unreadable_potential parameters) ->
      if parameters <> [ parameter ] then
        Harness.fail "%d parameters are unreadable" (List.length parameters)
  | Ok _ -> Harness.fail "the bound was proven without the entry potential"

let name_goal = function
  | Constant_charges_fit _ -> "Constant_charges_fit"
  | All_charges_fit _ -> "All_charges_fit"
  | No_constant_charges _ -> "No_constant_charges"
  | Exact_charges_fit _ -> "Exact_charges_fit"
  | Exact_charges_equal _ -> "Exact_charges_equal"

let read_goal_formula = function
  | Constant_charges_fit formula
  | All_charges_fit formula
  | No_constant_charges formula
  | Exact_charges_fit formula
  | Exact_charges_equal formula ->
      formula

let read_potential_goal_formula = function
  | Coefficient_is_nonnegative formula | Published_bound_covers formula -> formula

let list_goals_of comparison =
  Testing.list_goals comparison ~constant_units:(make_variable "units")
    ~exact:(make_variable "exact") ~budget:(make_variable "budget")

let list_goals_of_path bound path =
  match domination_for (checked_plan bound) path [] with
  | Ok goals -> goals
  | Error _ -> Harness.fail "the path has no domination goals"

let read_goal goals index =
  match List.nth_opt goals index with
  | Some goal -> read_goal_formula goal
  | None -> Harness.fail "there is no goal %d of %d" index (List.length goals)

let read_potential_goal goals index =
  match List.nth_opt goals index with
  | Some goal -> read_potential_goal_formula goal
  | None -> Harness.fail "there is no goal %d of %d" index (List.length goals)

let read_coefficient coefficients index =
  match List.nth_opt coefficients index with
  | Some coefficient -> coefficient
  | None -> Harness.fail "there is no coefficient %d of %d" index (List.length coefficients)

let read_shape_budget bound = Testing.budget bound.shape
let explicit index = Explicit index

let () =
  Harness.test
    "a callee outside the cycle is charged its growth in its own factor, plus its own offset"
    (fun () ->
      let length = make_variable "length" in
      let charge =
        Testing.charge_for (reference_to 1)
          (Asymptotic (Cost_expression.of_exact length))
          ~is_in_cycle:false
      in
      expect_term "the coefficient of the callee's factor" ~expected:(Logic.at_least_zero length)
        (Testing.coefficient charge (factor_of 1));
      expect_term "the coefficient of the callee's offset" ~expected:(Logic.int 1)
        (Testing.coefficient charge (offset_of 1));
      expect_term "the exact part" ~expected:(Logic.int 0) (Cost_expression.exact charge));
  Harness.test "a callee in the cycle is charged its shape in the cycle factor" (fun () ->
      let length = make_variable "length" in
      let charge =
        Testing.charge_for (reference_to 1)
          (Asymptotic (Cost_expression.of_exact length))
          ~is_in_cycle:true
      in
      let shape =
        Logic.add
          (Logic.multiply Testing.factor_witness (Logic.at_least_zero length))
          Testing.offset_witness
      in
      expect_term "the coefficient of the cycle factor" ~expected:shape
        (Testing.coefficient charge Testing.cycle_factor);
      expect_count "the monomials of the charge" ~expected:1 (Testing.count_monomials charge));
  Harness.test "an exactly bounded callee is charged its limit in the exact part" (fun () ->
      let length = make_variable "length" in
      let charge =
        Testing.charge_for (reference_to 1)
          (At_most (Cost_expression.of_exact length))
          ~is_in_cycle:false
      in
      expect_term "the exact part" ~expected:length (Cost_expression.exact charge);
      expect_count "the monomials of the charge" ~expected:0 (Testing.count_monomials charge));
  Harness.test "times_monomial keeps the coefficient of every monomial" (fun () ->
      let exact = make_variable "exact" and offset = make_variable "offset" in
      let expression =
        Cost_expression.plus (Cost_expression.of_exact exact)
          (Testing.of_monomial (offset_of 2) offset)
      in
      let product = Testing.times_monomial expression (factor_of 1) in
      expect_term "the coefficient of the factor" ~expected:exact
        (Testing.coefficient product (factor_of 1));
      expect_term "the coefficient of the product" ~expected:offset
        (Testing.coefficient product (Testing.multiply_monomials (offset_of 2) (factor_of 1)));
      expect_term "the exact part" ~expected:(Logic.int 0) (Cost_expression.exact product));
  Harness.test "plus keeps the coefficient of every monomial" (fun () ->
      let exact = make_variable "exact"
      and first_factor = make_variable "first_factor"
      and second_factor = make_variable "second_factor"
      and offset = make_variable "offset" in
      let first =
        Cost_expression.plus
          (Testing.of_monomial (factor_of 1) first_factor)
          (Cost_expression.of_exact exact)
      in
      let second =
        Cost_expression.plus
          (Testing.of_monomial (factor_of 1) second_factor)
          (Testing.of_monomial (offset_of 1) offset)
      in
      let total = Cost_expression.plus first second in
      expect_term "the coefficient of the shared factor"
        ~expected:(Logic.add first_factor second_factor)
        (Testing.coefficient total (factor_of 1));
      expect_term "the coefficient of the offset" ~expected:offset
        (Testing.coefficient total (offset_of 1));
      expect_term "the exact part" ~expected:exact (Cost_expression.exact total));
  Harness.test "minus subtracts the coefficient of every monomial" (fun () ->
      let first_factor = make_variable "first_factor"
      and second_factor = make_variable "second_factor" in
      let difference =
        Testing.minus
          (Testing.of_monomial (factor_of 1) first_factor)
          (Testing.of_monomial (factor_of 1) second_factor)
      in
      expect_term "the coefficient of the factor"
        ~expected:(Logic.subtract first_factor second_factor)
        (Testing.coefficient difference (factor_of 1)));
  Harness.test "a product of the same constants is one monomial whatever the order of its factors"
    (fun () ->
      if
        Testing.multiply_monomials (factor_of 1) (offset_of 2)
        <> Testing.multiply_monomials (offset_of 2) (factor_of 1)
      then Harness.fail "the two orders gave different monomials");
  Harness.test "plus adds the coefficients of one product written in two orders" (fun () ->
      let total =
        Cost_expression.plus
          (Testing.of_monomial
             (Testing.multiply_monomials (factor_of 1) (offset_of 2))
             (Logic.int 2))
          (Testing.of_monomial
             (Testing.multiply_monomials (offset_of 2) (factor_of 1))
             (Logic.int 3))
      in
      expect_count "the monomials of the sum" ~expected:1 (Testing.count_monomials total);
      expect_term "the coefficient of the product" ~expected:(Logic.int 5)
        (Testing.coefficient total (Testing.multiply_monomials (factor_of 1) (offset_of 2))));
  Harness.test "times multiplies the exact part and every coefficient" (fun () ->
      let count = make_variable "count" in
      let product =
        Cost_expression.times
          (Cost_expression.plus
             (Cost_expression.of_exact (Logic.int 2))
             (Testing.of_monomial (factor_of 1) (Logic.int 3)))
          count
      in
      expect_term "the exact part"
        ~expected:(Logic.multiply (Logic.int 2) count)
        (Cost_expression.exact product);
      expect_term "the coefficient of the factor"
        ~expected:(Logic.multiply (Logic.int 3) count)
        (Testing.coefficient product (factor_of 1)));
  Harness.test "positive_part raises every coefficient to at least zero" (fun () ->
      let positive =
        Cost_expression.positive_part
          (Cost_expression.plus
             (Cost_expression.of_exact (Logic.int (-4)))
             (Testing.of_monomial (factor_of 1) (Logic.int (-3))))
      in
      expect_term "the exact part" ~expected:(Logic.int 0) (Cost_expression.exact positive);
      expect_term "the coefficient of the factor" ~expected:(Logic.int 0)
        (Testing.coefficient positive (factor_of 1)));
  Harness.test "choose selects each coefficient by the condition" (fun () ->
      let condition = make_variable "condition" in
      let chosen =
        Testing.choose condition
          ~when_true:(Testing.of_monomial (factor_of 1) (Logic.int 2))
          ~when_false:(Cost_expression.of_exact (Logic.int 7))
      in
      expect_term "the exact part"
        ~expected:(Logic.ite condition (Logic.int 0) (Logic.int 7))
        (Cost_expression.exact chosen);
      expect_term "the coefficient of the factor"
        ~expected:(Logic.ite condition (Logic.int 2) (Logic.int 0))
        (Testing.coefficient chosen (factor_of 1)));
  Harness.test "constant_units ignores negative coefficients" (fun () ->
      let expression =
        Cost_expression.plus
          (Cost_expression.plus
             (Testing.of_monomial (factor_of 1) (Logic.int 3))
             (Testing.of_monomial (offset_of 1) (Logic.int (-2))))
          (Cost_expression.of_exact (Logic.int (-5)))
      in
      expect_term "the constant units" ~expected:(Logic.int 3) (Testing.constant_units expression));
  Harness.test "least keeps the charge with fewer units" (fun () ->
      let least =
        Testing.least
          (Cost_expression.of_exact (Logic.int 3))
          (Cost_expression.of_exact (Logic.int 5))
      in
      expect_term "the exact part"
        ~expected:
          (Logic.ite (Logic.less_equal (Logic.int 3) (Logic.int 5)) (Logic.int 3) (Logic.int 5))
        (Cost_expression.exact least));
  Harness.test "with_coefficients replaces the coefficients in the order coefficients lists them"
    (fun () ->
      let expression =
        Cost_expression.plus
          (Cost_expression.of_exact (Logic.int 1))
          (Testing.of_monomial (factor_of 1) (Logic.int 2))
      in
      let replacements = [ make_variable "exact"; make_variable "factor" ] in
      expect_count "the coefficients" ~expected:(List.length replacements)
        (Cost_expression.coefficient_count expression);
      let replaced = Cost_expression.with_coefficients expression replacements in
      expect_term "the exact part" ~expected:(make_variable "exact")
        (Cost_expression.exact replaced);
      expect_term "the coefficient of the factor" ~expected:(make_variable "factor")
        (Testing.coefficient replaced (factor_of 1)));
  Harness.test "from_term replaces a cost term by its value" (fun () ->
      let atom = Logic.Symbol.Variable { label = "time"; numbers = [] } in
      match
        Cost_expression.from_term (Logic.Symbol atom)
          [ { atom; value = domination_constant (reference_to 1) } ]
      with
      | Some expression ->
          expect_term "the coefficient of the factor" ~expected:(Logic.int 1)
            (Testing.coefficient expression (factor_of 1));
          expect_term "the coefficient of the offset" ~expected:(Logic.int 1)
            (Testing.coefficient expression (offset_of 1))
      | None -> Harness.fail "a cost term is a polynomial in the cost terms");
  Harness.test "from_term multiplies a cost term by the factor it is multiplied by" (fun () ->
      let atom = Logic.Symbol.Variable { label = "time"; numbers = [] } in
      let length = make_variable "length" in
      match
        Cost_expression.from_term
          (Logic.multiply length (Logic.Symbol atom))
          [ { atom; value = domination_constant (reference_to 1) } ]
      with
      | Some expression ->
          expect_term "the coefficient of the factor" ~expected:length
            (Testing.coefficient expression (factor_of 1));
          expect_term "the coefficient of the offset" ~expected:length
            (Testing.coefficient expression (offset_of 1));
          expect_term "the exact part" ~expected:(Logic.int 0) (Cost_expression.exact expression)
      | None -> Harness.fail "a product of a cost term is a polynomial in the cost terms");
  Harness.test "from_term rejects a cost term in a condition" (fun () ->
      let atom = Logic.Symbol.Variable { label = "time"; numbers = [] } in
      let term =
        Logic.ite
          (Logic.greater_equal (Logic.Symbol atom) (Logic.int 0))
          (Logic.int 1) (Logic.int 2)
      in
      if
        Option.is_some
          (Cost_expression.from_term term
             [ { atom; value = domination_constant (reference_to 1) } ])
      then Harness.fail "a cost term in a condition was read as a polynomial");
  Harness.test "the goals of an O bound are Constant_charges_fit and All_charges_fit" (fun () ->
      let goals = list_goals_of Dominated in
      Harness.expect_strings
        ~expected:[ "Constant_charges_fit"; "All_charges_fit" ]
        (List.map name_goal goals);
      expect_term "the formula of Constant_charges_fit"
        ~expected:(Logic.less_equal (make_variable "units") (make_variable "budget"))
        (read_goal goals 0);
      expect_term "the formula of All_charges_fit"
        ~expected:
          (Logic.less_equal
             (Logic.add (make_variable "units") (make_variable "exact"))
             (make_variable "budget"))
        (read_goal goals 1));
  Harness.test "the goals of an at-most bound are No_constant_charges and Exact_charges_fit"
    (fun () ->
      let goals = list_goals_of At_most_budget in
      Harness.expect_strings
        ~expected:[ "No_constant_charges"; "Exact_charges_fit" ]
        (List.map name_goal goals);
      expect_term "the formula of No_constant_charges"
        ~expected:(Logic.less_equal (make_variable "units") (Logic.int 0))
        (read_goal goals 0);
      expect_term "the formula of Exact_charges_fit"
        ~expected:(Logic.less_equal (make_variable "exact") (make_variable "budget"))
        (read_goal goals 1));
  Harness.test "the goals of an exact bound are No_constant_charges and Exact_charges_equal"
    (fun () ->
      let goals = list_goals_of Equal_to_budget in
      Harness.expect_strings
        ~expected:[ "No_constant_charges"; "Exact_charges_equal" ]
        (List.map name_goal goals);
      expect_term "the formula of Exact_charges_equal"
        ~expected:(Logic.equal (make_variable "exact") (make_variable "budget"))
        (read_goal goals 1));
  Harness.test
    "a plain caller of an amortized-only callee may spend the potential of the parameters it lends"
    (fun () ->
      let charge =
        charge (linear_bound Plain)
          (call_at [ constant_bound_of 1 Amortized ] [ explicit 0; explicit 2 ])
      in
      if charge.spendable_parameters <> [ explicit 0; explicit 2 ] then
        Harness.fail "the call makes %d parameters spendable"
          (List.length charge.spendable_parameters));
  Harness.test "an amortized caller of a plain callee spends no parameter's potential" (fun () ->
      let charge =
        charge (linear_bound Amortized) (call_at [ constant_bound_of 1 Plain ] [ explicit 0 ])
      in
      if charge.spendable_parameters <> [] || Option.is_none charge.charge then
        Harness.fail "an amortized caller of a plain callee is charged the plain bound alone");
  Harness.test "a call with no bound on the caller's resource is unbounded" (fun () ->
      if Option.is_some (charge (linear_bound Plain) (call_at [] [])).charge then
        Harness.fail "a call with no bound was charged");
  Harness.test "charge_steps adds the steps to the exact part" (fun () ->
      let path =
        Path_cost.charge_steps
          (Path_cost.charge_steps Path_cost.zero (Logic.int 4))
          (make_variable "steps")
      in
      expect_term "the exact part"
        ~expected:(Logic.add (Logic.int 4) (make_variable "steps"))
        (Cost_expression.exact path.charged));
  Harness.test
    "record_step_potential_change adds the potential after a step less the potential before it"
    (fun () ->
      let path =
        Path_cost.record_step_potential_change Path_cost.zero
          ~before:(Cost_expression.of_exact (make_variable "before"))
          ~after:(Cost_expression.of_exact (make_variable "after"))
      in
      expect_term "the step potential change"
        ~expected:(Logic.subtract (make_variable "after") (make_variable "before"))
        (Cost_expression.exact path.step_potential_change));
  Harness.test "repeated multiplies the charges of one iteration by the iterations" (fun () ->
      let loop_cost =
        Path_cost.repeated
          (Path_cost.charge_steps Path_cost.zero (Logic.int 3))
          (make_variable "iterations")
      in
      expect_term "the exact part"
        ~expected:(Logic.multiply (Logic.int 3) (make_variable "iterations"))
        (Cost_expression.exact loop_cost.charged));
  Harness.test "coefficients lists the exact part, then the coefficient of each monomial" (fun () ->
      let coefficients =
        Cost_expression.coefficients
          (Cost_expression.plus
             (Cost_expression.of_exact (make_variable "exact"))
             (Testing.of_monomial (factor_of 1) (make_variable "factor")))
      in
      expect_count "the coefficients" ~expected:2 (List.length coefficients);
      expect_term "the first coefficient" ~expected:(make_variable "exact")
        (read_coefficient coefficients 0);
      expect_term "the second coefficient" ~expected:(make_variable "factor")
        (read_coefficient coefficients 1));
  Harness.test
    "a callee's calls bound on its own parameter is charged for the caller's parameter it receives"
    (fun () ->
      let call =
        reaching_call
          [ calls_bound_of 1 (Function_parameter 2) ]
          ~counted:(Function_parameter 0)
          ~reach:
            (Tracked { is_call_of_target = false; receiving_targets = [ Function_parameter 2 ] })
      in
      expect_term "the coefficient of the callee's factor" ~expected:(Logic.int 1)
        (Testing.coefficient (expect_charge (charge (counting_parameter 0) call)) (factor_of 1)));
  Harness.test "a callee's calls bound counts only the parameter it names" (fun () ->
      let call =
        reaching_call
          [ calls_bound_of 1 (Function_parameter 0) ]
          ~counted:(Function_parameter 0)
          ~reach:
            (Tracked { is_call_of_target = false; receiving_targets = [ Function_parameter 2 ] })
      in
      if Option.is_some (charge (counting_parameter 0) call).charge then
        Harness.fail "a bound on the callee's parameter 0 was charged for its parameter 2");
  Harness.test "a target that two parameters receive is charged the sum of their bounds" (fun () ->
      let call =
        reaching_call
          [ calls_bound_of 1 (Function_parameter 1); calls_bound_of 2 (Function_parameter 2) ]
          ~counted:(Function_parameter 0)
          ~reach:
            (Tracked
               {
                 is_call_of_target = false;
                 receiving_targets = [ Function_parameter 1; Function_parameter 2 ];
               })
      in
      let charge = expect_charge (charge (counting_parameter 0) call) in
      expect_term "the coefficient of the first factor" ~expected:(Logic.int 1)
        (Testing.coefficient charge (factor_of 1));
      expect_term "the coefficient of the second factor" ~expected:(Logic.int 1)
        (Testing.coefficient charge (factor_of 2)));
  Harness.test "a call that cannot reach the counted target is charged nothing" (fun () ->
      let call =
        reaching_call [] ~counted:(Function_parameter 0)
          ~reach:(Tracked { is_call_of_target = false; receiving_targets = [] })
      in
      let charge = expect_charge (charge (counting_parameter 0) call) in
      expect_term "the exact part" ~expected:(Logic.int 0) (Cost_expression.exact charge);
      expect_count "the monomials of the charge" ~expected:0 (Testing.count_monomials charge));
  Harness.test "a call of the counted target is charged one call" (fun () ->
      let call =
        reaching_call [] ~counted:(Function_parameter 0)
          ~reach:(Tracked { is_call_of_target = true; receiving_targets = [] })
      in
      expect_term "the exact part" ~expected:(Logic.int 1)
        (Cost_expression.exact (expect_charge (charge (counting_parameter 0) call))));
  Harness.test "a calls bound on a capability covers the calls of each of its methods" (fun () ->
      let console = Path.make_standard_path [ "console" ] "Console" in
      let method_ = Capability_method (console, "print") in
      let call =
        reaching_call
          [ calls_bound_of 1 (Capability console) ]
          ~counted:method_
          ~reach:(Tracked { is_call_of_target = false; receiving_targets = [ method_ ] })
      in
      expect_term "the coefficient of the callee's factor" ~expected:(Logic.int 1)
        (Testing.coefficient
           (expect_charge (charge (calls_bound method_ (make_variable "length")) call))
           (factor_of 1)));
  Harness.test "a call that reaches the counted target untracked is unbounded" (fun () ->
      let call =
        reaching_call
          [ calls_bound_of 1 (Function_parameter 0) ]
          ~counted:(Function_parameter 0) ~reach:Untracked
      in
      if Option.is_some (charge (counting_parameter 0) call).charge then
        Harness.fail "an untracked call was charged");
  Harness.test "a credit in a callee's constants cancels the charge for that callee" (fun () ->
      let caller = linear_bound Amortized in
      let path =
        Path_cost.record_step_potential_change
          (add_call Path_cost.zero (charge caller (call_at [ constant_bound_of 1 Amortized ] [])))
          ~before:(domination_constant (reference_to 1))
          ~after:Cost_expression.zero
      in
      expect_term "the formula of Constant_charges_fit"
        ~expected:(Logic.less_equal (Logic.int 0) (read_shape_budget caller))
        (read_goal (list_goals_of_path caller path) 0));
  Harness.test "a credit in coins leaves the constant units unchanged" (fun () ->
      let caller = linear_bound Amortized in
      let path =
        Path_cost.record_step_potential_change
          (add_call Path_cost.zero (charge caller (call_at [ constant_bound_of 1 Amortized ] [])))
          ~before:(Cost_expression.of_exact (Logic.int 2))
          ~after:Cost_expression.zero
      in
      expect_term "the formula of Constant_charges_fit"
        ~expected:(Logic.less_equal (Logic.int 2) (read_shape_budget caller))
        (read_goal (list_goals_of_path caller path) 0));
  Harness.test "an amortized bound counts a decrease in potential" (fun () ->
      let bound = linear_bound Amortized in
      let path =
        Path_cost.record_step_potential_change Path_cost.zero
          ~before:(Cost_expression.of_exact (Logic.int 3))
          ~after:Cost_expression.zero
      in
      expect_term "the formula of All_charges_fit"
        ~expected:(Logic.less_equal (Logic.int (-3)) (read_shape_budget bound))
        (read_goal (list_goals_of_path bound path) 1));
  Harness.test "a plain bound does not count a decrease in potential" (fun () ->
      let bound = linear_bound Plain in
      let path =
        Path_cost.record_step_potential_change Path_cost.zero
          ~before:(Cost_expression.of_exact (Logic.int 3))
          ~after:Cost_expression.zero
      in
      expect_term "the formula of All_charges_fit"
        ~expected:(Logic.less_equal (Logic.int 0) (read_shape_budget bound))
        (read_goal (list_goals_of_path bound path) 1));
  Harness.test
    "a plain caller is charged the callee's plain bound when the callee also states an amortized \
     one" (fun () ->
      let charge =
        expect_charge
          (charge (linear_bound Plain)
             (call_at [ constant_bound_of 1 Amortized; constant_bound_of 2 Plain ] []))
      in
      expect_term "the coefficient of the plain bound's factor" ~expected:(Logic.int 1)
        (Testing.coefficient charge (factor_of 2));
      expect_term "the coefficient of the amortized bound's factor" ~expected:(Logic.int 0)
        (Testing.coefficient charge (factor_of 1)));
  Harness.test "every coefficient of a potential is obliged to be nonnegative" (fun () ->
      let exact = make_variable "exact" and factor = make_variable "factor" in
      let goals =
        nonnegative_potential_goals
          (Cost_expression.plus (Cost_expression.of_exact exact)
             (Testing.of_monomial (factor_of 1) factor))
      in
      expect_count "the goals" ~expected:2 (List.length goals);
      expect_term "the goal of the exact part"
        ~expected:(Logic.less_equal (Logic.int 0) exact)
        (read_potential_goal goals 0);
      expect_term "the goal of the factor"
        ~expected:(Logic.less_equal (Logic.int 0) factor)
        (read_potential_goal goals 1));
  Harness.test "a published bound is obliged to cover each coefficient of the potential" (fun () ->
      let stated = make_variable "stated"
      and published = make_variable "published"
      and offset = make_variable "offset" in
      let potential =
        Cost_expression.plus
          (Testing.of_monomial (factor_of 1) stated)
          (Testing.of_monomial (offset_of 1) offset)
      in
      let goals =
        published_bound_goals potential
          ~published_bound:(Testing.of_monomial (factor_of 1) published)
      in
      expect_count "the goals" ~expected:3 (List.length goals);
      expect_term "the goal of the factor"
        ~expected:(Logic.less_equal (Logic.int 0) (Logic.subtract published stated))
        (read_potential_goal goals 1);
      expect_term "the goal of the offset, which only the potential lists"
        ~expected:(Logic.less_equal (Logic.int 0) (Logic.subtract (Logic.int 0) offset))
        (read_potential_goal goals 2));
  Harness.test "domination_for reports a spendable parameter with no entry potential" (fun () ->
      let bound = linear_bound Plain in
      let path =
        add_call Path_cost.zero
          (charge bound (call_at [ constant_bound_of 1 Amortized ] [ explicit 0 ]))
      in
      expect_unreadable bound path (explicit 0));
  Harness.test "a plain bound cannot spend the potential of a provider that it cannot read"
    (fun () ->
      let bound = linear_bound Plain in
      let provider = Provider (Path.make_standard_path [ "console" ] "Console") in
      let path =
        add_call Path_cost.zero
          (charge bound (call_at [ constant_bound_of 1 Amortized ] [ provider ]))
      in
      expect_unreadable bound path provider);
  Harness.test "join keeps the spendable parameters of both branches" (fun () ->
      let caller = linear_bound Plain in
      let spend_through parameter =
        add_call Path_cost.zero
          (charge caller (call_at [ constant_bound_of 1 Amortized ] [ explicit parameter ]))
      in
      let joined =
        Path_cost.join ~when_true:(spend_through 0) ~when_false:(spend_through 1)
          (make_variable "condition")
      in
      if
        not
          (List.mem (explicit 0) joined.spendable_parameters
          && List.mem (explicit 1) joined.spendable_parameters)
      then Harness.fail "the join lost a branch's spendable parameter");
  Harness.test "since keeps only the parameters made spendable after the entry" (fun () ->
      let caller = linear_bound Plain in
      let spend_through path parameter =
        add_call path
          (charge caller (call_at [ constant_bound_of 1 Amortized ] [ explicit parameter ]))
      in
      let entry = spend_through Path_cost.zero 0 in
      let iteration = Path_cost.since (spend_through entry 1) ~entry in
      if
        List.mem (explicit 0) iteration.spendable_parameters
        || not (List.mem (explicit 1) iteration.spendable_parameters)
      then Harness.fail "since kept the wrong spendable parameters")
