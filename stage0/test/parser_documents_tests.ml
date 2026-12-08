let () =
  Harness.test "SPECIFICATION.md's table of words that are not reserved lists the parser's"
    (fun () ->
      let rec skip_to_table = function
        | [] -> []
        | line :: rest ->
            if String.starts_with ~prefix:"| Words |" line then take_rows rest
            else skip_to_table rest
      and take_rows = function
        | line :: rest when String.starts_with ~prefix:"|" line -> line :: take_rows rest
        | _ -> []
      in
      let rows =
        skip_to_table (String.split_on_char '\n' (Parse_support.read_document "SPECIFICATION.md"))
      in
      let missing =
        List.filter
          (fun word ->
            not (List.exists (fun row -> String.includes ~affix:("`" ^ word ^ "`") row) rows))
          Parser.For_testing.contextual_keywords
      in
      if missing <> [] then Harness.fail "not listed: %s" (String.concat ", " missing));
  Harness.test "Menhir resolves the grammar's thirteen known conflicts by precedence, and no other"
    (fun () ->
      let known_conflicts = 13 in
      if Reference_parser.conflicts_resolved_by_precedence <> known_conflicts then
        Harness.fail
          "Menhir resolves %d conflicts by precedence, not %d. State how each new conflict \
           resolves as a rule of SPECIFICATION.md, and update this count."
          Reference_parser.conflicts_resolved_by_precedence known_conflicts)

let markdown_files = Harness.list_markdown_documents ()

let parse_snippet text =
  let source = Parse_support.make_source text in
  let tokens, lexer_diagnostics = Lexer.lex source in
  let items, parser_diagnostics = Reference_parser.Snippet.parse tokens in
  ( tokens,
    items,
    List.map (Syntax_catalog.Lexing_description.render ~text) lexer_diagnostics
    @ List.map (Syntax_catalog.Parsing_description.render ~text) parser_diagnostics )

let describe_rejection source (span : Source.span) =
  let line, column = Source.compute_position source span.start in
  Printf.sprintf "%S at line %d, column %d"
    (String.sub (Source.text source) span.start (span.stop - span.start))
    line column

let () =
  List.iter
    (fun name ->
      List.iteri
        (fun index text ->
          Harness.test
            (Printf.sprintf "%s block %d parses cleanly, and the grammar accepts it" name (index + 1))
            (fun () ->
              let tokens, items, diagnostics = parse_snippet text in
              Parse_support.expect_no_diagnostics text diagnostics;
              List.iter
                (fun (item : Reference_parser.Snippet.item) ->
                  let slice =
                    Array.to_list (Array.sub tokens item.first (item.stop - item.first))
                  in
                  match
                    Reference_parser.find_rejection
                      (Reference_parser.Snippet.select_entry item.kind)
                      slice
                  with
                  | None -> ()
                  | Some span ->
                      Harness.fail "the grammar rejects %s in %S"
                        (describe_rejection (Parse_support.make_source text) span)
                        text)
                items))
        (Documents.list_truss_blocks (Parse_support.read_document name)))
    markdown_files

let () =
  List.iter
    (fun ((file : Path.file), text) ->
      let path = Path.show_file file in
      Harness.test ("the grammar accepts " ^ path) (fun () ->
          let source = Source.create ~path text in
          let tokens, _ = Lexer.lex source in
          match
            Reference_parser.find_rejection Reference_parser.parse_file (Array.to_list tokens)
          with
          | None -> ()
          | Some span -> Harness.fail "the grammar rejects %s" (describe_rejection source span)))
    (Standard_library.files @ Standard_tests.files)

let () =
  Harness.test "a signature without a body in an example is checked" (fun () ->
      let _, _, diagnostics = parse_snippet "fn f(x: Int64)\n  requires x & 1 < 2" in
      if Support.list_codes diagnostics <> [ "parser.needs_parentheses" ] then
        Harness.fail "got [%s]" (String.concat "; " (Support.list_codes diagnostics)))

