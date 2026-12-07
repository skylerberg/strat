let check packages =
  Database.For_testing.list_diagnostics
    [ Resolve; Interface; Infer; Usage ]
    (Support.make_database packages)

let expect_one_diagnostic = Support.expect_one_diagnostic ~check
let expect_fine text = Support.expect_no_diagnostics ~check [ ("app.main", text) ]

let () =
  Harness.test "an unused binding with a constant's name and type names the constant's path"
    (fun () ->
      expect_one_diagnostic Fixtures.Usage.is_test_of_a_name_like_a_constant "usage.unused_variable"
        ~at:("lucky", 2)
        ~says:
          "`lucky` is never used. A bare name in a pattern binds a variable, which matches every \
           value. To match the constant, write `app.main.lucky`.");
  Harness.test "an unused binding with a constant's name and another type is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.is_test_of_a_name_like_a_constant_of_another_type
        "usage.unused_variable" ~says:"`lucky` is never used. Replace it with `_`.");
  Harness.test "an unused let binding with a constant's name is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.let_named_like_a_constant "usage.unused_variable"
        ~says:"`lucky` is never used. Replace it with `_`.")

let () =
  Harness.test "a variable nothing reads is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.unused_let "usage.unused_variable"
        ~says:"`count` is never used. Replace it with `_`.");
  Harness.test "an unused var is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.unused_var "usage.unused_variable");
  Harness.test "an unused lambda parameter is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.unused_lambda_parameter "usage.unused_variable");
  Harness.test "an unused loop variable is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.unused_loop_variable "usage.unused_variable");
  Harness.test "an unused binding of is is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.unused_binding_of_is "usage.unused_variable");
  Harness.test "an unused quantified variable is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.unused_quantified_variable "usage.unused_variable");
  Harness.test "an unused field of a record pattern is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.record_pattern_with_unused_field "usage.unused_variable"
        ~says:"`second` is never used. Match its field with `second: _`.");
  Harness.test "an unused name in a tuple pattern is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.tuple_pattern_with_an_unused_name "usage.unused_variable"
        ~says:"`name` is never used. Replace it with `_`.");
  Harness.test "a binding of the only field of a variant is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.match_arm_with_unused_binding "usage.unused_variable"
        ~says:"`value` is never used. Replace it with `_`.");
  Harness.test "an unused field beside .. is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.unused_field_beside_rest "usage.unused_variable"
        ~says:"`second` is never used. Delete it, since `..` matches its field.");
  Harness.test "the only written field beside .. is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.unused_only_written_field_beside_rest
        "usage.unused_variable");
  Harness.test "a field matched by position beside .. is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.unused_positional_field_beside_rest
        "usage.unused_variable");
  Harness.test "an unused binding of an or-pattern is reported" (fun () ->
      expect_one_diagnostic Fixtures.Usage.unused_binding_of_an_or_pattern "usage.unused_variable"
        ~says:"`code` is never used. Remove it from every alternative of the pattern.");
  Harness.test "a binding of an or-pattern that its arm reads is not an error" (fun () ->
      expect_fine Fixtures.Usage.or_pattern_binding_read_by_its_arm);
  Harness.test "code after a return is unreachable" (fun () ->
      expect_one_diagnostic Fixtures.Usage.statement_after_return "usage.unreachable_code");
  Harness.test "code after a loop that is never left is unreachable" (fun () ->
      expect_one_diagnostic Fixtures.Usage.statement_after_endless_loop "usage.unreachable_code");
  Harness.test "code after a loop that breaks is reachable" (fun () ->
      expect_fine Fixtures.Usage.statement_after_loop_that_breaks);
  Harness.test "code after a loop that an inner loop's condition breaks is reachable" (fun () ->
      expect_fine Fixtures.Usage.statement_after_loop_that_an_inner_condition_breaks);
  Harness.test "code after a loop that an inner loop's iterable breaks is reachable" (fun () ->
      expect_fine Fixtures.Usage.statement_after_loop_that_an_inner_iterable_breaks);
  Harness.test "code after todo is not unreachable" (fun () ->
      expect_fine Fixtures.Usage.statement_after_todo);
  Harness.test "if false is not reported" (fun () ->
      expect_fine Fixtures.Usage.return_under_if_false);
  Harness.test "a branch after one that returns still runs" (fun () ->
      expect_fine Fixtures.Usage.concurrent_branches_that_both_return);
  Harness.test "code after a block whose branch never finishes is unreachable" (fun () ->
      expect_one_diagnostic Fixtures.Usage.statement_after_concurrent_branches_that_return
        "usage.unreachable_code");
  Harness.test "a float compared with itself by != is an error" (fun () ->
      expect_one_diagnostic Fixtures.Usage.self_comparison_of_a_float "usage.self_comparison"
        ~says:
          "`value != value` compares a value with itself, so it is always false. `==` treats every \
           NaN as equal to itself, so a test for NaN calls `value.is_nan()`.");
  Harness.test "a float compared with itself by == is an error" (fun () ->
      expect_one_diagnostic Fixtures.Usage.self_equality_of_a_float "usage.self_comparison");
  Harness.test "an integer compared with itself is always true" (fun () ->
      expect_one_diagnostic "fn f(count: Int64) -> Bool {\n  count <= count\n}\n"
        "usage.self_comparison"
        ~says:"`count <= count` compares a value with itself, so it is always true.");
  Harness.test "an element compared with itself through one index is an error" (fun () ->
      expect_one_diagnostic
        "fn f(items: List[Int64], index: UInt64) -> Bool\n\
        \  requires index < items.length()\n\
         {\n\
        \  items[index] < items[index]\n\
         }\n"
        "usage.self_comparison" ~says:"always false");
  Harness.test "a field compared with itself is an error" (fun () ->
      expect_one_diagnostic
        "type Point(x: Int64, y: Int64)\n\n\
         fn Point.is_level(self) -> Bool {\n\
        \  self.x == self.x\n\
         }\n"
        "usage.self_comparison" ~says:"`self.x == self.x`");
  Harness.test "a specification may compare a value with itself" (fun () ->
      expect_fine Fixtures.Usage.comparisons_in_specifications);
  Harness.test "comparisons of different places and of calls are not reported" (fun () ->
      expect_fine Fixtures.Usage.comparisons_of_different_places)

