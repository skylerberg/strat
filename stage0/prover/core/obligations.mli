val is_available : State.symbolic_state -> Types.capability -> bool
val find_ruled_out : State.symbolic_state -> State.ruled_out option

val oblige_ghost_check :
  ?holds_when:Types.condition ->
  State.symbolic_state ->
  Prover_tree.ghost_reason ->
  moment:Catalog.Prover.moment option ->
  written:Source.origin * Catalog.Prover.obligation ->
  Logic.term ->
  unit

val check_ruled_out_uses : State.symbolic_state -> Source.origin -> Types.capability_set -> unit

val oblige :
  ?cited:Names.key * Source.origin ->
  ?is_proven_by_evaluation:bool ->
  ?holds_when:Types.condition ->
  ?under:Logic.term ->
  State.symbolic_state ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  Logic.term ->
  unit

val reject :
  ?cited:Names.key * Source.origin ->
  ?holds_when:Types.condition ->
  State.symbolic_state ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  unit

type deferred

val make_deferred :
  ?holds_when:Types.condition ->
  State.symbolic_state ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  Logic.term ->
  deferred option

val emit_deferred : Query.t -> deferred -> unit
val is_in_law_proof : State.symbolic_state -> bool

val oblige_isolated :
  ?cited:Names.key * Source.origin ->
  ?transform:(Logic.query -> Logic.query) ->
  State.symbolic_state ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  read:(State.symbolic_state -> State.symbolic_state * Logic.term) ->
  unit
