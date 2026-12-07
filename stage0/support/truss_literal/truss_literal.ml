let add_code buffer code = Printf.bprintf buffer "\\u{%X}" code

let add_character buffer character =
  match Uchar.to_int character with
  | 92 -> Buffer.add_string buffer "\\\\"
  | 34 -> Buffer.add_string buffer "\\\""
  | 10 -> Buffer.add_string buffer "\\n"
  | 9 -> Buffer.add_string buffer "\\t"
  | 13 -> Buffer.add_string buffer "\\r"
  | 0 -> Buffer.add_string buffer "\\0"
  | code when code < 32 || code = 127 -> add_code buffer code
  | _ -> Buffer.add_utf_8_uchar buffer character

let escape text =
  let buffer = Buffer.create (String.length text) in
  let length = String.length text in
  let rec scan index =
    if index < length then begin
      let decoded = String.get_utf_8_uchar text index in
      let width = Uchar.utf_decode_length decoded in
      if not (Uchar.utf_decode_is_valid decoded) then add_code buffer (Char.code text.[index])
      else if text.[index] = '$' && index + 1 < length && text.[index + 1] = '{' then
        Buffer.add_string buffer "\\$"
      else add_character buffer (Uchar.utf_decode_uchar decoded);
      scan (index + width)
    end
  in
  scan 0;
  Buffer.contents buffer

let quote text = "\"" ^ escape text ^ "\""
