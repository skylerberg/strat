type on_return = Store.t -> Logic.term option -> Core.origin -> Vc.block

val lower_body :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  is_ghost:bool ->
  on_return:on_return ->
  Store.t ->
  Mir.body ->
  Vc.block
