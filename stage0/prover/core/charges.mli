type promise = {
  counter : Costs.counter;
  clause : Mir.cost;
  written_in : Env.source;
  inherited : bool;
}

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
  | Without_contract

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
  ?enclosing:State.cost_tracker ->
  Env.t ->
  Symbols.t ->
  substitution:Types.substitution ->
  promises:promise list ->
  body:Mir.body option ->
  State.cost_tracker

val check_promise_amounts : State.t -> promise list -> output:Types.ty option -> unit

val check_promise :
  ?cited:Resolve.Names.key * Core.origin ->
  substitution:Types.substitution ->
  State.t ->
  promise ->
  at:State.t ->
  result:Logic.term option ->
  final_result:Logic.term option ->
  location:Obligation.location ->
  unit

val list_call_amounts : State.cost_tracker -> State.call_amount list
val count_recursive_costs_assumed : State.cost_tracker -> int
val declare_bounded_amount : State.t -> Logic.term -> Logic.term
val declare_unknown_amount : State.t -> Costs.counter -> Logic.term
val spend_step : State.t -> State.t
val spend_construction : State.t -> Types.ty -> string option -> State.t
val spend_declared_potential : State.t -> Types.ty -> Logic.term -> State.t

val spend_enclosing_change :
  before:State.t ->
  after:State.t ->
  (Logic.term * Mir.place) list ->
  place_type:(State.t -> Mir.place -> Types.ty) ->
  read:(State.t -> Mir.place -> Logic.term) ->
  State.t

val spend_forgotten : (Locals.local * Types.ty) list -> before:State.t -> after:State.t -> State.t
val spend_provided : State.t -> Logic.term Lazy.t -> State.t

val spend_copy :
  ?literal:Language.Literal.t -> State.t -> declared:Types.ty -> Logic.term -> State.t

val spend_wait_for_tasks : State.t -> State.t
val spend_call : State.t -> Callee.t -> State.passed_arg list -> call_kind -> State.t

val spend_indirect_call :
  State.t ->
  location:Obligation.location ->
  Types.function_type ->
  Logic.term ->
  State.passed_arg list ->
  changed:(int * Logic.term) list ->
  result_type:Types.ty ->
  result:Logic.term ->
  State.t

val spend_intrinsic :
  State.t ->
  Intrinsic.operation ->
  State.passed_arg list ->
  changed:(int * Logic.term) list ->
  result_type:Types.ty ->
  result:Logic.term ->
  State.t
