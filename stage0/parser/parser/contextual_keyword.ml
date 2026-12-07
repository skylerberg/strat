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
