type changed_part = {
  root_key : Locals.local;
  declared_root_type : Types.ty;
  root_description : Catalog.Prover.value;
  fields : string list;
}

type t

val enter :
  Charges.tracker ->
  source:Env.source ->
  substitution:Types.substitution ->
  Store.t ->
  entry:Store.t ->
  Mir.loop_clause list ->
  holds:changed_part list ->
  changed:changed_part list ->
  Vc.block * t

val declare_iterations : Theory.t -> t -> Vc.block * Logic.term option

val enter_head :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  Store.t ->
  t ->
  iterations:Logic.term option ->
  Vc.block * Store.t

val check_iterations :
  Charges.tracker ->
  source:Env.source ->
  substitution:Types.substitution ->
  Core.origin ->
  Store.t ->
  t ->
  iterations:Logic.term option ->
  iteration_bounds:Logic.term list ->
  facts:Logic.term list ->
  ends:(Logic.term * Store.t) list ->
  breaks:(Logic.term * Store.t) list ->
  Vc.block * Vc.block

val leave :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  clause_at:Store.t ->
  Store.t ->
  t ->
  iterations:Logic.term option ->
  most:Logic.term list ->
  Vc.block * Store.t

val leave_counted :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  clause_at:Store.t ->
  Store.t ->
  t ->
  iterations:Logic.term option ->
  most:Logic.term list ->
  count:Logic.term ->
  facts:Logic.term list ->
  Vc.block * Store.t
