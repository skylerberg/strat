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
  cb_opt:Callbacks.expected option ->
  lam_origin:Core.origin ->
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
