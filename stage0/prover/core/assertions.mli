val check_assertion :
  ?check:Catalog.Ghost.generated_check ->
  State.symbolic_state ->
  origin:Source.origin ->
  bit_vector:((Mir.source_local * Types.ty) list * (State.symbolic_state -> Logic.term)) option ->
  Logic.term ->
  unit
