type changed_part = {
  root_key : Locals.local;
  declared_root_type : Types.ty;
  root_description : Catalog.Prover.value;
  fields : string list;
}

type t
type resolved

val enter :
  Charges.tracker ->
  source:Env.source ->
  substitution:Types.substitution ->
  Store.t ->
  entry:Store.t ->
  Mir.loop_clause list ->
  holds:changed_part list ->
  changed:changed_part list ->
  t

val declare_iterations : Store.t -> Spec.runner -> t -> Logic.term option

val enter_head :
  Spec.runner ->
  source:Env.source ->
  substitution:Types.substitution ->
  Store.t ->
  t ->
  iterations:Logic.term option ->
  Store.t

val check_iterations :
  under:Logic.term ->
  Charges.tracker ->
  source:Env.source ->
  substitution:Types.substitution ->
  Core.origin ->
  Store.t ->
  t ->
  iterations:Logic.term option ->
  iteration_bounds:Logic.term list ->
  facts:Logic.term list ->
  ends:Store.t list ->
  breaks:Store.t list ->
  resolved

val leave :
  Charges.tracker ->
  source:Env.source ->
  substitution:Types.substitution ->
  clause_at:Store.t ->
  Store.t ->
  resolved ->
  iterations:Logic.term option ->
  most:Logic.term list ->
  Store.t

val leave_counted :
  Charges.tracker ->
  source:Env.source ->
  substitution:Types.substitution ->
  clause_at:Store.t ->
  Store.t ->
  resolved ->
  iterations:Logic.term option ->
  most:Logic.term list ->
  count:Logic.term ->
  facts:Logic.term list ->
  Store.t
