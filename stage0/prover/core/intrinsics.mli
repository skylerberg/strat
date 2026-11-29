val eval_buffer :
  Env.t ->
  Symbols.t ->
  source:Env.source ->
  origin:Core.origin ->
  Intrinsic.buffer ->
  Types.argument list ->
  Types.ty ->
  Logic.term list ->
  Vc.evaluated

val eval_runtime : Env.t -> Symbols.t -> Intrinsic.runtime -> Types.ty -> Vc.evaluated

val eval_libc_call :
  Env.t ->
  Symbols.t ->
  source:Env.source ->
  origin:Core.origin ->
  is_ghost:bool ->
  Libc.function_ ->
  Types.ty ->
  Logic.term list ->
  changed:Logic.term list ->
  Vc.evaluated
