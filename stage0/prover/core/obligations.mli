val is_available : State.frame -> Types.capability -> bool
val find_ruled_out : State.frame -> State.ruled_out option
val set_available : State.frame -> Types.capability_set -> State.frame

val oblige :
  ?cited:Resolve.Names.key * Core.origin ->
  ?fixes:Catalog.Prover.fix list ->
  ?can_be_required:bool ->
  ?is_proven_by_evaluation:bool ->
  ?holds_when:Types.condition ->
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

val oblige_isolated :
  ?cited:Resolve.Names.key * Core.origin ->
  ?transform:(Logic.query -> Logic.query) ->
  State.frame ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  read:(State.frame -> State.frame * Logic.term) ->
  unit
