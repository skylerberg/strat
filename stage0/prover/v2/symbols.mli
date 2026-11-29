type t

val create : unit -> t
val make_variable : ?numbers:int list -> string -> Logic.symbol
val fresh_name : t -> string -> Logic.symbol
val fresh : t -> string -> Logic.sort -> Logic.symbol
val declare : t -> Logic.declaration -> unit
val find_argument_sorts : t -> Logic.symbol -> Logic.sort list option
val list_declarations : t -> Logic.declaration list
