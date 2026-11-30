type pending_write

val combine_pending_writes : pending_write list -> pending_write
val finalize_write : State.t -> pending_write -> State.t
val resolve_aliases : State.t -> Mir.place -> (Logic.term * Mir.place) list
val find_operand_origin : Mir.operand -> Core.origin option
val read_place : ?allow_callback:bool -> State.t -> Mir.place -> Logic.term
val read_place_pure : State.t -> Mir.place -> Logic.term
val read_operand : ?allow_callback:bool -> State.t -> Mir.operand -> Logic.term
val read_operand_pure : State.t -> Mir.operand -> Logic.term
val read_operand_recording : ?allow_callback:bool -> State.t -> Mir.operand -> State.t * Logic.term
val record_place_accesses : State.t -> Mir.place -> State.t

val expand_validity :
  State.t ->
  includes_ranges:bool ->
  deep:bool ->
  Types.ty ->
  Logic.term ->
  Logic.term * Logic.term list

val write_place_staged : State.t -> Mir.place -> Logic.term -> State.t * pending_write
val write_place : State.t -> Mir.place -> Logic.term -> State.t

val lower_rvalue :
  ?allow_callback:bool ->
  State.t ->
  Mir.rvalue ->
  origin:Core.origin ->
  result_type:Types.ty ->
  State.t * Logic.term

val collect_modified_parts : State.t -> Mir.block list -> (Locals.local * string list) list

val build_changed_parts :
  State.t -> (Locals.local * string list) list -> Loop_costs.changed_part list

val collect_preserved_invariants :
  State.t ->
  (Locals.local * string list) list ->
  (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list

val assume_preserved_invariants :
  State.t -> (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list -> unit

val assert_preserved_invariants :
  State.t ->
  Obligation.location ->
  (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list ->
  unit
