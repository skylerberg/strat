val zero : Logic.term

type target = Through of Logic.term | Capability of Path.t | Capability_method of Path.t * string
type resource = Metric of Language.Metric.t | Calls of target
type counting = Units | At_most | Exactly
type counter = { resource : resource; counting : counting; amortized : bool }

type charge = {
  amount : Cost_bounds.Cost_expression.t;
  spendable_parameters : Cost_bounds.parameter list;
}

val make_exact_charge : Logic.term -> charge
val list_cost_terms : Cost_bounds.Path_cost.t -> Logic.term list
val is_cost_zero : Cost_bounds.Path_cost.t -> bool
val with_charged_exact : Cost_bounds.Path_cost.t -> Logic.term -> Cost_bounds.Path_cost.t
val without_exact_part : Cost_bounds.Cost_expression.t -> Cost_bounds.Cost_expression.t

val find_cost_since :
  Cost_bounds.Path_cost.t -> entry:Cost_bounds.Path_cost.t -> Cost_bounds.Path_cost.t

val convert_metric : Language.Metric.t -> Cost_bounds.resource
val convert_kind : amortized:bool -> Cost_bounds.kind

val make_bound :
  resource:Cost_bounds.resource ->
  counter ->
  Logic.term ->
  condition:Types.condition ->
  Cost_bounds.bound

type goal_formula = { goal : Catalog.Prover.cost_goal; formula : Logic.term }

val read_potential_goal_formula : Cost_bounds.potential_goal -> Logic.term

val list_domination_formulas :
  Cost_bounds.plan option ->
  Cost_bounds.Path_cost.t ->
  Cost_bounds.parameter_potential list ->
  goal_formula list

val least_amount : resource -> Logic.term
val make_conditional_amount : Logic.term -> Logic.term -> Logic.term
val make_operand_counter : Language.Metric.t -> counter
val classify_counting : Mir.cost -> counting
val find_resource : Mir.cost -> locals:Logic.term Locals.t -> resource option
val is_same_resource : Mir.cost -> locals:Logic.term Locals.t -> counter -> bool

val list_stated_bounds :
  Types.cost list -> Language.Metric.t -> amortized:bool -> Types.cost_bound list

val find_stated_operand : Types.cost list -> Language.Metric.t -> Logic.term option
val reduce_constants : Logic.term -> Logic.term

val find_cost_bound :
  varies:(Logic.term -> bool) -> facts:Logic.term list -> Logic.term -> Logic.term option

val list_unbounded_parts :
  varies:(Logic.term -> bool) -> facts:Logic.term list -> Logic.term -> Logic.term list

val mentions_part : part:Logic.term -> Logic.term -> bool

val list_upper_bounds :
  varies:(Logic.term -> bool) -> facts:Logic.term list -> Logic.term -> Logic.term list

val mentions_potential : Logic.term -> bool
