val lower_body :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  is_ghost:bool ->
  ?derived_default_for:Types.ty ->
  ?lambdas:Mir.body array ->
  ?callbacks:(Locals.local * string * Mir.callback) list ->
  ?charges:Charges.tracker ->
  termination:Termination.t option ->
  Store.t ->
  Mir.body ->
  Vc.block * Lower_state.outcome

val lower_body_for_cost :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  counter:Costs.counter ->
  Types.ty ->
  Mir.body ->
  Logic.term option

val eval_spec : Theory.spec_evaluator
