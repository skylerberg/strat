type write_stage = { setup : Vc.block; finalize : Store.t -> Vc.block * Store.t; store : Store.t }
type passed_place = { read : Store.t -> Logic.term; write : Store.t -> Logic.term -> write_stage }

type passed = {
  position : int;
  mode : Language.Mode.t;
  passed_place : passed_place option;
  type_ : Types.ty;
  declared_type : Types.ty;
  term : Logic.term;
}

val to_charge_passed : passed list -> Charges.passed list

val assert_type_invariant :
  ?includes_ranges:bool ->
  ?assume_valid:bool ->
  Theory.t ->
  Store.t ->
  location:Obligation.location ->
  moment:Catalog.Prover.invariant_moment ->
  Types.ty ->
  Logic.term ->
  Vc.block * Store.t

val havoc_mut :
  Theory.t ->
  Store.t ->
  passed list ->
  list_modified:(int -> Types.modified list option) ->
  Vc.block * (Store.t -> Vc.block * Store.t) * Store.t * (int * Logic.term) list

val bind_clauses_context :
  Theory.t ->
  Contracts.clauses ->
  substitution:Types.substitution ->
  entries:(int * Logic.term) list ->
  exits:(int * Logic.term) list ->
  result:Logic.term option ->
  ?final_result:Logic.term ->
  unit ->
  Spec.context

val apply :
  Theory.t ->
  ?charges:Charges.tracker ->
  ?is_recursive:bool ->
  source:Env.source ->
  substitution:Types.substitution ->
  is_ghost:bool ->
  Store.t ->
  origin:Core.origin ->
  result_type:Types.ty ->
  declared_result_type:Types.ty ->
  Callee.t ->
  passed list ->
  Vc.block * Store.t * Logic.term

val apply_lend :
  Theory.t ->
  ?charges:Charges.tracker ->
  ?is_recursive:bool ->
  source:Env.source ->
  substitution:Types.substitution ->
  is_ghost:bool ->
  Store.t ->
  origin:Core.origin ->
  part_key:Locals.local ->
  part_type:Types.ty ->
  declared_part_type:Types.ty ->
  mode:Language.Mode.t ->
  Callee.t ->
  passed list ->
  Vc.block * Store.t * Logic.term
