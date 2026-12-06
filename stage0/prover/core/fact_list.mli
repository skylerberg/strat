type t

val empty : t
val add : Logic.term -> t -> t
val note_path_parent : child:Logic.term -> parent:Logic.term -> t -> t
val count : t -> int
val list_oldest_first : t -> Logic.term list
val list_newest_since : t -> count:int -> Logic.term list
val encloses : t -> Logic.term -> inner:Logic.term -> bool
val find_common_parent : t -> Logic.term list -> Logic.term
val holds : t -> under:Logic.term -> Logic.term -> bool
