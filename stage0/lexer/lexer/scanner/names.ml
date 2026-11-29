type kind = Upper | Lower
type checked = { kind : kind; name : string; problem : Syntax_catalog.Lexing.name_problem option }

let is_upper character = character >= 'A' && character <= 'Z'
let is_lower character = character >= 'a' && character <= 'z'

let classify_name name =
  match
    String.fold_left
      (fun first character ->
        match first with None when character <> '_' -> Some character | first -> first)
      None name
  with
  | Some first when is_upper first -> Upper
  | _ -> Lower

let find_case_problem name : Syntax_catalog.Lexing.name_problem option =
  if String.starts_with ~prefix:"_" name then Some Leading_underscore
  else if classify_name name = Upper then
    if not (String.contains name '_') then None
    else if not (String.exists is_lower name) then Some (Constant_case name)
    else Some Upper_with_underscore
  else if String.exists is_upper name then Some Lower_with_upper
  else if String.ends_with ~suffix:"_" name then Some Trailing_underscore
  else if String.includes ~affix:"__" name then Some Doubled_underscore
  else None

let find_first_non_ascii name : Syntax_catalog.Lexing.character option =
  Option.map
    (fun index ->
      let decoded = String.get_utf_8_uchar name index in
      Syntax_catalog.Lexing.Unicode
        {
          text = String.sub name index (Uchar.utf_decode_length decoded);
          code_point = Uchar.to_int (Uchar.utf_decode_uchar decoded);
        })
    (String.find_first_index (Fun.negate Char.Ascii.is_valid) name)

let check name =
  let problem =
    match find_first_non_ascii name with
    | Some character -> Some (Syntax_catalog.Lexing.Not_ascii character)
    | None -> find_case_problem name
  in
  { kind = classify_name name; name; problem }
