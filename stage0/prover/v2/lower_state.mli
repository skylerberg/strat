type on_return = Store.t -> Logic.term option -> Core.origin -> Vc.block

type on_yield =
  Store.t ->
  Language.Mode.t ->
  Logic.term ->
  (Store.t -> Logic.term -> Vc.block * Store.t) option ->
  Core.origin ->
  Vc.block

type context = {
  theory : Theory.t;
  source : Env.source;
  substitution : Types.substitution;
  is_ghost : bool;
  derived_default_for : Types.ty option;
  lambdas : Mir.body array;
  callbacks : (Locals.local * string * Mir.callback) list;
  charges : Charges.tracker option;
  termination : Termination.t option;
  infos : Mir.local_info array;
  provided_mut : Mir.place list;
  on_return : on_return;
  on_yield : on_yield option;
  on_continue : (Store.t -> Vc.block) option;
}

type exit = { path : Logic.term list; store : Store.t }
type cancel_exit = { path : Logic.term list; winner : Mir.local; number : int; store : Store.t }

type outcome = {
  fallthrough : (Logic.term list * Store.t) option;
  breaks : exit list;
  continues : exit list;
  cancels : cancel_exit list;
}

type block_outcome = {
  value : (Logic.term list * Store.t * Logic.term) option;
  breaks : exit list;
  continues : exit list;
  cancels : cancel_exit list;
}

val continue_with : Store.t -> outcome
val terminated : outcome
val prepend_path : Logic.term list -> Logic.term list -> Logic.term list
val prepend_exits : Logic.term list -> exit list -> exit list
val guard_exits : Logic.term -> exit list -> exit list
val prepend_cancels : Logic.term list -> cancel_exit list -> cancel_exit list
val guard_cancels : Logic.term -> cancel_exit list -> cancel_exit list
val resolve_aliases : context -> Store.t -> Mir.place -> (Logic.term * Mir.place) list

val note_element_access :
  context ->
  Store.t ->
  node:Core.id ->
  origin:Core.origin ->
  ?guard:Logic.term ->
  Store.access_region ->
  Vc.block * Store.t

val read_root : context -> Store.t -> Mir.root -> Vc.block * Logic.term
val read_place : context -> Store.t -> Mir.place -> Vc.block * Logic.term
val write_place : context -> Store.t -> Mir.place -> Logic.term -> Vc.block * Store.t
val read_operand : context -> Store.t -> Mir.operand -> Vc.block * Logic.term
val find_operand_origin : Mir.operand -> Core.origin option
val make_passed_place : context -> Mir.place -> Calls.passed_place
val record_place_accesses : context -> Store.t -> Mir.place -> Vc.block * Store.t
val record_operand_accesses : context -> Store.t -> Mir.operand -> Vc.block * Store.t

val lower_rvalue :
  context ->
  Store.t ->
  Mir.rvalue ->
  origin:Core.origin ->
  result_type:Types.ty ->
  Vc.block * Store.t * Logic.term

val extract_field_prefix : Mir.projection list -> string list

val collect_modified_parts :
  context -> Store.t -> Mir.block list -> (Locals.local * string list) list

val collect_modified_keys : context -> Store.t -> Mir.block list -> Locals.local list
val merge_exit_stores : (Logic.term * Store.t) list -> Store.t option

val build_changed_parts :
  context -> Store.t -> (Locals.local * string list) list -> Loop_costs.changed_part list

val collect_preserved_invariants :
  context ->
  Store.t ->
  (Locals.local * string list) list ->
  (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list

val assert_preserved_invariants :
  context ->
  Catalog.Prover.location ->
  Store.t ->
  (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list ->
  Vc.block
