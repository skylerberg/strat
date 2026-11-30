val is_available : State.frame -> Types.capability -> bool
val find_ruled_out : State.frame -> State.ruled_out option
val check_ruled_out_uses : State.frame -> Source.origin -> Types.capability_set -> unit

val oblige :
  ?cited:Names.key * Source.origin ->
  ?is_proven_by_evaluation:bool ->
  ?holds_when:Types.condition ->
  ?under:Logic.term ->
  State.frame ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  Logic.term ->
  unit

type deferred

val make_deferred :
  ?holds_when:Types.condition ->
  State.frame ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  Logic.term ->
  deferred option

val emit_deferred : Query.t -> deferred -> unit
val is_in_law_proof : State.frame -> bool

val oblige_isolated :
  ?cited:Names.key * Source.origin ->
  ?transform:(Logic.query -> Logic.query) ->
  State.frame ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  read:(State.frame -> State.frame * Logic.term) ->
  unit
