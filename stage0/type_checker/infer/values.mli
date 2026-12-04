val check_string_literal :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  Syntax.expression ->
  Syntax.string_literal ->
  Types.ty

val check_tuple_literal :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  Syntax.expression ->
  Syntax.expression list ->
  Types.ty

val check_list_literal :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  Syntax.expression ->
  Syntax.expression list ->
  Types.ty

val check_map_literal :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  Syntax.expression ->
  (Syntax.expression * Syntax.expression) list ->
  Types.ty

val check_lambda :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  Syntax.expression ->
  Syntax.lambda_parameter list ->
  Syntax.modified_capture list ->
  Syntax.block ->
  Types.ty

val check_if :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  Syntax.expression ->
  Syntax.block ->
  Syntax.block option ->
  Types.ty

val check_block :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  Syntax.block ->
  Types.ty

val match_ :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  Syntax.expression list ->
  Syntax.arm list ->
  Types.ty

val check_collection_element :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  quantifier:Syntax.expression ->
  Syntax.expression ->
  Types.ty
