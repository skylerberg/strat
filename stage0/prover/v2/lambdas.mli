val bind_callback_inputs :
  Spec.context ->
  Core.local list ->
  (Types.ty * Logic.term * Logic.term option) list ->
  use_exit:bool ->
  Spec.context

val make_callback_ensures_term :
  Logic.term ->
  Logic.sort ->
  (Language.Mode.t * Types.ty * Logic.term * Logic.term option) list ->
  Types.ty ->
  Logic.term ->
  Logic.term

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
