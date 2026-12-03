let find_key packages name =
  match
    List.find_opt
      (fun (declaration : Names.declaration) ->
        match declaration.key.path with
        | Top { name = declared; _ } | Test { name = declared; _ } -> declared = name
        | _ -> false)
      (Support.list_declarations packages (Support.parse_module "app.main"))
  with
  | Some declaration -> declaration.key
  | None -> failwith ("the program declares no " ^ name)

let prove_rewritten ~name rewrite text =
  let packages = Support.setup [ ("app.main", text) ] in
  Database.For_testing.prove_rewritten (Support.make_database packages) (find_key packages name)
    ~rewrite Support.solver

let show_diagnostics diagnostics =
  String.concat "; "
    (List.map
       (fun (diagnostic : Diagnostic.t) ->
         Diagnostic.Code.name diagnostic.code ^ " " ^ diagnostic.message)
       diagnostics)

let expect_proven ~name rewrite text =
  match prove_rewritten ~name rewrite text with
  | [] -> ()
  | diagnostics -> Harness.fail "%s" (show_diagnostics diagnostics)

let expect_one_failure ~name ?says ?at rewrite text =
  Support.expect_diagnostic ~list_diagnostics:(prove_rewritten ~name rewrite) ?says ?at text
    "prover.assertion"

let is_at_least_zero term = Ghost_builder.Compare (Greater_equal, term, Integer 0)

let assign_before_and_in_one_branch code =
  let code, chosen = Ghost_builder.declare_ghost code in
  let origin = Ghost_builder.find_returned_origin code in
  let formula = Ghost_builder.formula code.body ~origin in
  let set value = Ghost_builder.assign chosen (formula (Integer value)) in
  let holds value = Ghost_builder.Compare (Equal, Ghost chosen, Integer value) in
  code
  |> Ghost_builder.rewrite_first Ghost_builder.is_conditional (fun statement ->
      [ set 10; Ghost_builder.append_to_then [ set 20 ] statement ])
  |> Ghost_builder.rewrite_first Ghost_builder.is_return (fun statement ->
      [
        Ghost_builder.assert_
          (formula
             (And (Implies (Source "flag", holds 20), Implies (Not (Source "flag"), holds 10))))
          (Ghost_builder.generated origin);
        statement;
      ])

let count_iterations ~invariant code =
  let code, counter = Ghost_builder.declare_ghost code in
  let origin = (Ghost_builder.find_statement Ghost_builder.is_while code).origin in
  let formula = Ghost_builder.formula code.body ~origin in
  Ghost_builder.rewrite_first Ghost_builder.is_while
    (fun statement ->
      [
        Ghost_builder.assign counter (formula (Integer 0));
        statement
        |> Ghost_builder.append_to_loop_body
             [ Ghost_builder.assign counter (formula (Add (Ghost counter, Integer 1))) ]
        |> Ghost_builder.add_loop_clause
             (Invariant
                {
                  clause = formula (invariant (Ghost_builder.Ghost counter));
                  arguments = [];
                  reason = Ghost_builder.generated origin;
                });
      ])
    code

let choose_between_zero_and_ten ~witness ~asserted code =
  let code, chosen = Ghost_builder.declare_ghost code in
  let origin = Ghost_builder.find_returned_origin code in
  let formula = Ghost_builder.formula code.body ~origin in
  let condition =
    formula
      (And
         ( Compare (Less_equal, Integer 0, Ghost chosen),
           Compare (Less_equal, Ghost chosen, Integer 10) ))
  in
  Ghost_builder.rewrite_first Ghost_builder.is_return
    (fun statement ->
      Ghost_builder.choose chosen ~condition ~witness:(formula (Integer witness))
        (Ghost_builder.generated origin)
      :: List.map
           (fun asserted ->
             Ghost_builder.assert_ (formula (asserted chosen)) (Ghost_builder.generated origin))
           asserted
      @ [ statement ])
    code

