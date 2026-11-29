val make_runner :
  ?induction_bound:Logic.term ->
  ?find_induction_premise:Spec.induction_premise_finder ->
  ?check_spec_call:Spec.spec_call_checker ->
  Env.t ->
  Symbols.t ->
  Spec.runner

val lower_body :
  Vc.builder ->
  Spec.runner ->
  lambda_costs:Charges.lambda_costs ->
  source:Env.source ->
  substitution:Types.substitution ->
  is_ghost:bool ->
  ?lambdas:Mir.body array ->
  ?callbacks:(Locals.local * string * Mir.callback) list ->
  ?charges:Charges.tracker ->
  ?exits:Places.exit_handlers ->
  termination:Termination.t option ->
  Store.t ->
  Mir.body ->
  unit

val eval_body_cost :
  Spec.runner ->
  Language.Metric.t ->
  Path.t ->
  Types.signature ->
  substitution:Types.substitution ->
  self_type:Types.ty ->
  Logic.term option

val eval_initializer :
  Spec.runner ->
  source:Env.source ->
  substitution:Types.substitution ->
  Mir.t ->
  (Logic.term * Logic.term list) option

val eval_spec : in_axiom:bool -> Spec.context -> Mir.formula -> Vc.evaluated
