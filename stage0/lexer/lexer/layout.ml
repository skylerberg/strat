type input =
  | Next of {
      kind : Token.kind;
      span : Source.span;
      first_line_break : Source.span option;
      blank_line : bool;
    }
  | End of {
      position : int;
      first_line_break : Source.span option;
      blank_line : bool;
      ends_unterminated : bool;
    }

type mode = File of { recovery : bool } | Interpolation

let make_token kind span =
  {
    Token.kind;
    span;
    line_break_before = false;
    blank_line_before = false;
    is_inserted_closer = false;
  }

let spell_opener bracket = Token.spell_punctuation (Open bracket)
let spell_closer bracket = Token.spell_punctuation (Close bracket)

let is_name_byte character =
  (character >= 'a' && character <= 'z')
  || (character >= 'A' && character <= 'Z')
  || (character >= '0' && character <= '9')
  || character = '_'

let read_word source offset =
  let text = Source.text source in
  let rec locate_word_end index =
    if index < String.length text && is_name_byte text.[index] then locate_word_end (index + 1)
    else index
  in
  let stop = locate_word_end offset in
  (String.sub text offset (stop - offset), stop)

let is_upper_letter character = character >= 'A' && character <= 'Z'
let is_lower_letter character = character >= 'a' && character <= 'z'

let skip_blanks text offset =
  Option.value ~default:(String.length text)
    (String.find_first_index (Fun.negate Char.Ascii.is_blank) ~start:offset text)

let is_transparent_proof_fn_at source offset =
  let word, stop = read_word source offset in
  word = "transparent"
  &&
  let text = Source.text source in
  let proof_start = skip_blanks text stop in
  proof_start > stop
  &&
  let proof_word, proof_stop = read_word source proof_start in
  proof_word = "proof"
  &&
  let fn_start = skip_blanks text proof_stop in
  fn_start > proof_stop && fst (read_word source fn_start) = "fn"

let starts_contextual_definition source offset =
  let word, stop = read_word source offset in
  let text = Source.text source in
  let next = skip_blanks text stop in
  next > stop
  && next < String.length text
  &&
  let following = text.[next] in
  match word with
  | "tuple" -> fst (read_word source next) = "type"
  | "transparent" -> is_transparent_proof_fn_at source offset
  | "type" | "trait" | "capability" -> is_upper_letter following
  | "impl" -> is_upper_letter following || is_lower_letter following || following = '<'
  | "test" -> following = '"' || following = '$'
  | "theorem" -> is_lower_letter following
  | "internal" -> (
      match fst (read_word source next) with
      | "fn" | "let" | "proof" | "transparent" | "type" | "tuple" | "trait" | "impl" | "capability"
      | "test" | "theorem" | "const" | "static" ->
          true
      | _ -> false)
  | _ -> false

let starts_definition source offset =
  Source.starts_line source offset
  &&
  match Token.find_word (fst (read_word source offset)) with
  | Some (Keyword keyword) -> List.mem keyword Token.definition_keywords
  | _ -> starts_contextual_definition source offset

let extract_indentation source offset =
  let text = Source.text source in
  let start = Source.compute_line_start source offset in
  let stop = skip_blanks text start in
  String.sub text start (stop - start)

let token_starts_definition source ~first_line_break (kind : Token.kind) offset =
  first_line_break <> None
  && extract_indentation source offset = ""
  &&
  match kind with
  | Keyword keyword -> List.mem keyword Token.definition_keywords
  | Lower _ -> starts_contextual_definition source offset
  | _ -> false

let compute_closer_position first_line_break position =
  match first_line_break with
  | Some (line_break : Source.span) -> line_break.start
  | None -> position

type opener = { bracket : Token.bracket; span : Source.span }

let index_bracket = function Token.Paren -> 0 | Square -> 1 | Curly -> 2

