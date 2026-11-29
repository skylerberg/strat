type passed = {
  position : int;
  mode : Language.Mode.t;
  type_ : Types.ty;
  declared_type : Types.ty;
  term : Logic.term;
}

type call_amount = {
  call : Catalog.Prover.quoted;
  callee : Path.t;
  states_cost : bool;
  counts_potential : bool;
  counter : Costs.counter;
  amount : Logic.term;
}

type promise = {
  counter : Costs.counter;
  clause : Mir.cost;
  written_in : Env.source;
  inherited : bool;
}

type tracker

val list_promises :
  Env.t ->
  Env.source ->
  Logic.term Locals.t ->
  Mir.cost list ->
  inherited:bool ->
  counts_provider_potential:bool ->
  promise list

val list_loop_counters :
  Env.t -> Logic.term Locals.t -> Mir.body -> (Costs.counter * Types.condition) list

val create_tracker :
  Theory.t ->
  substitution:Types.substitution ->
  locals:Logic.term Locals.t ->
  promises:promise list ->
  body:Mir.body option ->
  tracker

val list_call_amounts : tracker -> call_amount list
val theory : tracker -> Theory.t
val declare_bounded_amount : Theory.t -> Logic.term -> Vc.block * Logic.term
val declare_unknown_amount : Theory.t -> Costs.counter -> Vc.block * Logic.term
val spend_step : Store.t -> Store.t
val spend_construction : tracker -> Store.t -> Types.ty -> string option -> Store.t
val spend_declared_potential : tracker -> Store.t -> Types.ty -> Logic.term -> Store.t

val spend_enclosing_change :
  tracker ->
  before:Store.t ->
  after:Store.t ->
  (Logic.term * Mir.place) list ->
  place_type:(Store.t -> Mir.place -> Types.ty) ->
  read:(Store.t -> Mir.place -> Logic.term) ->
  Store.t

val spend_forgotten :
  tracker -> (Locals.local * Types.ty) list -> before:Store.t -> after:Store.t -> Store.t

val spend_provided : Store.t -> Logic.term Lazy.t -> Store.t

val spend_copy :
  ?literal:Language.Literal.t ->
  tracker ->
  Store.t ->
  declared:Types.ty ->
  Logic.term ->
  Vc.block * Store.t

val spend_wait_for_tasks : tracker -> Store.t -> Vc.block * Store.t

val spend_contract_call :
  tracker ->
  before:Store.t ->
  after:Store.t ->
  source:Env.source ->
  origin:Core.origin ->
  Callee.t ->
  Callee.definition ->
  Contracts.contract ->
  passed list ->
  changed:(int * Logic.term) list ->
  result:Logic.term ->
  result_type:Types.ty ->
  final:Logic.term option ->
  is_recursive:bool ->
  eval_clause:(Contracts.clauses -> Mir.formula -> Logic.term) ->
  Vc.block * Store.t

val spend_call_without_contract :
  tracker -> Store.t -> Callee.t -> passed list -> Vc.block * Store.t

val spend_derived_equality :
  tracker ->
  Store.t ->
  Callee.t ->
  passed list ->
  result_type:Types.ty ->
  result:Logic.term ->
  Vc.block * Store.t

val spend_indirect_call :
  tracker ->
  before:Store.t ->
  after:Store.t ->
  location:Obligation.location ->
  Types.function_type ->
  Logic.term ->
  passed list ->
  changed:(int * Logic.term) list ->
  result_type:Types.ty ->
  result:Logic.term ->
  Vc.block * Store.t

val spend_intrinsic :
  tracker ->
  Store.t ->
  Intrinsic.operation ->
  passed list ->
  changed:(int * Logic.term) list ->
  result_type:Types.ty ->
  result:Logic.term ->
  Vc.block * Store.t

val check_promise_amounts :
  Theory.t ->
  substitution:Types.substitution ->
  Store.t ->
  promise list ->
  output:Types.ty option ->
  Vc.block

val check_promise :
  ?cited:Resolve.Names.key * Core.origin ->
  Theory.t ->
  substitution:Types.substitution ->
  Store.t ->
  promise ->
  at:Store.t ->
  result:Logic.term option ->
  final_result:Logic.term option ->
  location:Obligation.location ->
  Vc.block
