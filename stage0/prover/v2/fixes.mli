val add_requires :
  ?premise:Logic.term ->
  ?requires_being_read:Core.origin ->
  Theory.t ->
  Catalog.Prover.required list ->
  Catalog.Prover.fix list

val attach_premise :
  Theory.t -> premise:Logic.term -> Catalog.Prover.fix list -> Catalog.Prover.fix list

val place_before_requires :
  Env.t -> Core.origin -> Catalog.Prover.fix list -> Catalog.Prover.fix list

val find_goal_code : Theory.t -> Logic.term -> Catalog.Code.t option
val make_uses_fix : Env.t -> Types.capability -> Catalog.Prover.fix list
val find_parameter_code : Theory.t -> source:Env.source -> Logic.term -> Catalog.Code.t option
val make_comparison : Catalog.Code.t -> Language.Comparison.t -> Catalog.Code.t -> Catalog.Code.t

val make_range_fix :
  Theory.t -> source:Env.source -> Types.ty -> Logic.term -> Catalog.Prover.fix list

val make_overflow_fix :
  Theory.t ->
  source:Env.source ->
  Types.ty ->
  Intrinsic.scalar ->
  Logic.term ->
  Logic.term ->
  Logic.term ->
  Catalog.Prover.fix list

val make_division_overflow_fix :
  Theory.t -> source:Env.source -> Types.ty -> Logic.term -> Logic.term -> Catalog.Prover.fix list

val make_negation_fix :
  Theory.t -> source:Env.source -> Types.ty -> Logic.term -> Catalog.Prover.fix list

val list_type_names : Types.substitution -> (string * Types.ty) list

val list_required_fixes :
  Theory.t ->
  source:Env.source ->
  Contracts.clauses ->
  Mir.requirement ->
  Logic.term ->
  (int * Logic.term) list ->
  type_names:(string * Types.ty) list ->
  Catalog.Prover.fix list