let () =
  Harness.test "a var that is assigned and never read is unused" (fun () ->
      expect_one_diagnostic Fixtures.Usage.var_only_assigned "usage.unused_variable"
        ~says:"`other` is assigned but never read. Delete it and its assignments, or read it.");
  Harness.test "a compound assignment reads its var" (fun () ->
      expect_fine Fixtures.Usage.var_assigned_and_read);
  Harness.test "writing through a mut binding changes the place it is bound to" (fun () ->
      expect_fine Fixtures.Usage.mut_bindings_written_through)

let () =
  let expect_unused_capability text = expect_one_diagnostic text "usage.unused_capability" in
  Harness.test "a RunForever that nothing uses is reported" (fun () ->
      expect_unused_capability Fixtures.Usage.run_forever_that_nothing_uses);
  Harness.test "a RunForever written with its module's name is reported" (fun () ->
      expect_unused_capability Fixtures.Usage.run_forever_written_in_full_that_nothing_uses);
  Harness.test "a RunForever listed after another capability is reported" (fun () ->
      expect_unused_capability Fixtures.Usage.run_forever_listed_after_another_capability);
  Harness.test "a RunForever listed before another capability is reported" (fun () ->
      expect_unused_capability Fixtures.Usage.run_forever_listed_before_another_capability);
  Harness.test "a RunForever before another clause is reported" (fun () ->
      expect_unused_capability Fixtures.Usage.run_forever_before_an_ensures);
  Harness.test "a RunForever is used by a recursion" (fun () ->
      expect_fine Fixtures.Usage.run_forever_of_a_recursion);
  Harness.test "a RunForever is used by a lambda passed to a generic callee that may run forever"
    (fun () -> expect_fine Fixtures.Usage.run_forever_of_a_lambda_passed_to_a_generic_callee);
  Harness.test "a RunForever is used by a call of a function that may run forever" (fun () ->
      expect_fine Fixtures.Usage.run_forever_of_a_callee_that_runs_forever);
  Harness.test "a RunForever is used by a while loop whose measure is its condition" (fun () ->
      expect_fine
        Fixtures.Prover.while_loop_toward_a_bound_it_does_not_approach_where_it_may_run_forever);
  Harness.test "a RunForever is used by a while loop whose written measure has a condition"
    (fun () ->
      expect_fine Fixtures.Usage.run_forever_of_a_while_loop_whose_written_measure_has_a_condition);
  Harness.test "a while loop in a lambda does not use its enclosing function's RunForever"
    (fun () -> expect_unused_capability Fixtures.Usage.run_forever_beside_a_while_loop_in_a_lambda)

