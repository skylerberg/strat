val of_definition :
  is_specification:bool -> origin:Core.origin -> Core.definition -> Prover_tree.t option

val of_expression : Core.expression -> Prover_tree.t

val of_clause :
  ?is_executable:bool -> parameters:Core.parameter list -> Core.expression -> Prover_tree.formula

val of_specification : entry_locals:Core.local list -> Core.expression -> Prover_tree.formula

val of_law_statement :
  entry_locals:Core.local list -> origin:Core.origin -> Core.block -> Prover_tree.formula
