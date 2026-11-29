val verify_function_ref :
  Vc.builder ->
  Places.context ->
  path:Path.t ->
  instantiation:Types.instantiation ->
  fn_ty:Types.ty ->
  fn_val:Logic.term ->
  cb_opt:Callbacks.expected option ->
  check_escaping:bool ->
  origin:Core.origin ->
  unit

val lower_assign :
  Vc.builder ->
  Places.context ->
  Store.t ->
  target:Mir.place ->
  path:Path.t ->
  instantiation:Types.instantiation ->
  is_argument:bool ->
  rvalue:Mir.rvalue ->
  origin:Core.origin ->
  Places.outcome

val lower_indirect_call :
  Vc.builder ->
  Places.context ->
  Store.t ->
  callee_term:Logic.term ->
  fn_ty:Types.ty ->
  values:Store.passed_arg list ->
  origin:Core.origin ->
  result_type:Types.ty ->
  declared_result_type:Types.ty ->
  Store.t * Logic.term
