type extra =
  | Result_value
  | Visited_value
  | Callee_cost_term of { metric : Language.Metric.t; callee : Mir.operand Mir.target }
  | Callback_cost_term of { metric : Language.Metric.t; function_value : Mir.operand }

type parameterized = { formula : Mir.formula; read_parameters : int list; extras : extra list }
type clause_function = { function_ : int; read_parameters : int list; extras : extra list }

val parameterize : Mir.formula -> parameterized
val reads_a_parameter : Mir.formula -> bool
val list_integers : Mir.formula -> Z.t list
val list_code_integers : Mir.t -> Z.t list
val evaluate : clause_function -> base:Term.t list -> extras:Model.charge list -> Model.charge
val substitute : Mir.formula -> (extra -> Mir.rvalue option) -> Mir.formula option

val extend :
  Mir.formula ->
  type_:Types.ty ->
  (compute:(Types.ty -> Mir.rvalue -> Mir.operand) -> Mir.operand -> Mir.operand) ->
  Mir.formula option