let rejected_by_both =
  [
    ("`&` mixed with `==`", "fn f() { a & b == c }\n", "parser.needs_parentheses");
    ("`&&` mixed with `||`", "fn f() { a && b || c }\n", "parser.needs_parentheses");
    ("a range without an end outside brackets", "fn f() { x = 0.. }\n", "parser.open_range");
    ("a sum type without variants", "type T = | \n", "parser.unexpected_token");
    ("a `use` after a definition", "fn f() {}\nuse a\n", "parser.use_after_definition");
    ("`opaque` on a function", "public opaque fn f() {}\n", "parser.misplaced_opaque");
    ("visibility on an `impl`", "public impl A for B {}\n", "parser.misplaced_visibility");
    ("a tuple type with one field", "tuple type T(a: A)\n", "parser.misplaced_tuple");
    ( "a word other than `tuple` before `type`",
      "pair type T(a: A, b: B)\n",
      "parser.misplaced_tuple" );
    ("`self` in a function that is not a method", "fn f(self) {}\n", "parser.misplaced_self");
    ("`self` after another parameter", "fn T.f(a: A, self) {}\n", "parser.misplaced_self");
    ("`self` in a capability's method", "capability C {\n  fn f(self)\n}\n", "parser.misplaced_self");
    ("`lends` without `mut`", "fn T.f(self) lends T { todo }\n", "parser.lends_without_mut");
    ("a misspelled resource in a `cost` clause", "fn f() cost tme O(1) {}\n", "parser.cost_word");
    ( "`potential` in a function's `cost`",
      "fn f() cost potential 1 {}\n",
      "parser.misplaced_potential" );
    ( "`amortized` on an exact bound",
      "fn f() cost amortized time <= 1 {}\n",
      "parser.amortized_bound" );
    ( "`expected` on a bound on calls",
      "fn f() cost expected calls(g) O(1) {}\n",
      "parser.expected_bound" );
    ( "`amortized` in a loop's `cost`",
      "fn f() {\n  while true cost amortized time O(1) {}\n}\n",
      "parser.loop_cost_bound" );
    ( "a bound in a function type that is not an integer literal",
      "fn f(g: (fn() cost time O(n))) {}\n",
      "parser.function_type_cost_bound" );
    ( "`requires` on a function type that is not a parameter's type",
      "let g: (fn(x: Int64) requires x > 0) = todo\n",
      "parser.misplaced_callback_contract" );
    ( "a function type as an `impl`'s trait argument",
      "impl A[fn()] for B {}\n",
      "parser.misplaced_function_type" );
    ( "an associated type as an `impl`'s trait argument",
      "impl A[T.Item] for B {}\n",
      "parser.misplaced_associated_type" );
    ( "a constraint on an `impl`'s trait",
      "impl A[Item = B] for C {}\n",
      "parser.misplaced_constraint" );
    ( "`return` as an `unless` condition",
      "fn f()\n  uses Panic unless return\n{}\n",
      "parser.needs_parentheses" );
    ( "a value in a `when` condition",
      "fn f() requires true when n > 0 {}\n",
      "parser.misplaced_condition" );
    ("an interpolation in a test's name", "test \"a ${b}\" {}\n", "parser.interpolation_not_allowed");
    ( "an interpolation in a string pattern",
      "fn f() {\n  match x {\n    \"${a}\" => 1\n  }\n}\n",
      "parser.interpolation_not_allowed" );
    ( "an interpolation that is not an expression",
      "fn f() { \"${a b}\" }\n",
      "parser.unexpected_token" );
    ("a tagged string after a call", "fn f() { g().Sql\"x\" }\n", "parser.unexpected_token");
    ( "`..` before another field of a pattern",
      "fn f() { let A(.., b) = x }\n",
      "parser.unexpected_token" );
  ]

let () =
  List.iter
    (fun (construct, text, code) ->
      Harness.test
        (Printf.sprintf "the grammar rejects %s, which the parser reports as %s" construct code)
        (fun () ->
          let _, diagnostics = Parse_support.parse text in
          if Support.list_codes diagnostics <> [ code ] then
            Harness.fail "the parser reports [%s] for %S"
              (String.concat "; " (Support.list_codes diagnostics))
              text;
          let tokens, _ = Lexer.lex (Parse_support.make_source text) in
          if Reference_parser.accepts Reference_parser.parse_file (Array.to_list tokens) then
            Harness.fail "the grammar accepts %S" text))
    rejected_by_both
