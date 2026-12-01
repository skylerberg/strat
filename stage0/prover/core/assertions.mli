val check_assertion :
  State.symbolic_state ->
  origin:Source.origin ->
  bit_vector:((Mir.source_local * Types.ty) list * (State.symbolic_state -> Logic.term)) option ->
  Logic.term ->
  unit