let call_ghost_function ~definition ~asserted code =
  let origin = Ghost_builder.find_returned_origin code in
  let function_formula = Ghost_builder.formula ~arity:1 code.body ~origin in
  let formula = Ghost_builder.formula code.body ~origin in
  let code, ghost_function =
    Ghost_builder.define_ghost_function code
      (definition function_formula (Ghost_builder.generated origin))
  in
  Ghost_builder.rewrite_first Ghost_builder.is_return
    (fun statement ->
      List.map
        (fun asserted ->
          Ghost_builder.assert_
            (formula (asserted (fun argument -> Ghost_builder.Call (ghost_function, [ argument ]))))
            (Ghost_builder.generated origin))
        asserted
      @ [ statement ])
    code

let assert_before_return term code =
  let origin = Ghost_builder.find_returned_origin code in
  Ghost_builder.rewrite_first Ghost_builder.is_return
    (fun statement ->
      [
        Ghost_builder.assert_
          (Ghost_builder.formula code.body ~origin term)
          (Ghost_builder.generated origin);
        statement;
      ])
    code

let define_never_negative ~witness formula reason =
  Mir.Abstract
    { ensures = [ formula (is_at_least_zero Result) ]; witness = formula (Integer witness); reason }

let define_square formula _ =
  Mir.Defined (formula (Ghost_builder.Multiply (Parameter 0, Parameter 0)))

let value = Ghost_builder.Source "value"

let () =
  Harness.test
    "a ghost assigned before an if and again in one branch holds the branch's value where the \
     branch's condition holds" (fun () ->
      expect_proven ~name:"choose" assign_before_and_in_one_branch Fixtures.Ghost.chosen_by_a_flag);
  Harness.test
    "a ghost counter keeps the generated invariant that it equals the loop's index, and an \
     invariant off by one fails on entry with the generated check's description" (fun () ->
      expect_proven ~name:"count"
        (count_iterations ~invariant:(fun counter -> Compare (Equal, counter, Source "index")))
        Fixtures.Ghost.counted_loop;
      expect_one_failure ~name:"count"
        ~says:
          "This generated assertion may not hold. It is a loop invariant, which must hold on entry \
           to the loop."
        (count_iterations ~invariant:(fun counter ->
             Compare (Equal, counter, Add (Source "index", Integer 1))))
        Fixtures.Ghost.counted_loop);
  Harness.test
    "a ghost choice makes its condition hold of the ghost, and not its equality with the witness"
    (fun () ->
      expect_proven ~name:"identity"
        (choose_between_zero_and_ten ~witness:5
           ~asserted:
             [
               (fun chosen -> Compare (Less_equal, Integer 0, Ghost chosen));
               (fun chosen -> Compare (Less_equal, Ghost chosen, Integer 10));
             ])
        Fixtures.Ghost.identity;
      expect_one_failure ~name:"identity"
        (choose_between_zero_and_ten ~witness:5
           ~asserted:[ (fun chosen -> Compare (Equal, Ghost chosen, Integer 5)) ])
        Fixtures.Ghost.identity);
  Harness.test "a ghost choice whose witness fails its condition fails once, at the choice"
    (fun () ->
      expect_one_failure ~name:"identity" ~at:("value", 2)
        (choose_between_zero_and_ten ~witness:11 ~asserted:[])
        Fixtures.Ghost.identity);
  Harness.test "a defined ghost function is its definition" (fun () ->
      expect_proven ~name:"identity"
        (call_ghost_function ~definition:define_square
           ~asserted:[ (fun square -> Compare (Equal, square (Integer 3), Integer 9)) ])
        Fixtures.Ghost.identity);
  Harness.test
    "an abstract ghost function gives equal results for equal arguments and meets its ensures, and \
     nothing more" (fun () ->
      expect_proven ~name:"identity"
        (call_ghost_function
           ~definition:(define_never_negative ~witness:0)
           ~asserted:
             [
               (fun applied -> Compare (Equal, Subtract (applied value, applied value), Integer 0));
               (fun applied -> is_at_least_zero (applied value));
             ])
        Fixtures.Ghost.identity;
      expect_one_failure ~name:"identity"
        (call_ghost_function
           ~definition:(define_never_negative ~witness:0)
           ~asserted:[ (fun applied -> Compare (Equal, applied value, Integer 0)) ])
        Fixtures.Ghost.identity);
  Harness.test
    "an abstract ghost function whose witness fails its ensures fails once, for the witness"
    (fun () ->
      expect_one_failure ~name:"identity" ~at:("value", 2)
        (call_ghost_function ~definition:(define_never_negative ~witness:(-1)) ~asserted:[])
        Fixtures.Ghost.identity);
  Harness.test
    "a generated assertion that fails has its check's code and description, at its origin"
    (fun () ->
      expect_one_failure ~name:"identity" ~says:"This generated assertion may not hold."
        ~at:("value", 2)
        (assert_before_return (Compare (Greater, value, Integer 0)))
        Fixtures.Ghost.identity)

