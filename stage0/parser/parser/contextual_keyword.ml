type t =
  | Amortized
  | Expected
  | Metric of Language.Metric.t
  | Calls
  | O
  | Potential
  | By
  | Bit_vector
  | Evaluation
  | Captures
  | Tuple
  | Transparent
  | Generic
  | Capability
  | Impl
  | Indirect
  | Internal
  | Law
  | Opaque
  | Test
  | Theorem
  | Trait
  | Type
  | Cost
  | Decreases
  | Derives
  | Ensures
  | Invariant
  | Lends
  | Modifies
  | Nothing
  | Requires
  | Unless
  | Uses
  | Views
  | When

let spellings =
  ("amortized", Amortized) :: ("expected", Expected)
  :: List.map (fun metric -> (Language.Metric.show metric, Metric metric)) Language.Metric.all
  @ [
      ("calls", Calls);
      ("O", O);
      ("potential", Potential);
      ("by", By);
      ("bit_vector", Bit_vector);
      ("evaluation", Evaluation);
      ("captures", Captures);
      ("tuple", Tuple);
      ("transparent", Transparent);
      ("generic", Generic);
      ("capability", Capability);
      ("impl", Impl);
      ("indirect", Indirect);
      ("internal", Internal);
      ("law", Law);
      ("opaque", Opaque);
      ("test", Test);
      ("theorem", Theorem);
      ("trait", Trait);
      ("type", Type);
      ("cost", Cost);
      ("decreases", Decreases);
      ("derives", Derives);
      ("ensures", Ensures);
      ("invariant", Invariant);
      ("lends", Lends);
      ("modifies", Modifies);
      ("nothing", Nothing);
      ("requires", Requires);
      ("unless", Unless);
      ("uses", Uses);
      ("views", Views);
      ("when", When);
    ]

let spell word = fst (List.find (fun (_, candidate) -> candidate = word) spellings)

let of_token (kind : Token.kind) =
  match kind with Lower text | Upper text -> List.assoc_opt text spellings | _ -> None

let is cursor word = of_token (Cursor.peek_kind cursor) = Some word

let accept cursor word =
  if is cursor word then begin
    Cursor.advance cursor;
    true
  end
  else false

let peek_after_optional_newline cursor =
  match Cursor.peek_kind cursor with
  | Token.Newline -> of_token (Cursor.peek_ahead cursor 1)
  | kind -> of_token kind

let is_after_optional_newline cursor word = peek_after_optional_newline cursor = Some word

let accept_after_optional_newline cursor word =
  match Cursor.peek_kind cursor with
  | Token.Newline when of_token (Cursor.peek_ahead cursor 1) = Some word ->
      Cursor.advance cursor;
      Cursor.advance cursor;
      true
  | kind when of_token kind = Some word ->
      Cursor.advance cursor;
      true
  | _ -> false

let resources = List.map (fun metric -> Metric metric) Language.Metric.all @ [ Calls ]

let correct_misspelling cursor (token : Token.t) name ~words ~category =
  Cursor.report cursor token.span
    (Misspelled_cost_word { category; words = List.map spell words; found = name });
  match List.filter (fun word -> String.edit_distance name (spell word) <= 2) words with
  | [ word ] -> word
  | _ -> raise Cursor.Failed

let expect ?suggested cursor ~accepted ~category ~expected =
  let token = Cursor.peek cursor in
  let word =
    match (of_token token.kind, token.kind) with
    | Some word, _ when List.mem word accepted -> word
    | _, (Lower name | Upper name) ->
        correct_misspelling cursor token name
          ~words:(Option.value suggested ~default:accepted)
          ~category
    | _ -> Cursor.fail cursor expected
  in
  Cursor.advance cursor;
  word
