type t

val empty : t
val of_entries : modules:Path.module_ list -> entries:(Path.module_ * Names.entry list) list -> t
val has_module : t -> Path.module_ -> bool
val find : t -> Path.module_ -> string -> Names.entry option
val list_entries : t -> Path.module_ -> Names.entry list

type reader

val track : t -> reader
val reader_has_module : reader -> Path.module_ -> bool
val reader_find : reader -> Path.module_ -> string -> Names.entry option
val reader_list_entries : reader -> Path.module_ -> Names.entry list
val list_read_modules : reader -> Path.module_ list
