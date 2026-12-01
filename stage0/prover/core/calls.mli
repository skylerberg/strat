type applied = {
  symbolic_state : State.symbolic_state;
  result : Logic.term;
  end_lend : (State.symbolic_state -> Logic.term -> State.symbolic_state) option;
}

val apply_call :
  State.symbolic_state ->
  Invocation.site ->
  Callee.t ->
  through:(Types.ty * Logic.term) option ->
  State.passed list ->
  (State.symbolic_state * Logic.term) option

val apply_lend :
  State.symbolic_state ->
  Invocation.site ->
  Callee.t ->
  through:(Types.ty * Logic.term) option ->
  State.passed list ->
  applied option
