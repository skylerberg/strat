val check_assertion :
  State.frame ->
  origin:Source.origin ->
  bit_vector:((Mir.source_local * Types.ty) list * (State.frame -> Logic.term)) option ->
  Logic.term ->
  unit
