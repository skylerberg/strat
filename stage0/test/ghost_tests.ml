open Ghost_builder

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

let rewrite_and_lint name rewrite code =
  let rewritten = rewrite code in
  Mir_lint.check_tree name rewritten;
  rewritten

let prove_rewritten ~name rewrite text =
  let packages = Support.setup [ ("app.main", text) ] in
  Database.For_testing.prove_rewritten (Support.make_database packages) (find_key packages name)
    ~rewrite:(rewrite_and_lint name rewrite) Support.solver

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

let is_at_least_zero term = Compare (Greater_equal, term, Integer 0)

let assign_before_and_in_one_branch code =
  let code, chosen = declare_ghost code in
  let origin = find_returned_origin code in
  let formula = formula code.body ~origin in
  let set value = assign chosen (formula (Integer value)) in
  let holds value = Compare (Equal, Ghost chosen, Integer value) in
  code
  |> rewrite_first is_conditional (fun statement -> [ set 10; append_to_then [ set 20 ] statement ])
  |> rewrite_first is_return (fun statement ->
      [
        assert_
          (formula
             (And (Implies (Source "flag", holds 20), Implies (Not (Source "flag"), holds 10))))
          (generated origin);
        statement;
      ])

let count_iterations ~invariant code =
  let code, counter = declare_ghost code in
  let origin = (find_statement is_while code).origin in
  let formula = formula code.body ~origin in
  rewrite_first is_while
    (fun statement ->
      [
        assign counter (formula (Integer 0));
        statement
        |> append_to_loop_body [ assign counter (formula (Add (Ghost counter, Integer 1))) ]
        |> add_loop_clause
             (Invariant { clause = formula (invariant (Ghost counter)); reason = generated origin });
      ])
    code

let choose_between_zero_and_ten ~witness ~asserted code =
  let code, chosen = declare_ghost code in
  let origin = find_returned_origin code in
  let formula = formula code.body ~origin in
  let condition =
    formula
      (And
         ( Compare (Less_equal, Integer 0, Ghost chosen),
           Compare (Less_equal, Ghost chosen, Integer 10) ))
  in
  rewrite_first is_return
    (fun statement ->
      choose chosen ~condition ~witness:(formula (Integer witness)) (generated origin)
      :: List.map (fun asserted -> assert_ (formula (asserted chosen)) (generated origin)) asserted
      @ [ statement ])
    code

let call_ghost_function ~definition ~asserted code =
  let origin = find_returned_origin code in
  let formula = formula code.body ~origin in
  let code, ghost_function = define_ghost_function code (definition formula (generated origin)) in
  rewrite_first is_return
    (fun statement ->
      List.map
        (fun asserted ->
          assert_
            (formula (asserted (fun argument -> Call (ghost_function, [ argument ]))))
            (generated origin))
        asserted
      @ [ statement ])
    code

let assert_before_return term code =
  let origin = find_returned_origin code in
  rewrite_first is_return
    (fun statement -> [ assert_ (formula code.body ~origin term) (generated origin); statement ])
    code

let define_never_negative ~witness formula reason =
  Mir.Abstract
    { ensures = [ formula (is_at_least_zero Result) ]; witness = formula (Integer witness); reason }

let define_square formula _ = Mir.Defined (formula (Multiply (Parameter 0, Parameter 0)))
let value = Source "value"

