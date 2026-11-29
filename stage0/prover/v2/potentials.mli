type buffer = {
  kind : Language.Builtin_type.t;
  element : Types.ty;
  model_of : Logic.term -> Logic.term;
}

val make_held_potential : Types.ty -> Logic.term -> Logic.term
val make_buffer_slack : Types.ty -> Logic.term -> Logic.term
val make_sequence_sum : Types.ty -> Logic.term -> Logic.term -> Logic.term
val find_buffer : Theory.t -> Types.ty -> buffer option
val find_declared_element : Types.ty -> erased:Types.ty -> Types.ty
val has_declared_potential : Env.t -> Types.ty -> bool
val has_potential : Theory.t -> ?seen:Types.ty list -> Types.ty -> bool
val may_hold_potential : Theory.t -> Types.ty -> bool
val compute_declared_potential : Theory.t -> Types.ty -> Logic.term -> Logic.term

val compute_potential :
  Theory.t ->
  ?bound:Logic.symbol list ->
  ?seen:Types.ty list ->
  Types.ty ->
  Logic.term ->
  Logic.term

val compute_elements_potential : Theory.t -> Types.ty -> Logic.term -> Logic.term

val compute_arguments_potential_change :
  Theory.t ->
  (int * Language.Mode.t * Types.ty * Logic.term) list ->
  changed:(int * Logic.term) list ->
  Logic.term

val compute_call_potential_change :
  Theory.t ->
  (int * Language.Mode.t * Types.ty * Logic.term) list ->
  changed:(int * Logic.term) list ->
  result_type:Types.ty ->
  result:Logic.term ->
  Logic.term

val assume_element_potential_change :
  Theory.t ->
  Types.ty ->
  before:Logic.term ->
  after:Logic.term ->
  replaced:Logic.term ->
  written:Logic.term ->
  Vc.block

val keeps_potential : Intrinsic.operation -> bool
