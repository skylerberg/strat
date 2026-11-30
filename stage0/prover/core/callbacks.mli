val check_impl_contract :
  State.t ->
  parameter:string ->
  function_type:Types.function_type ->
  own:Mir.callback ->
  trait:(State.callback_context * Mir.callback) option ->
  unit

val check_escaping_callback : State.t -> Logic.term -> unit

val lower_function_value_assign :
  State.t ->
  target:Mir.place ->
  path:Path.t ->
  instantiation:Types.instantiation ->
  is_argument:bool ->
  rvalue:Mir.rvalue ->
  origin:Core.origin ->
  State.outcome

val lower_lambda_assign :
  State.t ->
  target:Mir.place ->
  body_index:int ->
  captures:Mir.capture list ->
  is_argument:bool ->
  origin:Core.origin ->
  State.outcome

val verify_callback_arguments :
  State.t ->
  Callee.t ->
  State.passed_arg list ->
  arg_origins:Core.origin option list ->
  call_origin:Core.origin ->
  unit

val apply_indirect :
  State.t ->
  callee_place:Mir.place option ->
  callee_term:Logic.term ->
  fn_ty:Types.ty ->
  values:State.passed_arg list ->
  origin:Core.origin ->
  result_type:Types.ty ->
  declared_result_type:Types.ty ->
  State.t * Logic.term
