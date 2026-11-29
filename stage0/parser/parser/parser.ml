type piece = Split.piece = { first : int; stop : int }
type parsed = { file : Syntax.file; positions : Syntax.file_positions }

let split = Split.split_pieces
let is_use (tokens : Token.t array) piece = tokens.(piece.first).kind = Keyword Use

let sort_by_start diagnostics =
  List.stable_sort
    (fun (left : Syntax_catalog.Parsing.t) (right : Syntax_catalog.Parsing.t) ->
      compare left.at.start right.at.start)
    diagnostics

let parse_piece (tokens : Token.t array) piece parse =
  let diagnostics = Dynarray.create () in
  let base = tokens.(piece.first).span.start in
  let stop = tokens.(piece.stop - 1).span.stop in
  let cursor = Cursor.create ~diagnostics ~base tokens ~first:piece.first ~stop:piece.stop in
  let value = parse cursor in
  ((value, Cursor.collect_positions cursor ~stop), sort_by_start (Dynarray.to_list diagnostics))

let overlaps (tokens : Token.t array) piece (span : Source.span) =
  let start = tokens.(piece.first).span.start and stop = tokens.(piece.stop - 1).span.stop in
  if span.start = span.stop then start <= span.start && span.start <= stop
  else span.start < stop && start < span.stop

let attach_lexer_errors tokens ~lexer_diagnostics ~nested piece (unit : Syntax.unit_positions) :
    Syntax.unit_positions =
  let errors =
    List.filter
      (fun (span : Source.span) ->
        overlaps tokens piece span
        && not (List.exists (fun inner -> overlaps tokens inner span) nested))
      (List.map (fun (diagnostic : Syntax_catalog.Lexing.t) -> diagnostic.at) lexer_diagnostics)
  in
  match errors with
  | [] -> unit
  | _ ->
      let syntax_errors =
        List.map
          (fun (span : Source.span) ->
            Source.Definition_span.of_file ~base:unit.base
              (Source.make_span (max span.start unit.base) (min span.stop unit.stop)))
          errors
      in
      { unit with syntax_errors = List.sort_uniq compare (syntax_errors @ unit.syntax_errors) }

let check_parsed_definition cursor (parsed : Parse_definition.parsed_definition) =
  (match parsed with
  | Standalone_definition definition ->
      Precedence.check_definition cursor definition;
      Check.check_definition cursor definition
  | Trait_definition { header; _ } ->
      Precedence.check_trait_header cursor header;
      Check.check_trait_header cursor header
  | Impl_definition { header; _ } ->
      Precedence.check_impl_header cursor header;
      Check.check_impl_header cursor header
  | Capability_definition _ -> ());
  parsed

let parse_method_pieces tokens ~lexer_diagnostics ~parse ~check pieces =
  List.map
    (fun piece ->
      let (method_, positions), diagnostics =
        parse_piece tokens piece (fun cursor ->
            let method_ = parse cursor in
            check cursor method_;
            method_)
      in
      ( (method_, attach_lexer_errors tokens ~lexer_diagnostics ~nested:[] piece positions),
        diagnostics ))
    pieces

