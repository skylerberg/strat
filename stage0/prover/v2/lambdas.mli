val emit_logic_link : Vc.builder -> Symbols.t -> Types.function_type -> Types.ty -> Logic.term -> unit

val generalize_spec_lambda :
  lower_statements:(Vc.builder -> Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  Vc.builder ->
  Places.context ->
  Store.t ->
  body_index:int ->
  captures:(Core.local * Types.ty * Logic.term * bool) list ->
  lam_ty:Types.ty ->
  lam_term:Logic.term ->
  unit

val verify_lambda :
  lower_statements:(Vc.builder -> Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  Vc.builder ->
  Places.context ->
  Store.t ->
  body_index:int ->
  captures:(Core.local * Types.ty * Logic.term * bool) list ->
  lam_ty:Types.ty ->
  lam_term:Logic.term ->
  cb_opt:(Contracts.clauses * Types.substitution * (int * Logic.term) list * Mir.callback) option ->
  lam_origin:Core.origin ->
  unit

val verify_function_ref :
  Vc.builder ->
  Places.context ->
  path:Path.t ->
  instantiation:Types.instantiation ->
  fn_ty:Types.ty ->
  fn_val:Logic.term ->
  cb_opt:(Contracts.clauses * Types.substitution * (int * Logic.term) list * Mir.callback) option ->
  check_escaping:bool ->
  origin:Core.origin ->
  unit

val verify_callback_arguments :
  lower_statements:(Vc.builder -> Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  Vc.builder ->
  Places.context ->
  Store.t ->
  Callee.t ->
  Store.passed_arg list ->
  arg_origins:Core.origin option list ->
  call_origin:Core.origin ->
  unit

val check_escaping_callback :
  Vc.builder ->
  Places.context ->
  Store.t ->
  term:Logic.term ->
  fn_ty:Types.ty ->
  unit

val check_impl_contract :
  Vc.builder ->
  Spec.runner ->
  source:Env.source ->
  substitution:Types.substitution ->
  store:Store.t ->
  parameter:string ->
  function_type:Types.function_type ->
  own:Mir.callback ->
  trait:(Store.callback_context * Mir.callback) option ->
  unit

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
