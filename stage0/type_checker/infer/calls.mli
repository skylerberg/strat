val check_arguments_alone :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  Syntax.argument list ->
  Types.ty ->
  Types.ty

val check_function_value_call :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  Syntax.expression ->
  Syntax.expression ->
  Syntax.argument list ->
  Types.ty

val check_argument :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  Syntax.expression ->
  Types.parameter_info ->
  Language.Mode.t

val check_arguments :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  Argument_matching.site ->
  Syntax.expression ->
  Types.parameter_info list ->
  declared:Types.parameter_info list ->
  flatten:(Types.ty -> Types.ty) ->
  Syntax.argument list ->
  has_receiver:bool ->
  (Tables.argument list * string list, Types.ty) result

val check_record_update :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  Syntax.expression ->
  Syntax.expression ->
  Syntax.update list ->
  Types.ty