let parse_definition tokens ~lexer_diagnostics piece :
    (Syntax.definition * Syntax.definition_positions) * Syntax_catalog.Parsing.t list =
  let (parsed, positions), diagnostics =
    parse_piece tokens piece (fun cursor ->
        check_parsed_definition cursor (Parse_definition.parse_definition cursor))
  in
  match parsed with
  | Standalone_definition definition ->
      let positions = attach_lexer_errors tokens ~lexer_diagnostics ~nested:[] piece positions in
      ((definition, Standalone positions), diagnostics)
  | Trait_definition { visibility; header; id; method_pieces } ->
      let header_positions =
        attach_lexer_errors tokens ~lexer_diagnostics ~nested:method_pieces piece positions
      in
      let method_results =
        parse_method_pieces tokens ~lexer_diagnostics ~parse:Parse_definition.parse_trait_method
          ~check:(fun cursor method_ ->
            Precedence.check_trait_method cursor method_;
            Check.check_trait_method cursor method_)
          method_pieces
      in
      let methods = List.map (fun ((method_, _), _) -> method_) method_results in
      let method_positions = List.map (fun ((_, positions), _) -> positions) method_results in
      let definition : Syntax.definition = { visibility; kind = Trait { header; methods }; id } in
      ( (definition, Container { header = header_positions; methods = method_positions }),
        diagnostics @ List.concat_map snd method_results )
  | Impl_definition { visibility; header; id; method_pieces } ->
      let header_positions =
        attach_lexer_errors tokens ~lexer_diagnostics ~nested:method_pieces piece positions
      in
      let method_results =
        parse_method_pieces tokens ~lexer_diagnostics ~parse:Parse_definition.parse_impl_method
          ~check:(fun cursor method_ ->
            Precedence.check_impl_method cursor method_;
            Check.check_impl_method cursor method_)
          method_pieces
      in
      let methods = List.map (fun ((method_, _), _) -> method_) method_results in
      let method_positions = List.map (fun ((_, positions), _) -> positions) method_results in
      let definition : Syntax.definition = { visibility; kind = Impl { header; methods }; id } in
      ( (definition, Container { header = header_positions; methods = method_positions }),
        diagnostics @ List.concat_map snd method_results )
  | Capability_definition { visibility; header; id; method_pieces } ->
      let header_positions =
        attach_lexer_errors tokens ~lexer_diagnostics ~nested:method_pieces piece positions
      in
      let method_results =
        parse_method_pieces tokens ~lexer_diagnostics
          ~parse:Parse_definition.parse_capability_method
          ~check:(fun cursor method_ ->
            Precedence.check_capability_method cursor method_;
            Check.check_capability_method cursor method_)
          method_pieces
      in
      let methods = List.map (fun ((method_, _), _) -> method_) method_results in
      let method_positions = List.map (fun ((_, positions), _) -> positions) method_results in
      let definition : Syntax.definition =
        { visibility; kind = Capability { header; methods }; id }
      in
      ( (definition, Container { header = header_positions; methods = method_positions }),
        diagnostics @ List.concat_map snd method_results )

let use_path cursor : Syntax.path option =
  match
    Cursor.expect_keyword cursor Use;
    let names =
      List.rev
        (Cursor.parse_separated cursor ~separator:Dot (fun cursor ->
             Atoms.lower_name cursor Module_name))
    in
    if not (Cursor.is_at_end cursor) then Cursor.fail cursor Line_break_after_module_path;
    names
  with
  | last :: modules -> Some { modules = List.rev modules; last; resolved = None }
  | [] -> None
  | exception Cursor.Failed -> None

let parse_use_line tokens piece = parse_piece tokens piece use_path

let parse tokens ~lexer_diagnostics =
  let rec gather pieces ~uses ~use_positions ~definitions ~definition_positions ~diagnostics =
    match pieces with
    | [] ->
        ( {
            file = { Syntax.uses = List.rev uses; definitions = List.rev definitions };
            positions =
              { Syntax.uses = List.rev use_positions; definitions = List.rev definition_positions };
          },
          List.concat (List.rev diagnostics) )
    | piece :: rest when is_use tokens piece ->
        let (path, positions), line_diagnostics = parse_use_line tokens piece in
        let misplaced =
          match definitions with
          | [] -> []
          | _ :: _ ->
              [
                {
                  Syntax_catalog.Parsing.at = Source.make_span positions.base positions.stop;
                  problem = Use_after_definition;
                };
              ]
        in
        let uses, use_positions =
          match path with
          | Some path -> (path :: uses, positions :: use_positions)
          | None -> (uses, use_positions)
        in
        gather rest ~uses ~use_positions ~definitions ~definition_positions
          ~diagnostics:((line_diagnostics @ misplaced) :: diagnostics)
    | piece :: rest ->
        let (definition, positions), definition_diagnostics =
          parse_definition tokens ~lexer_diagnostics piece
        in
        gather rest ~uses ~use_positions ~definitions:(definition :: definitions)
          ~definition_positions:(positions :: definition_positions)
          ~diagnostics:(definition_diagnostics :: diagnostics)
  in
  let parsed, diagnostics =
    gather (split tokens) ~uses:[] ~use_positions:[] ~definitions:[] ~definition_positions:[]
      ~diagnostics:[]
  in
  (parsed, sort_by_start diagnostics)

