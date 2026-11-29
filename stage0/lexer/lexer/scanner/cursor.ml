type ending = Closed | Unterminated

type token = {
  kind : Token.kind;
  start : int;
  stop : int;
  ending : ending;
  first_line_break : Source.span option;
  blank_line : bool;
}

type item = Token of token | Line_end | End

type t = {
  source : Source.t;
  text : string;
  length : int;
  diagnostics : Syntax_catalog.Lexing.t Dynarray.t;
  mutable position : int;
  mutable first_line_break : Source.span option;
  mutable blank_line : bool;
  mutable line_is_blank : bool;
  mutable unterminated_at_end : bool;
  names : (string, Names.checked) Hashtbl.t;
  mutable previous : token option;
  mutable held : item list;
  mutable semicolons : int list;
  scan_foreign_escape : t -> Buffer.t -> bool;
}

let create ~scan_foreign_escape source diagnostics =
  {
    source;
    text = Source.text source;
    length = String.length (Source.text source);
    diagnostics;
    position = Source.compute_line_start source 0;
    first_line_break = None;
    blank_line = false;
    line_is_blank = true;
    unterminated_at_end = false;
    names = Hashtbl.create 256;
    previous = None;
    held = [];
    semicolons = [];
    scan_foreign_escape;
  }

let is_at_end cursor index = index >= cursor.length
let lookup_char cursor index = cursor.text.[index]
let is_at cursor index character = index < cursor.length && cursor.text.[index] = character
let satisfies cursor index is_wanted = index < cursor.length && is_wanted cursor.text.[index]

let report cursor ?(notes = []) at problem =
  Dynarray.add_last cursor.diagnostics { Syntax_catalog.Lexing.at; problem; notes }

let is_line_break character = character = '\n' || character = '\r'
let is_end_of_line cursor index = is_at_end cursor index || is_line_break cursor.text.[index]
let is_space character = character = ' ' || character = '\t'
let is_digit character = character >= '0' && character <= '9'

let is_hexadecimal_digit character =
  is_digit character
  || (character >= 'a' && character <= 'f')
  || (character >= 'A' && character <= 'F')

let is_ascii_letter character =
  (character >= 'a' && character <= 'z') || (character >= 'A' && character <= 'Z')

let is_ascii_name_byte character =
  is_ascii_letter character || is_digit character || character = '_'

let is_ascii character = Char.code character < 0x80
let decode cursor index = String.get_utf_8_uchar cursor.text index

let run_length cursor index character =
  let rec loop position =
    if is_at cursor position character then loop (position + 1) else position
  in
  loop index - index

let skip_spaces cursor index =
  let rec loop position =
    if satisfies cursor position is_space then loop (position + 1) else position
  in
  loop index

let compute_end_of_line cursor index =
  let rec loop position =
    if is_end_of_line cursor position then position else loop (position + 1)
  in
  loop index

let measure_line_break cursor index =
  if is_at cursor index '\r' && is_at cursor (index + 1) '\n' then 2 else 1

let decode_character cursor index : Syntax_catalog.Lexing.character =
  let decoded = decode cursor index in
  if not (Uchar.utf_decode_is_valid decoded) then Invalid_byte (Char.code cursor.text.[index])
  else
    let code_point = Uchar.to_int (Uchar.utf_decode_uchar decoded) in
    if code_point < 0x80 then Ascii (Char.chr code_point)
    else
      Unicode { text = String.sub cursor.text index (Uchar.utf_decode_length decoded); code_point }
