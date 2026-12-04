val check_call :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  Syntax.expression ->
  Syntax.expression ->
  Syntax.argument list ->
  Types.ty
