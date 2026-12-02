type owner = Named_function of Path.t | Function_value of Logic.term | Loop_clause of Path.t
type reference = { owner : owner; clause : int }

module Cost_expression : sig
  type t
  type cost_term_value = { atom : Logic.symbol; value : t }

  val equal : t -> t -> bool
  val zero : t
  val of_exact : Logic.term -> t
  val exact : t -> Logic.term
  val plus : t -> t -> t
  val times : t -> Logic.term -> t
  val most : t -> t -> t
  val positive_part : t -> t
  val from_term : Logic.term -> cost_term_value list -> t option
  val coefficient_count : t -> int
  val coefficients : t -> Logic.term list
  val aligned_coefficients : t -> template:t -> Logic.term list
  val with_coefficients : t -> Logic.term list -> t
end

type target =
  | Function_parameter of int
  | Capability of Path.t
  | Capability_method of Path.t * string

type resource = Time | Allocations | Allocated_bytes | Calls of target
type kind = Plain | Amortized

type shape =
  | Asymptotic of Cost_expression.t
  | At_most of Cost_expression.t
  | Exactly of Cost_expression.t

type bound = { resource : resource; kind : kind; shape : shape; condition : Types.condition }

val is_exact : shape -> bool
val domination_constant : reference -> Cost_expression.t

type callee_bound = { reference : reference; bound : bound }
type parameter = Explicit of int | Provider of Path.t

type call_reach =
  | Tracked of { is_call_of_target : bool; receiving_targets : target list }
  | Untracked

type target_reach = { counted : target; reach : call_reach }

type call_summary = {
  bounds : callee_bound list;
  is_in_cycle : bool;
  lent_or_transferred_parameters : parameter list;
  reaches : target_reach list;
}

type call_charge = { charge : Cost_expression.t option; spendable_parameters : parameter list }

val charge_call : kind -> resource -> call_summary -> call_charge

type ownership = { package : Path.package; has_public_fields : bool; has_published_bound : bool }
type visibility = Defined | Published | Hidden

val find_visibility : reader:Path.package -> ownership -> visibility

type plan = private { bound : bound; budget : Logic.term }

val plan_bound : bound -> plan option

module Path_cost : sig
  type t = {
    charged : Cost_expression.t;
    step_potential_change : Cost_expression.t;
    spendable_parameters : parameter list;
  }

  val zero : t
  val charge_steps : t -> Logic.term -> t
  val charge_call : t -> Cost_expression.t -> parameter list -> t
  val append : t -> t -> t
  val most : t -> t -> t
  val record_step_potential_change : t -> before:Cost_expression.t -> after:Cost_expression.t -> t
  val join : when_true:t -> when_false:t -> Logic.term -> t
  val since : t -> entry:t -> t
  val repeated : t -> Logic.term -> t
end

type parameter_potential = { parameter : parameter; entry_potential : Cost_expression.t }

type domination_goal =
  | Constant_charges_fit of Logic.term
  | All_charges_fit of Logic.term
  | No_constant_charges of Logic.term
  | Exact_charges_fit of Logic.term
  | Exact_charges_equal of Logic.term

type bound_error = Unreadable_potential of parameter list

val domination_for :
  plan -> Path_cost.t -> parameter_potential list -> (domination_goal list, bound_error) result

type potential_goal =
  | Coefficient_is_nonnegative of Logic.term
  | Published_bound_covers of Logic.term

val nonnegative_potential_goals : Cost_expression.t -> potential_goal list

val published_bound_goals :
  Cost_expression.t -> published_bound:Cost_expression.t -> potential_goal list

module For_testing : sig
  type monomial
  type comparison = Dominated | At_most_budget | Equal_to_budget

  val factor : reference -> monomial
  val offset : reference -> monomial
  val cycle_factor : monomial
  val multiply_monomials : monomial -> monomial -> monomial
  val coefficient : Cost_expression.t -> monomial -> Logic.term
  val count_monomials : Cost_expression.t -> int
  val minus : Cost_expression.t -> Cost_expression.t -> Cost_expression.t
  val of_monomial : monomial -> Logic.term -> Cost_expression.t
  val times_monomial : Cost_expression.t -> monomial -> Cost_expression.t

  val choose :
    Logic.term -> when_true:Cost_expression.t -> when_false:Cost_expression.t -> Cost_expression.t

  val constant_units : Cost_expression.t -> Logic.term
  val least : Cost_expression.t -> Cost_expression.t -> Cost_expression.t
  val charge_for : reference -> shape -> is_in_cycle:bool -> Cost_expression.t
  val budget : shape -> Logic.term
  val factor_witness : Logic.term
  val offset_witness : Logic.term

  val list_goals :
    comparison ->
    constant_units:Logic.term ->
    exact:Logic.term ->
    budget:Logic.term ->
    domination_goal list
end
