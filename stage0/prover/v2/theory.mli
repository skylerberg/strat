type t

type formula_evaluator =
  t ->
  source:Env.source ->
  substitution:Types.substitution ->
  self:(Types.ty * Logic.term) option ->
  locals:(Locals.local * Types.ty * Logic.term) list ->
  result:Logic.term option ->
  binders:(Logic.symbol * Logic.sort * Logic.term) list ->
  Mir.formula ->
  Logic.term * Logic.term list

val create : Env.t -> eval_formula:formula_evaluator -> t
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
