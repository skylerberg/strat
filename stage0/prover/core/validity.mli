type place_value = One of Logic.term | Run of Logic.term * Logic.term

val note_place :
  State.symbolic_state -> node:Mir.node -> origin:Source.origin -> place_value -> unit

val read_specification :
  ?holds_when:Types.condition ->
  State.symbolic_state ->
  Prover_tree.formula ->
  State.symbolic_state * Logic.term

val check_defined :
  State.symbolic_state -> holds_when:Types.condition -> Prover_tree.formula -> unit

val make_type_state :
  State.symbolic_state -> State.source -> Types.ty -> Logic.term -> State.symbolic_state

val find_type_clauses :
  State.environment -> Types.ty -> (State.source * Prover_tree.type_clauses) option

val list_invariants : Prover_tree.loop_clause list -> Prover_tree.formula list
val has_invariants : State.environment -> Types.ty -> bool

val find_invariants :
  State.environment -> Types.ty -> (State.source * Prover_tree.formula list) option

val make_validity :
  State.symbolic_state ->
  assuming:bool ->
  ?includes_ranges:bool ->
  ?includes_part_predicates:bool ->
  Types.ty ->
  Logic.term ->
  Logic.term

val is_known_valid : State.symbolic_state -> Types.ty -> Logic.term -> bool

val assume_valid :
  ?includes_part_predicates:bool ->
  ?premise:Logic.term ->
  State.symbolic_state ->
  Types.ty ->
  Logic.term ->
  unit

val assume_parts_valid : State.symbolic_state -> Types.ty -> Logic.term -> unit

val check_valid :
  State.symbolic_state ->
  Obligation.location ->
  Types.ty ->
  Logic.term ->
  moment:Catalog.Prover.invariant_moment ->
  unit
