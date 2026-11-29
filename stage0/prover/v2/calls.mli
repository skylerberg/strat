val assert_type_invariant :
  ?deep:bool ->
  Vc.builder ->
  Spec.runner ->
  Store.t ->
  location:Obligation.location ->
  moment:Catalog.Prover.invariant_moment ->
  Types.ty ->
  Logic.term ->
  Store.t

val check_argument_invariants :
  Vc.builder ->
  Spec.runner ->
  Store.t ->
  location:Obligation.location ->
  Store.passed_arg list ->
  Store.t

val havoc_mut :
  Vc.builder ->
  Places.context ->
  Store.t ->
  Store.passed_arg list ->
  list_modified:(int -> Types.modified list option) ->
  Store.t * Places.pending_write * (int * Logic.term) list

val finish_lends : Vc.builder -> Places.context -> Store.t -> Store.active_lend list -> Store.t

val apply :
  Vc.builder ->
  Places.context ->
  ?is_recursive:bool ->
  ?arg_origins:Core.origin option list ->
  Store.t ->
  origin:Core.origin ->
  result_type:Types.ty ->
  declared_result_type:Types.ty ->
  Callee.t ->
  Store.passed_arg list ->
  Store.t * Logic.term

val apply_lend :
  Vc.builder ->
  Places.context ->
  ?is_recursive:bool ->
  Store.t ->
  origin:Core.origin ->
  part_key:Locals.local ->
  part_type:Types.ty ->
  declared_part_type:Types.ty ->
  mode:Language.Mode.t ->
  Callee.t ->
  Store.passed_arg list ->
  Store.t * Logic.term
