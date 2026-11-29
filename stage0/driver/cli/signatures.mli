val render_signature :
  Names.lookups -> Names.source -> body:bool -> opaque:bool -> Names.key -> string

val show_kind : Names.kind -> string
val find_signature : Names.lookups -> Names.source -> Path.t -> string option
val label_signature : string -> string -> string
