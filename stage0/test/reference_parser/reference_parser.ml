type entry = (Lexing.lexbuf -> Truss.token) -> Lexing.lexbuf -> unit

exception No_terminal of Source.span

let contextual_keywords : (string * Truss.token) list =
  [
    ("capability", CAPABILITY);
    ("impl", IMPL);
    ("indirect", INDIRECT);
    ("internal", INTERNAL);
    ("law", LAW);
    ("opaque", OPAQUE);
    ("test", TEST);
    ("theorem", THEOREM);
    ("trait", TRAIT);
    ("type", TYPE);
    ("cost", COST);
    ("decreases", DECREASES);
    ("derives", DERIVES);
    ("ensures", ENSURES);
    ("invariant", INVARIANT);
    ("lends", LENDS);
    ("modifies", MODIFIES);
    ("requires", REQUIRES);
    ("unless", UNLESS);
    ("uses", USES);
    ("views", VIEWS);
    ("when", WHEN);
    ("amortized", AMORTIZED);
    ("expected", EXPECTED);
    ("time", TIME);
    ("allocations", ALLOCATIONS);
    ("allocated_bytes", ALLOCATED_BYTES);
    ("calls", CALLS);
    ("O", BIG_O);
    ("potential", POTENTIAL);
    ("by", BY);
    ("bit_vector", BIT_VECTOR);
    ("evaluation", EVALUATION);
    ("tuple", TUPLE);
    ("transparent", TRANSPARENT);
    ("generic", GENERIC);
  ]

let convert_name text ~(otherwise : Truss.token) =
  Option.value (List.assoc_opt text contextual_keywords) ~default:otherwise

let convert_keyword : Token.keyword -> Truss.token = function
  | Assert -> ASSERT
  | Break -> BREAK
  | Concurrent -> CONCURRENT
  | Continue -> CONTINUE
  | Echo -> ECHO
  | Else -> ELSE
  | Exists -> EXISTS
  | False -> FALSE
  | Fn -> FN
  | For -> FOR
  | Forall -> FORALL
  | If -> IF
  | In -> IN
  | Is -> IS
  | Let -> LET
  | Match -> MATCH
  | Mut -> MUT
  | Own -> OWN
  | Proof -> PROOF
  | Provide -> PROVIDE
  | Public -> PUBLIC
  | Return -> RETURN
  | Self_value -> SELF
  | Self_type -> SELF_TYPE
  | Todo -> TODO
  | True -> TRUE
  | Unreachable -> UNREACHABLE
  | Use -> USE
  | Var -> VAR
  | View -> VIEW
  | While -> WHILE
  | With -> WITH

let convert_punctuation : Token.punctuation -> Truss.token = function
  | Open Paren -> LPAREN
  | Close Paren -> RPAREN
  | Open Square -> LBRACKET
  | Close Square -> RBRACKET
  | Open Curly -> LBRACE
  | Close Curly -> RBRACE
  | Comma -> COMMA
  | Colon -> COLON
  | Dot -> DOT
  | Dot_dot -> DOTDOT
  | Dot_dot_equal -> DOTDOTEQ
  | Arrow -> ARROW
  | Fat_arrow -> FATARROW
  | Question -> QUESTION
  | Bar -> BAR
  | Equal -> EQ
  | Plus_equal -> PLUSEQ
  | Minus_equal -> MINUSEQ
  | Star_equal -> STAREQ
  | Slash_equal -> SLASHEQ
  | Percent_equal -> PERCENTEQ
  | Ampersand_equal -> AMPEQ
  | Bar_equal -> BAREQ
  | Caret_equal -> CARETEQ
  | Shift_left_equal -> SHLEQ
  | Shift_right_equal -> SHREQ
  | Plus -> PLUS
  | Minus -> MINUS
  | Star -> STAR
  | Slash -> SLASH
  | Percent -> PERCENT
  | Equal_equal -> EQEQ
  | Not_equal -> NEQ
  | Less -> LT
  | Less_equal -> LE
  | Greater -> GT
  | Greater_equal -> GE
  | And_and -> ANDAND
  | Or_or -> OROR
  | Implies -> IMPLIES
  | Bang -> BANG
  | Ampersand -> AMP
  | Caret -> CARET
  | Tilde -> TILDE
  | Shift_left -> SHL
  | Shift_right -> SHR