let () =
  let expect_unused_capability ?says text =
    expect_one_diagnostic ?says text "usage.unused_capability"
  in
  Harness.test "a capability used by a call, an operation, a lambda, or a recursion is not reported"
    (fun () -> expect_fine Fixtures.Usage.capabilities_used_in_each_way);
  Harness.test "a capability that nothing uses is reported" (fun () ->
      expect_unused_capability Fixtures.Usage.capability_that_nothing_uses
        ~says:
          "Nothing in `app.main.greeting` uses `Console`, so no caller of `app.main.greeting` \
           needs it. Remove it.");
  Harness.test "a Panic with a condition that nothing uses is reported" (fun () ->
      expect_unused_capability Fixtures.Usage.panic_unless_that_nothing_uses);
  Harness.test "a capability that a provide gives is not a use of the declared one" (fun () ->
      expect_unused_capability Fixtures.Usage.capability_given_by_a_provide);
  Harness.test "returning a lambda does not use the capabilities that the lambda uses" (fun () ->
      expect_unused_capability Fixtures.Usage.capability_of_a_returned_lambda);
  Harness.test "a capability parameter is unused where no function that uses it is called"
    (fun () -> expect_unused_capability Fixtures.Usage.capability_parameter_that_nothing_calls);
  Harness.test "a call in a quantifier does not use its test's Panic" (fun () ->
      expect_unused_capability Fixtures.Usage.panic_used_only_in_a_quantifier);
  Harness.test "an operation in a specification does not use Panic" (fun () ->
      expect_unused_capability Fixtures.Usage.panic_used_only_in_an_ensures);
  Harness.test "a test's capability that nothing uses is reported" (fun () ->
      expect_unused_capability Fixtures.Usage.test_capability_that_nothing_uses
        ~says:"Nothing in the test \"adds\" uses `Console`. Remove it.")

let () =
  let check_parameters packages =
    Database.For_testing.list_diagnostics
      [ Resolve; Interface; Infer; Usage; Package_usage ]
      (Support.make_database packages)
  in
  let expect_used ?(file = "app.main") text =
    Support.expect_no_diagnostics ~check:check_parameters [ (file, text) ]
  in
  Harness.test "a parameter that nothing uses is reported" (fun () ->
      Support.expect_one_diagnostic ~check:check_parameters Fixtures.Usage.unused_parameter
        "usage.unused_parameter" ~at:("label", 1)
        ~says:
          "Nothing in `app.main.describe` uses the parameter `label`. Remove it from the signature \
           and from every call.");
  Harness.test "a parameter that only a requires reads is used" (fun () ->
      expect_used Fixtures.Usage.parameter_read_only_by_a_requires);
  Harness.test "a parameter that only a cost clause reads is used" (fun () ->
      expect_used Fixtures.Usage.parameter_read_only_by_a_cost_clause);
  Harness.test "a parameter that only a proof block reads is used" (fun () ->
      expect_used Fixtures.Usage.parameter_read_only_by_a_proof);
  Harness.test "a method that ignores self is not reported" (fun () ->
      expect_used Fixtures.Usage.method_that_ignores_self);
  Harness.test "an unused parameter of a trait impl's method is not reported" (fun () ->
      expect_used Fixtures.Usage.impl_method_with_an_unused_parameter);
  Harness.test "an unused parameter of a capability implementation is not reported" (fun () ->
      expect_used Fixtures.Usage.capability_impl_with_an_unused_parameter);
  Harness.test "an unused parameter of a trait's provided method is not reported" (fun () ->
      expect_used Fixtures.Usage.trait_method_body_with_an_unused_parameter);
  Harness.test "an unused parameter of main is not reported" (fun () ->
      expect_used ~file:"app.main" Fixtures.Package_checks.entry_point_alone);
  Harness.test "an unused parameter of a function named as a value is not reported" (fun () ->
      expect_used Fixtures.Usage.unused_parameter_of_a_function_named_as_a_value);
  Harness.test "an unused parameter of a function whose body is todo is not reported" (fun () ->
      expect_used Fixtures.Usage.function_whose_body_is_todo);
  Harness.test "an unused parameter of a function with a todo in one branch is not reported"
    (fun () -> expect_used Fixtures.Usage.function_with_a_todo_in_one_branch);
  Harness.test "a parameter only passed to its own position of a recursive call is reported"
    (fun () ->
      Support.expect_one_diagnostic ~check:check_parameters
        Fixtures.Usage.parameter_only_passed_to_a_recursive_call "usage.unused_parameter"
        ~at:("base", 1) ~says:"Nothing in `app.main.sum_steps` uses the parameter `base`.");
  Harness.test
    "a parameter only passed by its label to its own position of a recursive call is reported"
    (fun () ->
      Support.expect_one_diagnostic ~check:check_parameters
        Fixtures.Usage.parameter_only_passed_by_its_label_to_a_recursive_call
        "usage.unused_parameter" ~at:("base", 1));
  Harness.test "parameters swapped in a recursive call are used" (fun () ->
      expect_used Fixtures.Usage.parameters_swapped_in_a_recursive_call);
  Harness.test "an expression of a parameter passed to a recursive call uses the parameter"
    (fun () -> expect_used Fixtures.Usage.expression_of_a_parameter_passed_to_a_recursive_call)
