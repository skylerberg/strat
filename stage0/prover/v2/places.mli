type spec_state = {
  in_axiom : bool;
  result : Logic.term option;
  final_result : Logic.term option;
  binders : (Logic.symbol * Logic.sort * Logic.term) list;
  holds_when : Types.condition;
  evaluating_requires : Path.t list;
  limiting : Logic.symbol list;
  expected_sort : Logic.sort;
}

type exit_handlers = {
  on_return : Vc.builder -> Store.t -> Logic.term option -> Core.origin -> unit;
  on_yield :
    Vc.builder -> Store.t -> Language.Mode.t -> Logic.term -> Mir.yielded -> Core.origin -> unit;
  on_continue : Vc.builder -> Logic.term list -> Store.t -> unit;
}

type context = {
  runner : Spec.runner;
  lambda_costs : Charges.lambda_costs;
  source : Env.source;
  substitution : Types.substitution;
  is_ghost : bool;
  spec : spec_state option;
  lambdas : Mir.body array;
  callbacks : (Locals.local * string * Mir.callback) list;
  charges : Charges.tracker option;
  termination : Termination.t option;
  infos : Mir.local_info array;
  provided_mut : Mir.place list;
  path : Logic.term list;
  exits : exit_handlers;
}

type exit = { path : Logic.term list; store : Store.t }
type cancel_exit = { path : Logic.term list; winner : Mir.local; number : int; store : Store.t }
type outcome = { fallthrough : Store.t option; breaks : exit list; cancels : cancel_exit list }

type block_outcome = {
  value : (Store.t * Logic.term) option;
  breaks : exit list;
  cancels : cancel_exit list;
}

type pending_write

val no_exits : exit_handlers

val make_context :
  ?lambda_costs:Charges.lambda_costs ->
  ?is_ghost:bool ->
  ?spec:spec_state ->
  ?lambdas:Mir.body array ->
  ?callbacks:(Locals.local * string * Mir.callback) list ->
  ?charges:Charges.tracker ->
  ?termination:Termination.t ->
  ?exits:exit_handlers ->
  Spec.runner ->
  source:Env.source ->
  substitution:Types.substitution ->
  infos:Mir.local_info array ->
  context

val empty_pending_write : pending_write
val combine_pending_writes : pending_write list -> pending_write
val finalize_write : Vc.builder -> Store.t -> pending_write -> Store.t
val continue_with : Store.t -> outcome
val terminated : outcome
val empty_block_outcome : block_outcome
val guard_exits : Logic.term -> exit list -> exit list
val guard_cancels : Logic.term -> cancel_exit list -> cancel_exit list
val merge_exit_stores : (Logic.term * Store.t) list -> Store.t option
val resolve_aliases : context -> Store.t -> Mir.place -> (Logic.term * Mir.place) list

val note_element_access :
  Vc.builder ->
  context ->
  Store.t ->
  node:Core.id ->
  origin:Core.origin ->
  ?guard:Logic.term ->
  Store.access_region ->
  Store.t

val find_operand_origin : Mir.operand -> Core.origin option
val read_place : Vc.builder -> context -> Store.t -> Mir.place -> Logic.term
val read_place_recording : Vc.builder -> context -> Store.t -> Mir.place -> Store.t * Logic.term
val read_operand : Vc.builder -> context -> Store.t -> Mir.operand -> Logic.term
val read_operand_recording : Vc.builder -> context -> Store.t -> Mir.operand -> Store.t * Logic.term

val write_place_staged :
  Vc.builder -> context -> Store.t -> Mir.place -> Logic.term -> Store.t * pending_write

val write_place : Vc.builder -> context -> Store.t -> Mir.place -> Logic.term -> Store.t

val write_yielded :
  Vc.builder ->
  Spec.runner ->
  source:Env.source ->
  substitution:Types.substitution ->
  infos:Mir.local_info array ->
  Store.t ->
  Mir.yielded ->
  Logic.term ->
  Store.t

val record_place_accesses : Vc.builder -> context -> Store.t -> Mir.place -> Store.t

val expand_validity :
  Vc.builder ->
  Spec.runner ->
  includes_ranges:bool ->
  deep:bool ->
  Types.ty ->
  Logic.term ->
  Logic.term * Logic.term list

val extract_field_prefix : Mir.projection list -> string list
val collect_modified_parts : context -> Store.t -> Mir.block list -> (Locals.local * string list) list

val build_changed_parts :
  context -> Store.t -> (Locals.local * string list) list -> Loop_costs.changed_part list

val collect_preserved_invariants :
  context ->
  Store.t ->
  (Locals.local * string list) list ->
  (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list

val assume_preserved_invariants :
  Vc.builder ->
  context ->
  Store.t ->
  (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list ->
  unit

val assert_preserved_invariants :
  Vc.builder ->
  context ->
  Obligation.location ->
  Store.t ->
  (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list ->
  unit
