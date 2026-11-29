type t

type spec_context = {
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
  evaluating_requires : Path.t list;
}

type spec_evaluator = t -> in_axiom:bool -> spec_context -> Mir.formula -> Vc.evaluated

type body_cost_evaluator =
  t ->
  Language.Metric.t ->
  Path.t ->
  substitution:Types.substitution ->
  self_type:Types.ty ->
  Logic.term option

type initializer_evaluator =
  t ->
  source:Env.source ->
  substitution:Types.substitution ->
  Mir.t ->
  (Logic.term * Logic.term list) option

val create :
  Env.t ->
  eval_spec:spec_evaluator ->
  ?eval_body_cost:body_cost_evaluator ->
  ?eval_initializer:initializer_evaluator ->
  unit ->
  t

val eval_spec : t -> ?in_axiom:bool -> spec_context -> Mir.formula -> Vc.evaluated
val with_available : t -> Types.capability_set -> t
val env : t -> Env.t
val symbols : t -> Symbols.t
val list_axioms : t -> Logic.term list
val is_written_quantifier : t -> Logic.term -> bool
val note_written_quantifier : t -> Logic.term -> unit
val note_withheld : t -> Logic.symbol -> Path.t -> unit
val find_withheld : t -> Logic.symbol -> Path.t option
val add_hole : t -> Resolve.Names.key * Obligation.location -> unit
val list_holes : t -> (Resolve.Names.key * Obligation.location) list
val has_invariants : t -> Types.ty -> bool

val make_validity :
  t ->
  ?includes_invariants:bool ->
  ?includes_ranges:bool ->
  ?deep:bool ->
  Types.ty ->
  Logic.term ->
  Logic.term

val make_validity_with_assumptions :
  t ->
  ?includes_invariants:bool ->
  ?includes_ranges:bool ->
  ?deep:bool ->
  Types.ty ->
  Logic.term ->
  Logic.term * Logic.term list

val ensure_validity_predicate : t -> Types.ty -> Logic.symbol

val ensure_contract_axiom :
  t -> Callee.definition -> Contracts.contract -> Logic.symbol -> Logic.symbol -> unit

val make_equality : t -> Types.ty -> Logic.term -> Logic.term -> Logic.term
val make_rank : t -> Types.ty -> Logic.term -> Logic.term
val ensure_sequence_axioms : t -> Types.ty -> unit
val ensure_model_axioms : t -> Types.ty -> unit
val make_sequence_extensionality : t -> Types.ty -> Logic.term -> Logic.term -> Logic.term
val make_power : t -> Logic.term -> Logic.term -> Logic.term
val make_log : t -> Logic.term -> Logic.term
val evaluate_constant : t -> Path.t -> Types.substitution -> Logic.term
val add_evaluated_constant : t -> Path.t -> unit
val list_evaluated_constants : t -> Path.t list
val ensure_assumed_laws : t -> unit
val assume_laws_for_bound : t -> trait:Types.trait_reference -> for_type:Types.ty -> unit
val add_axiom : t -> Logic.term -> unit
val define_term : t -> Logic.term -> Logic.term -> unit
val emit_once_potential : t -> Logic.term -> (unit -> unit) -> unit
val emit_once_method_cost : t -> Logic.symbol -> (unit -> unit) -> unit
val emit_once_callback_cost : t -> Logic.term -> (unit -> unit) -> unit
val ensure_potential_credit : t -> Logic.symbol -> unit

val eval_formula :
  t ->
  source:Env.source ->
  substitution:Types.substitution ->
  self:(Types.ty * Logic.term) option ->
  locals:(Locals.local * Types.ty * Logic.term) list ->
  result:Logic.term option ->
  binders:(Logic.symbol * Logic.sort * Logic.term) list ->
  Mir.formula ->
  Logic.term * Logic.term list

val note_unbounded_method_cost : t -> Logic.symbol -> Path.t -> self_type:Types.ty -> unit
val list_unbounded_method_costs : t -> Logic.term -> (Path.t * Types.ty) list
val note_recursive_cost_assumed : t -> unit
val count_recursive_costs_assumed : t -> int
val find_model_function : t -> Types.ty -> model:Types.ty -> (Logic.term -> Logic.term) option

val note_lambda_cost :
  t ->
  Logic.term ->
  captures:Core.local list ->
  assumes_recursive_costs:bool ->
  bounds:(Language.Metric.t * Logic.term) list ->
  unit

val find_lambda_cost : t -> Logic.term -> Language.Metric.t -> Logic.term option
val find_lambda_captures : t -> Logic.term -> Core.local list option
val lambda_assumes_recursive_costs : t -> Logic.term -> bool
val with_limiting : t -> Logic.symbol list -> (unit -> 'a) -> 'a

val apply_function_or_limited :
  t ->
  callee:Path.t ->
  type_arguments:Types.argument list ->
  sorts:Logic.sort list ->
  result_type:Types.ty ->
  Logic.symbol * bool

val set_induction_bound : t -> Logic.term option -> unit
val induction_bound : t -> Logic.term option

val find_law_induction_premise :
  t ->
  Contracts.clauses ->
  substitution:Types.substitution ->
  inputs:Logic.term list ->
  Logic.term option

type induction_premise_finder =
  callee:Path.t ->
  Contracts.clauses ->
  substitution:Types.substitution ->
  inputs:Logic.term list ->
  Logic.term option

val set_induction_premise : t -> induction_premise_finder -> unit
val find_induction_premise : t -> induction_premise_finder

type spec_call_checker =
  origin:Core.origin -> Callee.t -> (int * Types.ty * Logic.term) list -> Vc.check list

val set_check_spec_call : t -> spec_call_checker -> unit
val check_spec_call : t -> spec_call_checker
val note_undecided_condition : t -> Types.condition -> unit
val list_undecided_conditions : t -> Types.condition list

val eval_body_cost :
  t ->
  Language.Metric.t ->
  Path.t ->
  substitution:Types.substitution ->
  self_type:Types.ty ->
  Logic.term option
