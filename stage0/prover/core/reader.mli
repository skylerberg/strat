val read_formula :
  State.symbolic_state ->
  Prover_tree.formula ->
  arguments:Logic.term list ->
  State.symbolic_state * Logic.term

val read_body :
  State.symbolic_state -> lambdas:Prover_tree.body array -> Prover_tree.body -> State.body_exits