let run ~source ~diagnostics ~mode read_next_input =
  let output = Dynarray.create () in
  let stack : opener list ref = ref [] in
  let open_count = Array.make 3 0 in
  let previous = ref None in
  let open_at_end = ref false in
  let emit (token : Token.t) =
    Dynarray.add_last output token;
    previous := Some token.kind
  in
  let report ?(notes = []) at problem =
    Dynarray.add_last diagnostics { Syntax_catalog.Lexing.at; problem; notes }
  in
  let push bracket span =
    stack := { bracket; span } :: !stack;
    open_count.(index_bracket bracket) <- open_count.(index_bracket bracket) + 1
  in
  let pop closer =
    match !stack with
    | opener :: rest ->
        stack := rest;
        open_count.(index_bracket opener.bracket) <- open_count.(index_bracket opener.bracket) - 1;
        emit closer
    | [] -> ()
  in
  let insert_closer position =
    match !stack with
    | opener :: _ ->
        pop (make_token (Punctuation (Close opener.bracket)) (Source.make_zero_width position))
    | [] -> ()
  in
  let close_silently position =
    while !stack <> [] do
      insert_closer position
    done
  in
  let close_all ~position ~before =
    match !stack with
    | [] -> ()
    | innermost :: outer ->
        let notes =
          List.map
            (fun opener ->
              ( opener.span,
                Syntax_catalog.Lexing.Also_unclosed { opener = spell_opener opener.bracket } ))
            outer
        in
        report ~notes innermost.span
          (Unclosed_bracket { opener = spell_opener innermost.bracket; before = Some before });
        close_silently position
  in
  let close_bracket (current : Token.t) bracket =
    let span = current.span in
    if open_count.(index_bracket bracket) = 0 then
      report span
        (Unmatched_closer { closer = spell_closer bracket; opener = spell_opener bracket })
    else begin
      let rec close_unclosed () =
        match !stack with
        | opener :: _ when opener.bracket <> bracket ->
            report
              ~notes:
                [
                  ( span,
                    Closes_earlier { closer = spell_closer bracket; opener = spell_opener bracket }
                  );
                ]
              opener.span
              (Unclosed_bracket { opener = spell_opener opener.bracket; before = None });
            insert_closer span.start;
            close_unclosed ()
        | _ -> ()
      in
      close_unclosed ();
      pop current
    end
  in
  let finish ~position ~first_line_break ~blank_line ~ends_unterminated =
    if !stack <> [] then open_at_end := true;
    (match mode with
    | File _ when ends_unterminated ->
        close_silently (compute_closer_position first_line_break position)
    | Interpolation when ends_unterminated -> close_silently position
    | File _ ->
        close_all ~position:(compute_closer_position first_line_break position) ~before:End_of_file
    | Interpolation -> close_all ~position ~before:End_of_interpolation);
    (match (mode, !previous) with
    | File _, Some previous_kind when Token.can_end previous_kind ->
        emit
          (make_token Newline
             (match first_line_break with
             | Some span -> span
             | None -> Source.make_zero_width position))
    | _ -> ());
    emit
      {
        kind = End_of_file;
        span = Source.make_zero_width position;
        line_break_before = first_line_break <> None;
        blank_line_before = blank_line;
        is_inserted_closer = false;
      };
    Dynarray.to_array output
  in
  let rec loop () =
    match read_next_input ~has_open_curly:(open_count.(index_bracket Token.Curly) > 0) with
    | End { position; first_line_break; blank_line; ends_unterminated } ->
        finish ~position ~first_line_break ~blank_line ~ends_unterminated
    | Next { kind; span; first_line_break; blank_line } ->
        (match mode with
        | File { recovery = true }
          when !stack <> [] && token_starts_definition source ~first_line_break kind span.start ->
            close_all
              ~position:(compute_closer_position first_line_break span.start)
              ~before:Next_definition
        | _ -> ());
        let ignores_line_breaks =
          match !stack with { bracket = Paren | Square; _ } :: _ -> true | _ -> false
        in
        (match (first_line_break, !previous) with
        | Some line_break, Some previous_kind
          when (not ignores_line_breaks) && Token.can_end previous_kind && Token.can_begin kind ->
            emit (make_token Newline line_break)
        | _ -> ());
        let current =
          {
            Token.kind;
            span;
            line_break_before = first_line_break <> None;
            blank_line_before = blank_line;
            is_inserted_closer = false;
          }
        in
        (match kind with
        | Punctuation (Open bracket) ->
            push bracket span;
            emit current
        | Punctuation (Close bracket) -> close_bracket current bracket
        | _ -> emit current);
        loop ()
  in
  let tokens = loop () in
  (tokens, !open_at_end)

let lex_file ~source ~diagnostics ~recovery read_next_input =
  run ~source ~diagnostics ~mode:(File { recovery }) (fun ~has_open_curly:_ -> read_next_input ())

let lex_interpolation ~source ~diagnostics read_next_input =
  fst (run ~source ~diagnostics ~mode:Interpolation read_next_input)
