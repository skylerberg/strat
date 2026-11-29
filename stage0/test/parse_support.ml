let read_document name = File_system.read (Harness.make_workspace_path name)
let make_source text = Source.create ~path:"test.truss" text

let list_unit_positions (positions : Syntax.file_positions) =
  List.concat_map
    (function
      | Syntax.Standalone unit_positions -> [ unit_positions ]
      | Container { header; methods } -> header :: methods)
    positions.definitions

let parse text =
  let parsed, diagnostics = Parser.parse_source (make_source text) in
  let diagnostics = List.map (Syntax_catalog.Syntax_diagnostic.render ~text) diagnostics in
  if
    diagnostics = []
    && List.exists
         (fun (unit_positions : Syntax.unit_positions) -> unit_positions.syntax_errors <> [])
         (list_unit_positions parsed.positions)
  then Harness.fail "a syntax error in %S has no diagnostic" text;
  (parsed, diagnostics)

let expect_no_diagnostics text diagnostics =
  List.iter
    (fun (diagnostic : Diagnostic.t) ->
      Harness.fail "unexpected %s at %d: %s in %S"
        (Diagnostic.Code.name diagnostic.code)
        diagnostic.span.start diagnostic.message text)
    diagnostics

let expect_definitions text expected =
  let parsed, diagnostics = parse text in
  expect_no_diagnostics text diagnostics;
  let actual = Syntax_print.show_definitions parsed.file.definitions in
  Harness.expect_strings ~expected actual

let expect_definition text expected = expect_definitions text [ expected ]

let parse_body text =
  let parsed, diagnostics = parse ("fn example() {\n" ^ text ^ "\n}") in
  match parsed.file.definitions with
  | [ { kind = Function { body; _ }; _ } ] -> (body.statements, diagnostics)
  | _ -> ([], diagnostics)

let expect_statements text expected =
  let statements, diagnostics = parse_body text in
  expect_no_diagnostics text diagnostics;
  let actual = List.map Syntax_print.show_statement statements in
  Harness.expect_strings ~expected actual

let expect_statement text expected = expect_statements text [ expected ]

let expect_error ?(occurrence = 1) text ~code ~at =
  Support.expect_diagnostic
    ~list_diagnostics:(fun text -> snd (parse text))
    ~at:(at, occurrence) text
    (Diagnostic.Code.name (Parser code))

let expect_body_error ?occurrence text ~code ~at =
  let wrap text = "fn example() {\n" ^ text ^ "\n}" in
  expect_error ?occurrence (wrap text) ~code ~at

let expect_codes expected diagnostics =
  Option.iter
    (fun expected -> Harness.expect_strings ~expected (Support.list_codes diagnostics))
    expected

let expect_recovered_definitions ?codes:expected_codes text expected =
  let parsed, diagnostics = parse text in
  expect_codes expected_codes diagnostics;
  Harness.expect_strings ~expected (Syntax_print.show_definitions parsed.file.definitions)

let expect_recovered_statements ?codes:expected_codes text expected =
  let statements, diagnostics = parse_body text in
  expect_codes expected_codes diagnostics;
  Harness.expect_strings ~expected (List.map Syntax_print.show_statement statements)
