val find_call_target : Query.t -> Logic.term -> Mir.source_local option
val is_bounded : Query.t -> Costs.counter -> bool

type promise = {
  counter : Costs.counter;
  clause : Prover_tree.cost;
  written_in : State.source;
  inherited : bool;
}

val list_promises :
  State.environment ->
  Query.t ->
  State.source ->
  Logic.term Locals.t ->
  Prover_tree.cost list ->
  inherited:bool ->
  promise list

val enter_definition :
  State.symbolic_state -> promise list -> body:Prover_tree.body option -> State.symbolic_state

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
  costs:Prover_tree.cost list ->
  Prover_tree.cost ->
  unit
