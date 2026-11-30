val make_callee :
  Signatures.t ->
  Interface.Lookups.t ->
  list_bounds:Interface.Properties.Bounds.t ->
  Core.operand Shared_types.target ->
  Core.callee

val make_call :
  Signatures.t ->
  Interface.Lookups.t ->
  list_bounds:Interface.Properties.Bounds.t ->
  callee:Core.operand Shared_types.target ->
  arguments:Core.argument list ->
  lends:Language.Mode.t option ->
  Core.call
