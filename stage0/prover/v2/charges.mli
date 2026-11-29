type call_amount = {
  call : Catalog.Prover.quoted;
  callee : Path.t;
  states_cost : bool;
  counts_potential : bool;
  counter : Costs.counter;
  amount : Logic.term;
}

type lambda_costs

val create_lambda_costs : unit -> lambda_costs

val note_lambda_cost :
  lambda_costs ->
  Logic.term ->
  captures:Core.local list ->
  assumes_recursive_costs:bool ->
  bounds:(Language.Metric.t * Logic.term) list ->
  unit

val find_lambda_cost : lambda_costs -> Logic.term -> Language.Metric.t -> Logic.term option

type tracker

val create_tracker :
  Spec.runner ->
  lambda_costs:lambda_costs ->
  substitution:Types.substitution ->
  locals:Logic.term Locals.t ->
  promises:Cost_promises.promise list ->
  body:Mir.body option ->
  tracker

val list_call_amounts : tracker -> call_amount list
val runner : tracker -> Spec.runner
val count_recursive_costs_assumed : tracker -> int
val declare_bounded_amount : Vc.builder -> Symbols.t -> Logic.term -> Logic.term
val declare_unknown_amount : Vc.builder -> Symbols.t -> Costs.counter -> Logic.term
val spend_step : Store.t -> Store.t
val spend_construction : tracker -> Store.t -> Types.ty -> string option -> Store.t
val spend_declared_potential : Vc.builder -> tracker -> Store.t -> Types.ty -> Logic.term -> Store.t

val spend_enclosing_change :
  Vc.builder ->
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
  Vc.builder ->
  tracker ->
  Store.t ->
  declared:Types.ty ->
  Logic.term ->
  Store.t

val spend_wait_for_tasks : Vc.builder -> tracker -> Store.t -> Store.t

type call_kind =
  | Contract_call of {
      source : Env.source;
      origin : Core.origin;
      definition : Callee.definition;
      contract : Contracts.contract;
      changed : (int * Logic.term) list;
      result : Logic.term;
      result_type : Types.ty;
      final : Logic.term option;
      is_recursive : bool;
      eval_clause : Contracts.clauses -> Mir.formula -> Logic.term;
    }
  | Derived_equality of { result_type : Types.ty; result : Logic.term }
  | Without_contract

val spend_call :
  Vc.builder -> tracker -> Store.t -> Callee.t -> Store.passed_arg list -> call_kind -> Store.t

val spend_indirect_call :
  Vc.builder ->
  tracker ->
  Store.t ->
  location:Obligation.location ->
  Types.function_type ->
  Logic.term ->
  Store.passed_arg list ->
  changed:(int * Logic.term) list ->
  result_type:Types.ty ->
  result:Logic.term ->
  Store.t

val spend_intrinsic :
  Vc.builder ->
  tracker ->
  Store.t ->
  Intrinsic.operation ->
  Store.passed_arg list ->
  changed:(int * Logic.term) list ->
  result_type:Types.ty ->
  result:Logic.term ->
  Store.t
