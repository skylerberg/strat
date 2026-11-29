type changed_part = {
  root_key : Locals.local;
  declared_root_type : Types.ty;
  root_description : Catalog.Prover.value;
  fields : string list;
}

type t
type resolved

val enter :
  State.cost_tracker ->
  State.t ->
  entry:State.t ->
  Mir.loop_clause list ->
  holds:changed_part list ->
  changed:changed_part list ->
  t

val declare_iterations : State.t -> t -> Logic.term option
val enter_head : State.t -> t -> iterations:Logic.term option -> State.t

val check_iterations :
  under:Logic.term ->
  State.cost_tracker ->
  Core.origin ->
  State.t ->
  t ->
  iterations:Logic.term option ->
  iteration_bounds:Logic.term list ->
  facts:Logic.term list ->
  ends:State.t list ->
  breaks:State.t list ->
  resolved

val leave :
  State.cost_tracker ->
  clause_at:State.t ->
  State.t ->
  resolved ->
  iterations:Logic.term option ->
  most:Logic.term list ->
  State.t

val leave_counted :
  State.cost_tracker ->
  clause_at:State.t ->
  State.t ->
  resolved ->
  iterations:Logic.term option ->
  most:Logic.term list ->
  count:Logic.term ->
  facts:Logic.term list ->
  State.t
