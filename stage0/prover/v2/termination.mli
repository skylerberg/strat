type t

val create :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  parameters:Mir.parameter list ->
  entry_store:Store.t ->
  decreases:Mir.formula list ->
  conditional_uses:Mir.conditional_use list ->
  Vc.block * t

val allows_run_forever : t -> bool
val ruled_out_run_forever : t -> (Logic.term * Catalog.Prover.quoted list) list
val check_call : t -> origin:Core.origin -> Callee.t -> Calls.passed list -> Vc.block
val check_body : t -> Mir.body -> Vc.block
val make_compared_measure : Language.Comparison.t -> Logic.term -> Logic.term -> Logic.term option
val find_induction_bound : Theory.t -> (Types.ty * Logic.term) list -> Logic.term option
