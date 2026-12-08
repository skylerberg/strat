let () =
  Codegen_support.test "an implication evaluates its right operand only where its left holds"
    (fun () ->
      Codegen_support.expect_output Fixtures.Lowering.implication_guarding_an_index
        "test 0 passed\n");
  Codegen_support.test "an index of a list out of bounds is reported where the index is written"
    (fun () ->
      Codegen_support.expect_output Fixtures.Lowering.grid_cell_index_out_of_bounds
        "test 0 panicked\nmessage 47\nindex out of bounds\n  at example/main.truss:4:3\n");
  Codegen_support.test "an index of a map by a missing key panics out of bounds" (fun () ->
      Codegen_support.expect_output Fixtures.Lowering.map_index_by_a_missing_key
        "test 0 panicked\nmessage 54\nindex out of bounds\n  at standard/map/map.truss:1215:9\n");
  Codegen_support.test
    "a check on the first line of an indented method reports its column in the file" (fun () ->
      Codegen_support.expect_output Fixtures.Lowering.panic_on_the_first_line_of_a_method_in_an_impl
        "test 0 panicked\nmessage 48\narithmetic overflow\n  at example/main.truss:8:28\n");
  Codegen_support.test
    "a column after a letter of two bytes counts Unicode scalar values, as a diagnostic's does"
    (fun () ->
      Codegen_support.expect_output Fixtures.Lowering.index_past_the_end_after_an_accented_letter
        "test 0 panicked\nmessage 48\nindex out of bounds\n  at example/main.truss:3:29\n")

let () =
  Codegen_support.test
    "a call of a mut-returning method that never returns compiles, and the code after it is \
     unreachable" (fun () ->
      Codegen_support.expect_output Fixtures.Lowering.call_of_a_lending_method_that_never_lends
        "test 0 panicked\n\
         message 108\n\
         no cell\n\
        \  at example/main.truss:6:3\n\
        \  called at example/main.truss:12:7\n\
        \  called at example/main.truss:17:10\n")

let expect_fold name ~folded ~run source =
  Codegen_support.test name (fun () ->
      let database, backend =
        Codegen_support.load
          ~roots:
            (List.map
               (fun name ->
                 Lowered.Item.make_constant (Top { module_ = Codegen_support.example; name }))
               (folded @ run))
          source
      in
      let is_folded name =
        Backend.For_testing.is_folded backend (Top { module_ = Codegen_support.example; name })
      in
      List.iter
        (fun name ->
          if not (is_folded name) then Codegen_support.fail "%s is run, and should fold" name)
        folded;
      List.iter
        (fun name -> if is_folded name then Codegen_support.fail "%s folds, and should be run" name)
        run;
      Codegen_support.expect_string ~expected:"test 0 passed\n"
        (Codegen_support.run_example_tests database backend))

let () =
  expect_fold "constants fold from their MIR, except a set, which is built by running"
    ~folded:[ "small"; "flag"; "names"; "rows"; "corner"; "primes" ]
    ~run:[ "colors" ] Fixtures.Lowering.folded_constants_and_a_set;
  expect_fold "a chain of ten constants, each naming the one before, folds" ~folded:[ "tenth" ]
    ~run:[] Fixtures.Lowering.chain_of_ten_constants

let () =
  expect_fold "a constant computed by a call folds where its code does, and is run otherwise"
    ~folded:[ "nine" ]
    ~run:[ "squares"; "last"; "word"; "report" ]
    Fixtures.Lowering.constants_computed_by_calls;
  expect_fold "a constant keeps the capacity of its lists, whether it folds or is run"
    ~folded:[ "folded"; "literal" ] ~run:[ "roomy" ]
    Fixtures.Lowering.constants_keeping_their_capacity;
  Codegen_support.test
    "a test that reaches a constant whose evaluation reaches a todo is incomplete, and the others \
     run" (fun () ->
      Codegen_support.expect_outcomes Fixtures.Lowering.tests_reading_an_unfinished_constant
        [
          ( "reads an unfinished constant",
            Incomplete,
            Some "Evaluating `example.table` stopped: todo reached\n  at example/main.truss:2:3" );
          ("reads a finished constant", Passed, None);
        ]);
  Codegen_support.test
    "a constant set, and a constant read from it, are computed when the program starts, under any \
     seed" (fun () ->
      List.iter
        (fun seed ->
          Unix.putenv "TRUSS_SEED" seed;
          Codegen_support.expect_output Fixtures.Lowering.constant_set_and_a_constant_read_from_it
            "test 0 passed\n")
        [ "1,2,3"; "4,5,6" ]);
  Codegen_support.test "a constant whose evaluation uses too much CPU time cannot be built"
    (fun () ->
      let database, _ = Codegen_support.load Fixtures.Lowering.constant_computed_by_a_long_loop in
      match
        Backend.run_tests
          (Codegen_support.make_backend ~evaluation_cpu_time_limit_ms:5 database)
          ~time_limit_ms:2000
          (Codegen_support.list_tests database)
      with
      | Error failure ->
          Codegen_support.expect_string
            ~expected:"Evaluating `example.spun` stopped: it used more than 5 ms of CPU time"
            (Codegen_support.describe_failure failure)
      | Ok _ -> Codegen_support.fail "the tests ran")

let make_example_code name : Lowered.Item.t =
  Code
    {
      path = Top { module_ = Codegen_support.example; name };
      instantiation = Ground.no_instantiation;
      assumed = [];
    }

