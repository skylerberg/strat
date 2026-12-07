let () =
  Harness.test "at most 200 diagnostics are shown, then a count" (fun () ->
      let make_diagnostic offset =
        Diagnostic.For_rendering.make ~code:(Lexer Semicolon)
          (Source.make_span offset (offset + 1))
          "x"
      in
      let shown = Description.select_shown (List.init 250 make_diagnostic) in
      if List.length shown <> Description.For_testing.limit + 1 then
        Harness.fail "%d shown" (List.length shown);
      match List.rev shown with
      | last :: _ when last.code = Too_many_diagnostics -> ()
      | _ -> Harness.fail "the last one counts the rest")

let semicolon_source = Source.create ~path:"test.truss" "let a = 1;\n"

let make_semicolon_diagnostic severity =
  let semicolon = Source.make_span 9 10 in
  Diagnostic.For_rendering.make ~severity ~code:(Lexer Semicolon)
    ~notes:[ (Source.make_span 0 3, "The statement starts here.") ]
    semicolon "A semicolon ends no statement."

let remove_escapes text =
  let buffer = Buffer.create (String.length text) in
  let rec scan index =
    if index < String.length text then
      if text.[index] = '\027' then scan (String.index_from text index 'm' + 1)
      else begin
        Buffer.add_char buffer text.[index];
        scan (index + 1)
      end
  in
  scan 0;
  Buffer.contents buffer

let has_line_ending_in_color text =
  let rec scan index ~is_open =
    if index >= String.length text then false
    else
      match text.[index] with
      | '\n' when is_open -> true
      | '\027' ->
          let stop = String.index_from text index 'm' in
          scan (stop + 1) ~is_open:(String.sub text index (stop + 1 - index) <> "\027[0m")
      | _ -> scan (index + 1) ~is_open
  in
  scan 0 ~is_open:false

let () =
  Harness.test "a diagnostic renders as its header, line, and notes, then a blank line" (fun () ->
      Harness.expect_string
        ~expected:
          (String.concat "\n"
             [
               "test.truss:1:10: error[lexer.semicolon]: A semicolon ends no statement.";
               "  | let a = 1;";
               "  |          ^";
               "  note: test.truss:1:1: The statement starts here.";
               "";
               "";
             ])
        (Diagnostic.render ~is_colored:false semicolon_source (make_semicolon_diagnostic Error)));
  Harness.test "a colored diagnostic is the plain one with escapes that close on every line"
    (fun () ->
      List.iter
        (fun (severity, painted_severity) ->
          let diagnostic = make_semicolon_diagnostic severity in
          let plain = Diagnostic.render ~is_colored:false semicolon_source diagnostic
          and colored = Diagnostic.render ~is_colored:true semicolon_source diagnostic in
          Harness.expect_string ~expected:plain (remove_escapes colored);
          if not (String.includes ~affix:painted_severity colored) then
            Harness.fail "expected %S in %S" painted_severity colored;
          if has_line_ending_in_color colored then
            Harness.fail "a line ends inside a colored span in %S" colored)
        [
          (Diagnostic.Error, "\027[0;1;31merror[lexer.semicolon]\027[0m");
          (Warning, "\027[0;1;33mwarning[lexer.semicolon]\027[0m");
        ])

let () =
  Harness.test "a JSON string escapes control characters as standard.json.quote does" (fun () ->
      Harness.expect_string ~expected:"\"a\\b\\f\\u0001\127\\\"\\\\\""
        (Diagnostic.encode_json_string "a\b\012\001\127\"\\"))
