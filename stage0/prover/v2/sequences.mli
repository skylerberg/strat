type evaluated = { term : Logic.term; assumptions : Logic.term list; checks : Vc.check list }

type element_write = {
  term : Logic.term;
  bounds_checks : Vc.check list;
  update_assumptions : Logic.term list;
  invariant_checks : Vc.check list;
  invariant_assumptions : Logic.term list;
  valid_assumption : Logic.term;
}

val make_length : Theory.t -> Types.ty -> Logic.term -> Logic.term
val make_at : Theory.t -> Types.ty -> Logic.term -> Logic.term -> Logic.term
val make_range : Theory.t -> Types.ty -> Logic.term -> Logic.term -> Logic.term -> Logic.term
val model_of : Theory.t -> Types.ty -> Logic.term -> (Types.ty * Logic.term) option

val read_element :
  Theory.t ->
  source:Env.source ->
  origin:Core.origin ->
  is_ghost:bool ->
  Types.ty ->
  Logic.term ->
  Logic.term ->
  evaluated

val write_element :
  Theory.t ->
  source:Env.source ->
  origin:Core.origin ->
  Types.ty ->
  Logic.term ->
  Logic.term ->
  Logic.term ->
  element_write

val read_range :
  Theory.t ->
  source:Env.source ->
  origin:Core.origin ->
  is_ghost:bool ->
  Types.ty ->
  Logic.term ->
  Logic.term ->
  Logic.term option ->
  evaluated

val write_range :
  Theory.t ->
  source:Env.source ->
  origin:Core.origin ->
  Types.ty ->
  Logic.term ->
  Logic.term ->
  Logic.term option ->
  Logic.term ->
  evaluated

val make_empty_sum_axiom : Theory.t -> Types.ty -> Logic.term -> Logic.term

val make_append_axioms :
  Theory.t -> Types.ty -> Logic.term -> Logic.term -> Logic.term -> Logic.term list

val build_array : Theory.t -> Types.ty -> Logic.term list -> Logic.term * Logic.term list
val eval_literal : Theory.t -> Language.Literal.t -> Types.ty -> Logic.term * Logic.term list

val eval_map :
  Theory.t ->
  source:Env.source ->
  origin:Core.origin ->
  Types.ty ->
  (Logic.term * Logic.term * Core.origin) list ->
  evaluated

val eval_buffer_intrinsic :
  Theory.t ->
  source:Env.source ->
  origin:Core.origin ->
  Intrinsic.buffer ->
  Types.argument list ->
  Types.ty ->
  Logic.term list ->
  evaluated

val eval_runtime_intrinsic :
  Theory.t ->
  source:Env.source ->
  origin:Core.origin ->
  Intrinsic.runtime ->
  Types.ty ->
  Logic.term list ->
  evaluated
