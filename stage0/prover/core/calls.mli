val entries_of : State.passed_arg list -> (int * Logic.term) list

val assert_type_invariant :
  ?deep:bool ->
  State.t ->
  location:Obligation.location ->
  moment:Catalog.Prover.invariant_moment ->
  Types.ty ->
  Logic.term ->
  State.t

val check_argument_invariants :
  State.t -> location:Obligation.location -> State.passed_arg list -> State.t

val havoc_term :
  State.t -> label:string -> Types.modified list option -> Types.ty -> Logic.term -> Logic.term

val havoc_mut :
  State.t ->
  State.passed_arg list ->
  list_modified:(int -> Types.modified list option) ->
  State.t * Places.pending_write * (int * Logic.term) list

val apply :
  State.t ->
  ?is_recursive:bool ->
  ?arg_origins:Core.origin option list ->
  origin:Core.origin ->
  result_type:Types.ty ->
  declared_result_type:Types.ty ->
  Callee.t ->
  State.passed_arg list ->
  State.t * Logic.term

val apply_lend :
  State.t ->
  ?is_recursive:bool ->
  origin:Core.origin ->
  part_key:Locals.local ->
  part_type:Types.ty ->
  declared_part_type:Types.ty ->
  mode:Language.Mode.t ->
  Callee.t ->
  State.passed_arg list ->
  State.t * Logic.term

val finish_lends : State.t -> State.active_lend list -> State.t
val lower_dead_locals : State.t -> Mir.local list -> State.t
val eval_yielded : State.t -> Mir.yielded -> Logic.term
val write_yielded : State.t -> Mir.yielded -> Logic.term -> State.t
