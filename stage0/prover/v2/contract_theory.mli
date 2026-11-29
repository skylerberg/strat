val axioms_for_limited_link : Logic.symbol -> Logic.symbol -> Logic.sort list -> Logic.term

val find_law_induction_premise :
  Env.t ->
  induction_bound:Logic.term option ->
  make_rank:(Types.ty -> Logic.term -> Logic.term) ->
  Contracts.clauses ->
  substitution:Types.substitution ->
  inputs:Logic.term list ->
  Logic.term option

val needs_can_call : Env.t -> Callee.definition -> Contracts.contract -> bool

val axioms_for_contract :
  Env.t ->
  declare:(Logic.declaration -> unit) ->
  eval_formula:Validity_theory.formula_evaluator ->
  make_validity:(Types.ty -> Logic.term -> Logic.term) ->
  make_rank:(Types.ty -> Logic.term -> Logic.term) ->
  induction_bound:Logic.term option ->
  find_induction_premise:
    (callee:Path.t ->
    Contracts.clauses ->
    substitution:Types.substitution ->
    inputs:Logic.term list ->
    Logic.term option) ->
  note_undecided:(Types.condition -> unit) ->
  Callee.definition ->
  Contracts.contract ->
  Logic.symbol ->
  Logic.symbol ->
  Logic.term list * Logic.term list

val axioms_for_trait_laws :
  Env.t ->
  eval_formula:Validity_theory.formula_evaluator ->
  with_limiting:
    (Logic.symbol list ->
    (unit -> Logic.term option * Logic.term list) ->
    Logic.term option * Logic.term list) ->
  make_validity:(Types.ty -> Logic.term -> Logic.term) ->
  make_rank:(Types.ty -> Logic.term -> Logic.term) ->
  ?below:Logic.term ->
  trait:Types.trait_reference ->
  for_type:Types.ty ->
  unit ->
  Logic.term list

val list_law_holes_for_bound :
  Env.t ->
  trait:Types.trait_reference ->
  for_type:Types.ty ->
  (Resolve.Names.key * Obligation.location) list

val list_bound_law_requests :
  Env.t ->
  induction_bound:Logic.term option ->
  trait:Types.trait_reference ->
  for_type:Types.ty ->
  (Types.trait_reference * Types.ty * Logic.term option * bool) list

val list_assumed_bounds : Env.t -> (Types.trait_reference * Types.ty) list
