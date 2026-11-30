val of_definition : is_specification:bool -> origin:Core.origin -> Core.definition -> Mir.t option
val of_expression : Core.expression -> Mir.t

val of_clause :
  ?is_executable:bool -> parameters:Core.parameter list -> Core.expression -> Mir.formula

val of_specification : entry_locals:Core.local list -> Core.expression -> Mir.formula

val of_law_statement :
  entry_locals:Core.local list -> origin:Core.origin -> Core.block -> Mir.formula