let () =
  Codegen_support.test
    "a caller of a mut-returning method receives a pointer, with no extra wrapper or zeroed \
     declaration" (fun () ->
      let read = make_example_code "read" in
      let _, backend =
        Codegen_support.load ~roots:[ read ]
          Fixtures.Lowering.call_of_a_lending_method_that_never_lends
      in
      let c = Emit_c.For_testing.render_c (Backend.For_testing.compile_fragment backend read) in
      if String.includes ~affix:"truss_lend" c then Codegen_support.fail "a lend record in:\n%s" c;
      if String.includes ~affix:"= {0};" c then
        Codegen_support.fail "a zeroed declaration in:\n%s" c)

let make_example_constant name =
  Lowered.Item.make_constant (Top { module_ = Codegen_support.example; name })

let make_example_default ~owner name =
  Lowered.Item.make_constant
    (Default
       { owner = Top { module_ = Codegen_support.example; name = owner }; variant = None; name })

let load_reader source ~reader ~constant =
  let reader = make_example_code reader in
  let _, backend = Codegen_support.load ~roots:[ reader; constant ] source in
  (backend, Backend.For_testing.render_unit backend reader)

let expect_no_read unit_text constant =
  let symbol = Emit_c.make_symbol constant in
  if String.includes ~affix:symbol unit_text then
    Codegen_support.fail "a read of %s in:\n%s" symbol unit_text

let expect_value unit_text value =
  if not (String.includes ~affix:value unit_text) then
    Codegen_support.fail "no %s in:\n%s" value unit_text

let () =
  Codegen_support.test "a left-out argument passes its default's value, not a read of its global"
    (fun () ->
      let default = make_example_default ~owner:"letter" "uppercase" in
      let _, unit_text =
        load_reader Fixtures.Lowering.call_leaving_out_an_argument ~reader:"lowercase_letter"
          ~constant:default
      in
      expect_no_read unit_text default;
      expect_value unit_text "((uint8_t)0)");
  Codegen_support.test
    "a read of a constant whose interface records its value is that value, not a load of its global"
    (fun () ->
      let half_base = make_example_constant "half_base" in
      let _, unit_text =
        load_reader Fixtures.Lowering.read_of_an_integer_constant ~reader:"high_half"
          ~constant:half_base
      in
      expect_no_read unit_text half_base;
      expect_value unit_text "4294967296ULL")

let find_declaration unit_text constant =
  let suffix = " " ^ Emit_c.make_symbol constant ^ ";" in
  match
    List.find_opt
      (fun line -> String.starts_with ~prefix:"extern " line && String.ends_with ~suffix line)
      (String.split_on_char '\n' unit_text)
  with
  | Some declaration -> declaration
  | None ->
      Codegen_support.fail "no declaration of %s in:\n%s" (Emit_c.make_symbol constant) unit_text

let expect_qualified name source ~reader ~constant ~is_read_only =
  Codegen_support.test name (fun () ->
      let backend, unit_text = load_reader source ~reader ~constant in
      let definition =
        Emit_c.For_testing.render_c (Backend.For_testing.compile_fragment backend constant)
      in
      let declaration = find_declaration unit_text constant in
      if String.starts_with ~prefix:"const " definition <> is_read_only then
        Codegen_support.fail "the definition is %s" definition;
      if String.starts_with ~prefix:"extern const " declaration <> is_read_only then
        Codegen_support.fail "the declaration is %s" declaration)

let () =
  expect_qualified "a folded list is const where it is defined and where it is read"
    Fixtures.Lowering.read_of_a_folded_list ~reader:"prime_count"
    ~constant:(make_example_constant "primes") ~is_read_only:true;
  expect_qualified
    "a constant computed at the start is writable where it is defined and where it is read"
    Fixtures.Lowering.read_of_a_constant_computed_at_the_start ~reader:"prime_count"
    ~constant:(make_example_constant "primes") ~is_read_only:false;
  expect_qualified
    "a constant that is run is writable where it is read, as where it is defined, since its reader \
     is lowered before it is run"
    Fixtures.Lowering.read_of_a_constant_that_is_run ~reader:"square_count"
    ~constant:(make_example_constant "squares") ~is_read_only:false;
  expect_qualified
    "a constant folded through a call is read through its const global, not copied, so an edit to \
     the callee leaves no stale copy"
    Fixtures.Lowering.read_of_a_constant_folded_through_a_call ~reader:"read_limit"
    ~constant:(make_example_constant "limit") ~is_read_only:true;
  expect_qualified
    "a default that reads a constant is read through its const global, not copied, so an edit to \
     the constant leaves no stale copy"
    Fixtures.Lowering.call_leaving_out_a_default_that_reads_a_constant ~reader:"first_letter"
    ~constant:(make_example_default ~owner:"letter" "code")
    ~is_read_only:true

let () =
  Codegen_support.test
    "a constant whose value a reader copies is still reached, so a proof hole in it is reported"
    (fun () ->
      let database, _ = Codegen_support.load Fixtures.Lowering.main_copying_a_constant in
      match Database.find_lowered_lookups database [ Codegen_support.example.package ] with
      | Error message -> Codegen_support.fail "%s" message
      | Ok lookups ->
          let limit : Path.t = Top { module_ = Codegen_support.example; name = "limit" } in
          if
            not
              (List.exists (Path.equal limit)
                 (Backend.list_reached_definitions lookups Codegen_support.example_main))
          then Codegen_support.fail "%s is not reached from main" (Path.show limit))
