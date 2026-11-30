type place_value = One of Logic.term | Run of Logic.term * Logic.term

val note_place : State.frame -> node:Mir.node -> origin:Source.origin -> place_value -> unit

val read_specification :
  ?holds_when:Types.condition -> State.frame -> Mir.formula -> State.frame * Logic.term

val check_defined : State.frame -> holds_when:Types.condition -> Mir.formula -> unit
val make_type_frame : State.frame -> State.source -> Types.ty -> Logic.term -> State.frame
val find_type_clauses : State.environment -> Types.ty -> (State.source * Mir.type_clauses) option
val list_invariants : Mir.loop_clause list -> Mir.formula list
val has_invariants : State.environment -> Types.ty -> bool
val find_invariants : State.environment -> Types.ty -> (State.source * Mir.formula list) option

val make_validity :
  State.frame ->
  assuming:bool ->
  ?deep:bool ->
  ?includes_ranges:bool ->
  Types.ty ->
  Logic.term ->
  Logic.term

val assume_valid : State.frame -> Types.ty -> Logic.term -> unit
val assume_parts_valid : State.frame -> Types.ty -> Logic.term -> unit

val check_valid :
  State.frame ->
  Obligation.location ->
  Types.ty ->
  Logic.term ->
  deep:bool ->
  moment:Catalog.Prover.invariant_moment ->
  unit
