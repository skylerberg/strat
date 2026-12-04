val check_condition :
  check_expression:State.check_expression -> State.state -> State.env -> Syntax.expression -> unit

val require_integer :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  Syntax.expression ->
  subject:Catalog.Inference.integer_subject ->
  unit

val check_integer :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  Syntax.expression ->
  subject:Catalog.Inference.integer_subject ->
  unit

val check_measures :
  check_expression:State.check_expression ->
  State.state ->
  State.env ->
  Syntax.expression list ->
  unit

val check_cost :
  check_expression:State.check_expression -> State.state -> State.env -> Syntax.cost -> unit

val check_time_terminates : State.state -> Syntax.clause -> uses:Types.capability_set -> unit

val check_under_condition :
  State.state -> id:Syntax.id -> Syntax.condition -> (unit -> unit) -> unit
