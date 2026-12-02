type lambda_bound

val count_recursive_costs_assumed : Query.t -> int
val note_recursive_cost_assumed : Query.t -> unit
val note_unbounded_method_cost : Query.t -> Logic.symbol -> Path.t -> self_type:Types.ty -> unit
val list_unbounded_method_costs : Query.t -> Logic.term list -> (Path.t * Types.ty) list
val find_lambda_captures : Query.t -> Logic.term -> Mir.source_local list option
val assumes_recursive_costs : Query.t -> Logic.term -> bool

val read_lambda_cost :
  Query.t -> Logic.term -> Language.Metric.t -> Cost_bounds.Cost_expression.t option

val lookup_spent : State.symbolic_state -> Costs.counter -> Cost_bounds.Path_cost.t
val read_condition : State.symbolic_state -> Costs.counter -> Types.condition
val spend : State.symbolic_state -> (Costs.counter -> Logic.term) -> State.symbolic_state
val declare_unknown_amount : State.symbolic_state -> Costs.counter -> Logic.term

val spend_charges :
  State.symbolic_state ->
  ?note:(Costs.counter -> Costs.charge -> unit) ->
  (Costs.counter -> Costs.charge) ->
  State.symbolic_state

val counts_metric : State.symbolic_state -> bool

val record_potential_change :
  State.symbolic_state ->
  before:Cost_bounds.Cost_expression.t ->
  after:Cost_bounds.Cost_expression.t ->
  State.symbolic_state

val find_cost_since :
  State.symbolic_state -> entry:State.symbolic_state -> Costs.counter -> Cost_bounds.Path_cost.t

val spend_quantifier :
  State.symbolic_state ->
  count:Logic.term ->
  mark:Query.mark ->
  bound:Logic.symbol ->
  before:State.symbolic_state ->
  after:State.symbolic_state ->
  State.symbolic_state

val enter_body :
  State.symbolic_state ->
  (Costs.counter * Types.condition) list ->
  body:Mir.body option ->
  State.symbolic_state

type lambda_counters

val enter_lambda :
  State.symbolic_state -> Types.function_type -> Mir.body -> lambda_counters * State.symbolic_state

val check_lambda_exits :
  Query.t ->
  lambda_counters ->
  State.symbolic_state list ->
  Obligation.location ->
  type_:Types.ty ->
  mark:Query.mark ->
  (Language.Metric.t * lambda_bound) list

val has_another_cost :
  Query.t ->
  Logic.term ->
  captures:Mir.source_local list ->
  bounds:(Language.Metric.t * lambda_bound) list ->
  bool

val note_lambda :
  State.symbolic_state ->
  lambda_counters ->
  Logic.term ->
  captures:Mir.source_local list ->
  bounds:(Language.Metric.t * lambda_bound) list ->
  unit
