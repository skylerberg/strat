type extra =
  | Result_value
  | Visited_value
  | Callee_cost_term of { metric : Language.Metric.t; callee : Mir.operand Mir.target }
  | Callback_cost_term of { metric : Language.Metric.t; function_value : Mir.operand }

type parameterized = { formula : Mir.formula; extras : extra list }

val parameterize : Mir.formula -> parameterized
val reads_a_parameter : Mir.formula -> bool
val evaluate : function_:int -> base:Term.t list -> extras:Model.charge list -> Model.charge
val substitute : Mir.formula -> (extra -> Mir.rvalue option) -> Mir.formula option

val extend :
  Mir.formula ->
  type_:Types.ty ->
  (compute:(Types.ty -> Mir.rvalue -> Mir.operand) -> Mir.operand -> Mir.operand) ->
  Mir.formula option
