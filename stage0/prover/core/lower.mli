val hooks : State.lower_hooks
val lower_body : State.t -> Mir.body -> State.outcome

val eval_formula_for_axiom :
  axioms:Axioms.t ->
  lambda_costs:State.lambda_costs ->
  Env.t ->
  Symbols.t ->
  ?in_axiom:bool ->
  ?limiting:Logic.symbol list ->
  source:Env.source ->
  substitution:Types.substitution ->
  self:(Types.ty * Logic.term) option ->
  locals:(Locals.local * Types.ty * Logic.term) list ->
  result:Logic.term option ->
  binders:(Logic.symbol * Logic.sort * Logic.term) list ->
  Mir.formula ->
  Logic.term * Logic.term list
