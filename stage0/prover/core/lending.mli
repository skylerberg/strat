val holds_where_lent : Prover_tree.formula -> bool

val lend_part :
  State.symbolic_state ->
  Source.origin ->
  handed:Logic.term ->
  write_back:(State.symbolic_state -> Logic.term -> State.symbolic_state) ->
  State.lent_part * State.symbolic_state

val read_final_result : State.symbolic_state -> Logic.term
