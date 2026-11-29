type entry = Space | Spelled of string | Opening_quote of string

let table =
  [
    (0x00A0, Space);
    (0x1680, Space);
    (0x202F, Space);
    (0x205F, Space);
    (0x3000, Space);
    (0x201C, Opening_quote "\u{201D}");
    (0x2018, Opening_quote "\u{2019}");
    (0xFF08, Spelled "(");
    (0xFF09, Spelled ")");
    (0xFF3B, Spelled "[");
    (0xFF3D, Spelled "]");
    (0xFF5B, Spelled "{");
    (0xFF5D, Spelled "}");
    (0xFF0C, Spelled ",");
    (0xFF1A, Spelled ":");
    (0xFF1D, Spelled "=");
    (0x2013, Spelled "-");
    (0x2014, Spelled "-");
    (0x2264, Spelled "<=");
    (0x2265, Spelled ">=");
    (0x2260, Spelled "!=");
    (0x2192, Spelled "->");
    (0x21D2, Spelled "=>");
    (0x2200, Spelled "forall");
    (0x2203, Spelled "exists");
  ]

let find scalar_value : entry option =
  let code_point = Uchar.to_int scalar_value in
  if code_point >= 0x2000 && code_point <= 0x200A then Some Space
  else List.assoc_opt code_point table

let find_confusable_token spelling : Token.kind option =
  match List.assoc_opt spelling Token.punctuation with
  | Some punctuation -> Some (Punctuation punctuation)
  | None -> Token.find_word spelling

type scanned = Lexed of Token.kind | Spaced

let scan (cursor : Cursor.t) ~scalar_value ~length =
  let start = cursor.position in
  let report ~spelled =
    Cursor.report cursor
      (Source.make_span start (start + length))
      (Confusable { character = Cursor.decode_character cursor start; spelled });
    cursor.position <- start + length;
    cursor.line_is_blank <- false
  in
  match find scalar_value with
  | Some Space ->
      report ~spelled:Space_character;
      Some Spaced
  | Some (Spelled spelling) -> (
      match find_confusable_token spelling with
      | Some kind ->
          report ~spelled:(Punctuation spelling);
          Some (Lexed kind)
      | None -> None)
  | Some (Opening_quote closing) ->
      Option.map
        (fun kind -> Lexed kind)
        (String_forms.lex_curly_quoted_string cursor ~opening_length:length ~closing)
  | None -> None