let rec prepend_terminals (written : Token.t) terminals =
  let prepend (terminal : Truss.token) = (terminal, written.span) :: terminals in
  match written.kind with
  | Upper text -> prepend (convert_name text ~otherwise:UPPER)
  | Lower text -> prepend (convert_name text ~otherwise:LOWER)
  | Underscore -> prepend UNDERSCORE
  | Integer _ -> prepend INTEGER
  | Float _ -> prepend FLOAT
  | String literal when literal.rest = [||] ->
      prepend (if Option.is_none literal.tag then STRING else TAGGED)
  | String literal ->
      let prepend_interpolation (index, terminals) (inner : Token.interpolation) =
        let terminals =
          if index = 0 then terminals else (Truss.STRING_MIDDLE, written.span) :: terminals
        in
        ( index + 1,
          Array.fold_left
            (fun terminals (inner_token : Token.t) ->
              if inner_token.kind = End_of_file then terminals
              else prepend_terminals inner_token terminals)
            terminals inner.tokens )
      in
      let _, terminals =
        Array.fold_left prepend_interpolation
          (0, prepend (if Option.is_none literal.tag then STRING_HEAD else TAGGED_HEAD))
          (Token.list_interpolations literal)
      in
      (Truss.STRING_TAIL, written.span) :: terminals
  | Newline -> prepend NEWLINE
  | End_of_file -> prepend EOF
  | Keyword keyword -> prepend (convert_keyword keyword)
  | Punctuation punctuation -> prepend (convert_punctuation punctuation)
  | Reserved _ | Foreign _ -> raise (No_terminal written.span)

let find_rejection parse_entry (tokens : Token.t list) =
  match
    List.rev
      (List.fold_left (fun terminals written -> prepend_terminals written terminals) [] tokens)
  with
  | exception No_terminal span -> Some span
  | terminals -> (
      let remaining = ref terminals and last_span = ref (Source.make_zero_width 0) in
      let read_next_terminal _ =
        match !remaining with
        | (terminal, span) :: rest ->
            remaining := rest;
            last_span := span;
            terminal
        | [] -> Truss.EOF
      in
      match parse_entry read_next_terminal (Lexing.from_string "") with
      | () -> None
      | exception Truss.Error -> Some !last_span)

let accepts parse_entry tokens = Option.is_none (find_rejection parse_entry tokens)
let parse_file = Truss.file

let conflicts_resolved_by_precedence =
  List.fold_left
    (fun count line ->
      if String.ends_with ~suffix:"silently solved." line then count + Scanf.sscanf line "%d" Fun.id
      else count)
    0
    (String.split_on_char '\n' Menhir_log.text)

module Snippet = struct
  type kind = Use | Definition | Signature | Statement
  type item = { kind : kind; first : int; stop : int }

  let starts_definition (tokens : Token.t array) (piece : Parser.For_testing.piece) =
    let read_kind offset =
      if piece.first + offset < piece.stop then tokens.(piece.first + offset).kind else End_of_file
    in
    match (read_kind 0, read_kind 1) with
    | Keyword Public, _ -> true
    | ( Lower "internal",
        ( Keyword (Fn | Let | Proof)
        | Lower
            ("type" | "tuple" | "transparent" | "trait" | "impl" | "capability" | "test" | "theorem")
          ) ) ->
        true
    | Lower ("type" | "trait" | "capability"), Upper _ -> true
    | Lower "impl", (Upper _ | Lower _) -> true
    | Lower "test", String _ -> true
    | Lower "theorem", Lower _ -> true
    | Keyword Fn, (Lower _ | Upper _) -> true
    | Lower "tuple", Lower "type" -> true
    | Lower "transparent", Keyword Proof -> read_kind 2 = Keyword Fn
    | Keyword Proof, (Upper _ | Keyword Fn) -> true
    | Keyword Let, Upper _ -> (
        match read_kind 2 with Punctuation (Dot | Open Square) -> true | _ -> false)
    | _ -> false

  let parse tokens =
    let pieces =
      List.map
        (fun (piece : Parser.For_testing.piece) ->
          let kind, diagnostics =
            if Parser.For_testing.is_use tokens piece then
              (Use, snd (Parser.For_testing.parse_use_line tokens piece))
            else if starts_definition tokens piece then
              match Parser.For_testing.parse_example_definition tokens piece with
              | Example_definition, diagnostics -> (Definition, diagnostics)
              | Example_signature, diagnostics -> (Signature, diagnostics)
            else (Statement, Parser.For_testing.parse_example_statement tokens piece)
          in
          ({ kind; first = piece.first; stop = piece.stop }, diagnostics))
        (Parser.For_testing.split tokens)
    in
    (List.map fst pieces, List.concat_map snd pieces)

  let select_entry = function
    | Use -> Truss.snippet_use
    | Definition -> Truss.snippet_definition
    | Signature -> Truss.snippet_signature
    | Statement -> Truss.snippet_statement
end