let parse_source source =
  let tokens, lexer_diagnostics = Lexer.lex source in
  let parsed, parser_diagnostics = parse tokens ~lexer_diagnostics in
  ( parsed,
    List.map
      (fun diagnostic -> Syntax_catalog.Syntax_diagnostic.Lexing diagnostic)
      lexer_diagnostics
    @ List.map
        (fun diagnostic -> Syntax_catalog.Syntax_diagnostic.Parsing diagnostic)
        parser_diagnostics )

module For_testing = struct
  type piece = Split.piece = { first : int; stop : int }
  type example = Example_definition | Example_signature

  let split = split
  let is_use = is_use
  let parse_use_line = parse_use_line
  let parse_definition tokens piece = parse_definition tokens ~lexer_diagnostics:[] piece

  let parse_example_definition tokens piece =
    let (example, _), diagnostics =
      parse_piece tokens piece (fun cursor ->
          match Parse_definition.parse_example cursor with
          | Whole parsed -> (Example_definition, Some (check_parsed_definition cursor parsed))
          | Signature_alone (_, signature) ->
              Syntax_walk.walk_function_signature
                { Syntax_walk.ignore_all with expression = Precedence.check_expression cursor }
                signature;
              Check.check_function_signature cursor signature;
              (Example_signature, None))
    in
    let kind, container = example in
    let method_diagnostics =
      match container with
      | Some (Trait_definition { method_pieces; _ }) ->
          List.concat_map snd
            (parse_method_pieces tokens ~lexer_diagnostics:[]
               ~parse:Parse_definition.parse_trait_method
               ~check:(fun cursor method_ ->
                 Precedence.check_trait_method cursor method_;
                 Check.check_trait_method cursor method_)
               method_pieces)
      | Some (Impl_definition { method_pieces; _ }) ->
          List.concat_map snd
            (parse_method_pieces tokens ~lexer_diagnostics:[]
               ~parse:Parse_definition.parse_impl_method
               ~check:(fun cursor method_ ->
                 Precedence.check_impl_method cursor method_;
                 Check.check_impl_method cursor method_)
               method_pieces)
      | Some (Capability_definition { method_pieces; _ }) ->
          List.concat_map snd
            (parse_method_pieces tokens ~lexer_diagnostics:[]
               ~parse:Parse_definition.parse_capability_method
               ~check:(fun cursor method_ ->
                 Precedence.check_capability_method cursor method_;
                 Check.check_capability_method cursor method_)
               method_pieces)
      | Some (Standalone_definition _) | None -> []
    in
    (kind, diagnostics @ method_diagnostics)

  let parse_example_statement tokens piece =
    let _, diagnostics =
      parse_piece tokens piece (fun cursor ->
          match
            let statement = Parse_expression.parse_statement_line cursor ~previous:None in
            if not (Cursor.is_at_end cursor) then Cursor.fail cursor Line_break_after_statement;
            statement
          with
          | statement ->
              Syntax_walk.walk_statement_children
                (Syntax_walk.make_expression_visitor (Precedence.check_expression cursor))
                statement
          | exception Cursor.Failed -> ())
    in
    diagnostics

  let begins_statement = Atoms.begins_statement
  let contextual_keywords = List.map fst Contextual_keyword.spellings
end
