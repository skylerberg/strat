type spec_state = {
  in_axiom : bool;
  result : Logic.term option;
  final_result : Logic.term option;
  binders : (Logic.symbol * Logic.sort * Logic.term) list;
  holds_when : Types.condition;
  expected_sort : Logic.sort;
  returned : Logic.term option ref;
  hit_todo : bool ref;
  hit_unreachable : bool ref;
}

type context = {
  theory : Theory.t;
  source : Env.source;
  substitution : Types.substitution;
  is_ghost : bool;
  spec : spec_state option;
  derived_default_for : Types.ty option;
  lambdas : Mir.body array;
  callbacks : (Locals.local * string * Mir.callback) list;
  charges : Charges.tracker option;
  termination : Termination.t option;
  infos : Mir.local_info array;
  provided_mut : Mir.place list;
}

type exit = { path : Logic.term list; store : Store.t }
type cancel_exit = { path : Logic.term list; winner : Mir.local; number : int; store : Store.t }

type return_exit = {
  path : Logic.term list;
  facts : Logic.term list;
  store : Store.t;
  value : Logic.term option;
  origin : Core.origin;
}

type yield_exit = {
  path : Logic.term list;
  facts : Logic.term list;
  store : Store.t;
  mode : Language.Mode.t;
  value : Logic.term;
  yielded : Mir.yielded;
  origin : Core.origin;
}

type outcome = {
  fallthrough : (Logic.term list * Store.t) option;
  breaks : exit list;
  continues : exit list;
  returns : return_exit list;
  yields : yield_exit list;
  cancels : cancel_exit list;
}

type block_outcome = {
  value : (Logic.term list * Store.t * Logic.term) option;
  breaks : exit list;
  continues : exit list;
  returns : return_exit list;
  yields : yield_exit list;
  cancels : cancel_exit list;
}

val continue_with : Store.t -> outcome
val terminated : outcome
val empty_block_outcome : block_outcome
val guard_exits : Logic.term -> exit list -> exit list
val guard_returns : Logic.term -> return_exit list -> return_exit list
val guard_yields : Logic.term -> yield_exit list -> yield_exit list
val guard_cancels : Logic.term -> cancel_exit list -> cancel_exit list
val scope_returns : Logic.term -> Logic.term list -> return_exit list -> return_exit list
val scope_yields : Logic.term -> Logic.term list -> yield_exit list -> yield_exit list

val sequence_outcome :
  ?prefix_facts:Logic.term list -> outcome -> Logic.term list -> outcome -> outcome

val sequence_block_outcome :
  ?prefix_facts:Logic.term list ->
  block_outcome ->
  Logic.term list ->
  block_outcome ->
  block_outcome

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

val write_yielded :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  infos:Mir.local_info array ->
  Store.t ->
  Mir.yielded ->
  Logic.term ->
  Vc.block * Store.t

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
