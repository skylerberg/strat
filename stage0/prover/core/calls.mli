val apply_call :
  State.symbolic_state ->
  Invocation.site ->
  Callee.t ->
  through:(Types.ty * Logic.term) option ->
  State.passed list ->
  (State.symbolic_state * Logic.term) option
