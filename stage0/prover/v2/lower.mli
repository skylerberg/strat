type on_return = Store.t -> Logic.term option -> Core.origin -> Vc.block

val lower_body :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  is_ghost:bool ->
  is_update_step:bool ->
  ?derived_default_for:Types.ty ->
  termination:Termination.t option ->
  on_return:on_return ->
  Store.t ->
  Mir.body ->
  Vc.block
