type problem = { problem : Syntax_catalog.Lexing.number_problem; start : int; stop : int }
type checked = { value : Token.kind; problem : problem option }

val compute_name_end : string -> int -> int
val scan_end : string -> int -> int
val check : string -> checked
val remove_underscores : string -> string
