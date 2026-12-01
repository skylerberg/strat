val keeps_potential : Intrinsic.operation -> bool
val make_buffer_slack : Types.ty -> Logic.term -> Logic.term

val havoc_modified_parts :
  State.symbolic_state -> Types.ty -> Logic.term -> Types.modified list -> Logic.term option

val find_sequence_element : State.symbolic_state -> Types.ty -> Types.ty

val read_sequence_element :
  State.symbolic_state ->
  Types.ty ->
  Logic.term ->
  Logic.term ->
  node:Mir.node ->
  origin:Source.origin ->
  Logic.term

val write_sequence_element :
  State.symbolic_state -> Types.ty -> Logic.term -> Logic.term -> Logic.term -> Logic.term

val write_sequence_range :
  State.symbolic_state ->
  Types.ty ->
  Logic.term ->
  start:Logic.term ->
  stop:Logic.term ->
  range_type:Types.ty ->
  Logic.term ->
  Logic.term

val apply_range :
  State.symbolic_state ->
  node:Mir.node ->
  Invocation.site ->
  base_type:Types.ty ->
  collection:Logic.term ->
  low:Logic.term ->
  high:Logic.term option ->
  State.symbolic_state * Logic.term * Logic.term * Logic.term

val make_buffer_capacity : Types.ty -> Logic.term -> Logic.term
val make_buffer_model : Language.Builtin_type.t -> Types.ty -> Logic.term -> Logic.term
val measure_type : Types.ty -> Types.function_type
val make_sequence_sum : Types.ty -> Logic.term -> Logic.term -> Logic.term
val make_empty_sequence : State.symbolic_state -> Types.ty -> Logic.term
val append_element : State.symbolic_state -> Types.ty -> Logic.term -> Logic.term -> Logic.term

val translate_intrinsic :
  State.symbolic_state ->
  site:Invocation.site ->
  Intrinsic.operation ->
  Types.ty list ->
  State.passed list ->
  changed:Logic.term list ->
  Types.ty ->
  Logic.term