let () =
  Harness.test
    "a ghost local assigned before an if and again in one branch holds the branch's value where \
     the branch's condition holds" (fun () ->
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
    ~rewrite:(rewrite_and_lint name rewrite)

let instrument_every_construct code =
  let code, chosen = declare_ghost code in
  let origin = find_returned_origin code in
  let formula = formula code.body ~origin in
  let code, square = define_ghost_function code (define_square formula (generated origin)) in
  count_iterations ~invariant:(fun counter -> Compare (Equal, counter, Source "index")) code
  |> rewrite_first is_return (fun statement ->
      [
        choose chosen
          ~condition:(formula (is_at_least_zero (Ghost chosen)))
          ~witness:(formula (Integer 0)) (generated origin);
        assert_ (formula (is_at_least_zero (Call (square, [ Ghost chosen ])))) (generated origin);
        statement;
      ])

let () =
  Harness.test "a program with ghost code generates the same C as without it" (fun () ->
      Harness.expect_string
        ~expected:(render_rewritten ~name:"count" Fun.id Fixtures.Ghost.counted_loop)
        (render_rewritten ~name:"count" instrument_every_construct Fixtures.Ghost.counted_loop))

let expect_lint_problems ~name rewrite text =
  let packages = Support.setup [ ("app.main", text) ] in
  let parts = Database.For_testing.make_mir_lookups (Support.make_database packages) in
  match Mir.find_code (parts.read_body_part (find_key packages name)) with
  | Some code ->
      let rewritten, expected = rewrite code in
      Harness.expect_strings
        ~expected:(List.map Mir_lint.show_ghost_problem expected)
        (List.map Mir_lint.show_ghost_problem (Mir_lint.list_ghost_problems rewritten))
  | None -> failwith (name ^ " has no MIR")

let () =
  Harness.test "the ghost lint rejects ghost code that writes a local of the program" (fun () ->
      expect_lint_problems ~name:"choose"
        (fun code ->
          let local = find_source_local code.body "chosen" in
          let origin = find_returned_origin code in
          ( rewrite_first is_return
              (fun statement ->
                [
                  assign { local; number = local } (formula code.body ~origin (Integer 1));
                  statement;
                ])
              code,
            [ Mir_lint.Ghost_writes_real_local { local } ] ))
        Fixtures.Ghost.chosen_by_a_flag);
  Harness.test "the ghost lint rejects code that runs and reads a ghost local" (fun () ->
      expect_lint_problems ~name:"choose"
        (fun code ->
          let code, ghost = declare_ghost code in
          let origin = find_returned_origin code in
          let echoed : Mir.statement =
            {
              kind =
                Basic
                  (Echo
                     (Use
                        {
                          place = { root = Local ghost.local; projections = [] };
                          type_ = Types.Integer;
                          origin;
                        }));
              origin;
            }
          in
          ( rewrite_first is_return
              (fun statement ->
                [ assign ghost (formula code.body ~origin (Integer 1)); echoed; statement ])
              code,
            [ Mir_lint.Real_code_names_ghost { local = ghost.local } ] ))
        Fixtures.Ghost.chosen_by_a_flag);
  Harness.test "the ghost lint rejects a formula that reads a ghost local a path leaves unassigned"
    (fun () ->
      expect_lint_problems ~name:"choose"
        (fun code ->
          let code, chosen = declare_ghost code in
          let origin = find_returned_origin code in
          let formula = formula code.body ~origin in
          ( code
            |> rewrite_first is_conditional (fun statement ->
                [ append_to_then [ assign chosen (formula (Integer 1)) ] statement ])
            |> rewrite_first is_return (fun statement ->
                [
                  assert_ (formula (Compare (Equal, Ghost chosen, Integer 1))) (generated origin);
                  statement;
                ]),
            [ Mir_lint.Reads_unassigned_ghost { ghost = chosen.number } ] ))
        Fixtures.Ghost.chosen_by_a_flag);
  Harness.test "the ghost lint rejects two concurrent branches that assign one ghost local"
    (fun () ->
      expect_lint_problems ~name:"halves"
        (fun code ->
          let code, ghost = declare_ghost code in
          let origin = find_returned_origin code in
          ( rewrite_first is_fork
              (fun statement ->
                [
                  append_to_branches
                    [ assign ghost (formula code.body ~origin (Integer 1)) ]
                    statement;
                ])
              code,
            [ Mir_lint.Ghost_data_race { ghost = ghost.number } ] ))
        Fixtures.Ghost.concurrent_lets);
  Harness.test "the ghost lint rejects two parallel branches that assign one ghost local" (fun () ->
      expect_lint_problems ~name:"halves"
        (fun code ->
          let code, ghost = declare_ghost code in
          let origin = find_returned_origin code in
          ( rewrite_first is_fork
              (fun statement ->
                [
                  append_to_branches
                    [ assign ghost (formula code.body ~origin (Integer 1)) ]
                    statement;
                ])
              code,
            [ Mir_lint.Ghost_data_race { ghost = ghost.number } ] ))
        Fixtures.Ghost.parallel_lets);
  Harness.test
    "the ghost lint rejects a branch that reads a ghost local that another branch assigns"
    (fun () ->
      expect_lint_problems ~name:"halves"
        (fun code ->
          let code, ghost = declare_ghost code in
          let origin = find_returned_origin code in
          let formula = formula code.body ~origin in
          ( rewrite_first is_fork
              (fun statement ->
                [
                  assign ghost (formula (Integer 0));
                  statement
                  |> append_to_branch 0 [ assign ghost (formula (Integer 1)) ]
                  |> append_to_branch 1
                       [ assert_ (formula (is_at_least_zero (Ghost ghost))) (generated origin) ];
                ])
              code,
            [ Mir_lint.Ghost_data_race { ghost = ghost.number } ] ))
        Fixtures.Ghost.parallel_lets);
  Harness.test "the ghost lint rejects two locals that declare one ghost number" (fun () ->
      expect_lint_problems ~name:"identity"
        (fun code ->
          let code, first = declare_ghost code in
          let code, _ = declare_ghost ~number:first.number code in
          (code, [ Mir_lint.Duplicate_ghost_number { ghost = first.number } ]))
        Fixtures.Ghost.identity);
  Harness.test
    "a generated assertion in a test is obliged, since running the test does not check it"
    (fun () ->
      expect_one_failure ~name:"adds two numbers"
        (fun code ->
          let origin = find_first_origin code in
          prepend
            [
              assert_
                (formula code.body ~origin (Compare (Equal, Integer 1, Integer 2)))
                (generated origin);
            ]
            code)
        Fixtures.Ghost.adding_test);
  Harness.test "a defined ghost function whose body calls a method is its definition" (fun () ->
      expect_proven ~name:"drain"
        (fun code ->
          let measure, parameter_types =
            lift_formula
              (find_measure (find_statement is_while code))
              ~parameters:[ "items"; "index" ]
          in
          let code, measured =
            define_ghost_function ~parameter_types ~result_type:measure.type_ code (Defined measure)
          in
          assert_before_return
            (Compare (Greater, Call (measured, [ Source "items"; Integer 0 ]), Integer 2))
            code)
        Fixtures.Ghost.measured_loop);
  Harness.test "the ghost lint rejects a ghost function that calls itself" (fun () ->
      expect_lint_problems ~name:"identity"
        (fun code ->
          let origin = find_returned_origin code in
          let code, recursive =
            define_ghost_function code
              (Defined (formula code.body ~origin (Call (0, [ Parameter 0 ]))))
          in
          (code, [ Mir_lint.Recursive_ghost_function { function_ = recursive } ]))
        Fixtures.Ghost.identity)
