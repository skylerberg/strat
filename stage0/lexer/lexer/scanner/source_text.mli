type context = Code | Ordinary_string | Raw_string

val report_forbidden_run : Cursor.t -> context:context -> unit
val report_invalid_run : Cursor.t -> unit
val copy_plain : Cursor.t -> Buffer.t -> is_special:(char -> bool) -> unit
val read_character : Cursor.t -> Buffer.t -> context:context -> unit
val consume_line_break : Cursor.t -> Source.span
val note_line_break : Cursor.t -> Source.span -> unit
val reject : Cursor.t -> length:int -> Syntax_catalog.Lexing.problem -> unit
