type t

val at_entry : Tree.body -> t
val is_bound : t -> Tree.local -> bool
val after : t -> Tree.statement -> t
val after_statements : t -> Tree.statement list -> t
val at_for_body : t -> part:Tree.local -> bindings:Tree.block -> t
val list_returned_locals : Tree.statement list -> Tree.local list
val check : after_stage:string -> definition:string -> Tree.t -> unit
