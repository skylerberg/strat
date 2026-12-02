val has_potential : State.environment -> Query.t -> Types.ty -> bool
val record_callee_cost_value : Query.t -> Logic.symbol -> Cost_bounds.Cost_expression.t -> unit
val read_cost_expression : Query.t -> Logic.term -> Cost_bounds.Cost_expression.t
val number_spendable_root : Query.t -> Locals.key -> declared_type:Types.ty -> int
val has_declared_potential : State.environment -> Types.ty -> bool

val evaluate_declared_potential :
  State.symbolic_state -> Types.ty -> Logic.term -> Cost_bounds.Cost_expression.t

val compute_potential :
  State.symbolic_state -> Types.ty -> Logic.term -> Cost_bounds.Cost_expression.t

val list_entry_potentials :
  State.symbolic_state -> Cost_bounds.Path_cost.t -> Cost_bounds.parameter_potential list

type buffer = {
  kind : Language.Builtin_type.t;
  element : Types.ty;
  model_of : Logic.term -> Logic.term;
}

val find_buffer : State.environment -> Query.t -> Types.ty -> buffer option
val find_declared_element : Types.ty -> erased:Types.ty -> Types.ty
