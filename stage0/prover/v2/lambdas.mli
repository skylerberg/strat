val verify_lambda :
  lower_statements:
    (Lower_state.context -> Store.t -> Mir.statement list -> Vc.block * Lower_state.outcome) ->
  Lower_state.context ->
  Store.t ->
  body_index:int ->
  captures:(Core.local * Types.ty * Logic.term * bool) list ->
  lam_ty:Types.ty ->
  lam_term:Logic.term ->
  cb_opt:(Contracts.clauses * Types.substitution * (int * Logic.term) list * Mir.callback) option ->
  lam_origin:Core.origin ->
  Vc.block

val verify_function_ref :
  Lower_state.context ->
  path:Path.t ->
  instantiation:Types.instantiation ->
  fn_ty:Types.ty ->
  fn_val:Logic.term ->
  cb_opt:(Contracts.clauses * Types.substitution * (int * Logic.term) list * Mir.callback) option ->
  origin:Core.origin ->
  Vc.block

val verify_callback_arguments :
  lower_statements:
    (Lower_state.context -> Store.t -> Mir.statement list -> Vc.block * Lower_state.outcome) ->
  Lower_state.context ->
  Store.t ->
  Callee.t ->
  Mir.call ->
  Calls.passed list ->
  Vc.block

val lower_indirect_call :
  Lower_state.context ->
  Store.t ->
  callee:Callee.t ->
  callee_op:Mir.operand ->
  origin:Core.origin ->
  result_type:Types.ty ->
  declared_result_type:Types.ty ->
  Calls.passed list ->
  Vc.block * Store.t * Logic.term
