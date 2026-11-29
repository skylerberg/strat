type formula_evaluator =
  source:Env.source ->
  substitution:Types.substitution ->
  self:(Types.ty * Logic.term) option ->
  locals:(Locals.local * Types.ty * Logic.term) list ->
  result:Logic.term option ->
  binders:(Logic.symbol * Logic.sort * Logic.term) list ->
  Mir.formula ->
  Logic.term * Logic.term list

val expand_validity :
  Env.t ->
  eval_formula:formula_evaluator ->
  on_valid_predicate:(Types.ty -> unit) ->
  validating:Types.ty list ->
  includes_invariants:bool ->
  includes_ranges:bool ->
  deep:bool ->
  binders:(Logic.symbol * Logic.sort * Logic.term) list ->
  Types.ty ->
  Logic.term ->
  Logic.term * Logic.term list

val axioms_for_valid :
  Env.t ->
  eval_formula:formula_evaluator ->
  on_valid_predicate:(Types.ty -> unit) ->
  Types.ty ->
  Logic.term list

val find_written_equal :
  Env.t ->
  declare:(Logic.declaration -> unit) ->
  Types.ty ->
  Logic.term ->
  Logic.term ->
  Logic.term option

val axioms_for_derived_equality :
  Env.t ->
  make_equality:(Types.ty -> Logic.term -> Logic.term -> Logic.term) ->
  Types.ty ->
  Logic.term list
