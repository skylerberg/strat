type context = {
  theory : Theory.t;
  source : Env.source;
  substitution : Types.substitution;
  locals : Logic.term Locals.t;
  types : Types.ty Locals.t;
  old_locals : Logic.term Locals.t;
  self : Logic.term option;
  old_self : Logic.term option;
  self_type : Types.ty option;
  result : Logic.term option;
  final_result : Logic.term option;
  visited : Logic.term option;
  lambdas : Mir.body array;
  binders : (Logic.symbol * Logic.sort * Logic.term) list;
  holds_when : Types.condition;
}

type evaluated = Vc.evaluated = {
  term : Logic.term;
  assumptions : Logic.term list;
  checks : Vc.check list;
}

type requirement_result = { evaluated : Vc.evaluated; check : Vc.check }

val bind_clauses :
  Theory.t ->
  Contracts.clauses ->
  substitution:Types.substitution ->
  entries:(int * Logic.term) list ->
  exits:(int * Logic.term) list ->
  result:Logic.term option ->
  ?final_result:Logic.term ->
  ?binders:(Logic.symbol * Logic.sort * Logic.term) list ->
  unit ->
  context

val eval_requirements :
  Theory.t ->
  location:Obligation.location ->
  callee_path:Path.t ->
  entry_clauses:Contracts.clauses ->
  entry_sub:Types.substitution ->
  req_ctx:context ->
  filter_capability:(Types.capability -> bool) ->
  requirement_result list * requirement_result list

val eval : context -> Mir.formula -> evaluated
val with_evaluating_requires : Path.t -> (unit -> 'a) -> 'a
val eval_for_axiom : Theory.formula_evaluator
val holds_where_lent : Mir.formula -> bool
val holds_at_lend_end : Mir.formula -> bool

val eval_functional_lambda :
  context ->
  lambda_body:Mir.body ->
  captures:(Core.local * Types.ty * Logic.term) list ->
  result_type:Types.ty ->
  Logic.term option
