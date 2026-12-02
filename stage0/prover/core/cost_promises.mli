val find_call_target : Query.t -> Logic.term -> Mir.source_local option
val is_bounded : Query.t -> Costs.counter -> bool
val is_own_bound_atom : Query.t -> Logic.symbol -> bool
val convert_resource : Query.t -> Costs.resource -> Cost_bounds.resource

val make_counter_bound :
  Query.t -> Costs.counter -> Logic.term -> condition:Types.condition -> Cost_bounds.bound

type promise = {
  counter : Costs.counter;
  clause : Mir.cost;
  written_in : State.source;
  inherited : bool;
}

val list_promises :
  State.environment ->
  Query.t ->
  State.source ->
  Logic.term Locals.t ->
  Mir.cost list ->
  inherited:bool ->
  promise list

val enter_definition :
  State.symbolic_state -> promise list -> body:Mir.body option -> State.symbolic_state

val check_promise_amounts : State.symbolic_state -> promise list -> output:Types.ty option -> unit

val check_promise :
  ?cited:Names.key * Source.origin ->
  State.symbolic_state ->
  promise ->
  at:State.symbolic_state ->
  location:Obligation.location ->
  unit

val check_expected_promise :
  State.symbolic_state ->
  at:State.symbolic_state ->
  location:Obligation.location ->
  written_in:State.source ->
  costs:Mir.cost list ->
  Mir.cost ->
  unit
