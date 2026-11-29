type on_return = Store.t -> Logic.term option -> Core.origin -> Vc.block

type on_yield =
  Store.t ->
  Language.Mode.t ->
  Logic.term ->
  (Store.t -> Logic.term -> Vc.block * Store.t) option ->
  Core.origin ->
  Vc.block

val lower_body :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  is_ghost:bool ->
  is_update_step:bool ->
  ?derived_default_for:Types.ty ->
  ?lambdas:Mir.body array ->
  ?callbacks:(Locals.local * string * Mir.callback) list ->
  termination:Termination.t option ->
  on_return:on_return ->
  ?on_yield:on_yield ->
  Store.t ->
  Mir.body ->
  Vc.block
