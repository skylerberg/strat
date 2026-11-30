type t

type induction_premise =
  callee:Path.t ->
  Contracts.clauses ->
  substitution:Types.substitution ->
  inputs:Logic.term list ->
  Logic.term option

type callbacks = {
  eval_formula :
    t ->
    limiting:Logic.symbol list ->
    source:Env.source ->
    substitution:Types.substitution ->
    self:(Types.ty * Logic.term) option ->
    locals:(Locals.local * Types.ty * Logic.term) list ->
    result:Logic.term option ->
    binders:(Logic.symbol * Logic.sort * Logic.term) list ->
    Mir.formula ->
    Logic.term * Logic.term list;
  eval_initializer :
    t ->
    source:Env.source ->
    substitution:Types.substitution ->
    Mir.t ->
    (Logic.term * Logic.term list) option;
  eval_body_cost :
    t ->
    Language.Metric.t ->
    Path.t ->
    Types.signature ->
    substitution:Types.substitution ->
    self_type:Types.ty ->
    (Logic.term * Logic.term list) option;
  find_lambda_cost : Logic.term -> Language.Metric.t -> Logic.term option;
}

val create : ?induction_bound:Logic.term -> Env.t -> Symbols.t -> callbacks -> t
val set_induction_premise : t -> induction_premise -> unit
val register_note : t -> Check.note -> unit
val close : t -> facts:Logic.term list -> goal:Logic.term -> Logic.term list
val add_quantifier_facts : t -> Logic.term -> Logic.term
val list_holes : t -> (Resolve.Names.key * Obligation.location) list
val list_undecided : t -> Types.condition list
val list_evaluated_constants : t -> Path.t list
val find_withheld : t -> Logic.symbol -> Path.t option
val list_unbounded_method_costs : t -> Logic.term -> (Path.t * Types.ty) list
