type sink
type mark

val create :
  ?substitution:Types.substitution ->
  ?only_conditional:bool ->
  Env.t ->
  Symbols.t ->
  Axioms.t ->
  sink

val create_collector : ?assume_asserts:bool -> Env.t -> Symbols.t -> Axioms.t -> sink
val env : sink -> Env.t
val symbols : sink -> Symbols.t
val axioms : sink -> Axioms.t
val assume : sink -> under:Logic.term -> Logic.term -> unit
val assumes : sink -> under:Logic.term -> Logic.term list -> unit
val assume_raw : sink -> Logic.term -> unit
val assert_ : sink -> under:Logic.term -> Check.t -> unit
val asserts : sink -> under:Logic.term -> Check.t list -> unit
val note : sink -> Check.note -> unit
val notes : sink -> Check.note list -> unit
val emit_evaluated : sink -> under:Logic.term -> Check.evaluated -> unit
val scoped : sink -> (unit -> 'a) -> 'a
val scoped_under : sink -> Logic.term -> (unit -> 'a) -> 'a
val collect : sink -> ?assume_asserts:bool -> (unit -> 'a) -> Logic.term list * Check.t list * 'a
val with_cited_key : sink -> Resolve.Names.key -> (unit -> 'a) -> 'a
val with_hole_check : sink -> (unit -> 'a) -> bool * 'a
val mark : sink -> mark
val facts_since : sink -> mark -> Logic.term list
val with_new_facts : sink -> (unit -> 'a) -> 'a * Logic.term list
val collected_assumptions : sink -> Logic.term list
val finish : sink -> Obligation.outcome * Types.condition list