let render_rewritten ~name rewrite text =
  let packages = Support.setup [ ("app.main", text) ] in
  Database.For_testing.render_rewritten (Support.make_database packages) (find_key packages name)
    ~rewrite

let instrument_every_construct code =
  let code, chosen = Ghost_builder.declare_ghost code in
  let origin = Ghost_builder.find_returned_origin code in
  let formula = Ghost_builder.formula code.body ~origin in
  let code, square =
    Ghost_builder.define_ghost_function code
      (define_square
         (Ghost_builder.formula ~arity:1 code.body ~origin)
         (Ghost_builder.generated origin))
  in
  count_iterations ~invariant:(fun counter -> Compare (Equal, counter, Source "index")) code
  |> Ghost_builder.rewrite_first Ghost_builder.is_return (fun statement ->
      [
        Ghost_builder.choose chosen
          ~condition:(formula (is_at_least_zero (Ghost chosen)))
          ~witness:(formula (Integer 0)) (Ghost_builder.generated origin);
        Ghost_builder.assert_
          (formula (is_at_least_zero (Call (square, [ Ghost chosen ]))))
          (Ghost_builder.generated origin);
        statement;
      ])

let () =
  Harness.test "a program with ghost code generates the same C as without it" (fun () ->
      Harness.expect_string
        ~expected:(render_rewritten ~name:"count" Fun.id Fixtures.Ghost.counted_loop)
        (render_rewritten ~name:"count" instrument_every_construct Fixtures.Ghost.counted_loop))

let () =
  Harness.test "a ghost read before any assignment is its declared initial value" (fun () ->
      expect_proven ~name:"identity"
        (fun code ->
          let code, ghost = Ghost_builder.declare_ghost ~initial:7 code in
          assert_before_return (Compare (Equal, Ghost ghost, Integer 7)) code)
        Fixtures.Ghost.identity);
  Harness.test "two branches of a fork that each add one to a ghost add two" (fun () ->
      expect_proven ~name:"halves"
        (fun code ->
          let code, ghost = Ghost_builder.declare_ghost code in
          let origin = Ghost_builder.find_returned_origin code in
          let formula = Ghost_builder.formula code.body ~origin in
          Ghost_builder.rewrite_first Ghost_builder.is_fork
            (fun statement ->
              [
                Ghost_builder.append_to_branches
                  [ Ghost_builder.assign ghost (formula (Add (Ghost ghost, Integer 1))) ]
                  statement;
                Ghost_builder.assert_
                  (formula (Compare (Equal, Ghost ghost, Integer 2)))
                  (Ghost_builder.generated origin);
              ])
            code)
        Fixtures.Ghost.concurrent_lets);
  Harness.test
    "a generated assertion in a test is obliged, since running the test does not check it"
    (fun () ->
      expect_one_failure ~name:"adds two numbers"
        (fun code ->
          let origin = Ghost_builder.find_first_origin code in
          Ghost_builder.prepend
            [
              Ghost_builder.assert_
                (Ghost_builder.formula code.body ~origin (Compare (Equal, Integer 1, Integer 2)))
                (Ghost_builder.generated origin);
            ]
            code)
        Fixtures.Ghost.adding_test);
  Harness.test "a defined ghost function whose body calls a method is its definition" (fun () ->
      expect_proven ~name:"drain"
        (fun code ->
          let measure, parameter_types =
            Ghost_builder.lift_formula
              (Ghost_builder.find_measure
                 (Ghost_builder.find_statement Ghost_builder.is_while code))
              ~parameters:[ "items"; "index" ]
          in
          let code, measured =
            Ghost_builder.define_ghost_function ~parameter_types ~result_type:measure.type_ code
              (Defined measure)
          in
          assert_before_return
            (Compare (Greater, Call (measured, [ Source "items"; Integer 0 ]), Integer 2))
            code)
        Fixtures.Ghost.measured_loop)
