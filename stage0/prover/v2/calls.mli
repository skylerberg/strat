type passed_place = {
  read : Store.t -> Logic.term;
  write : Store.t -> Logic.term -> Vc.block * Store.t;
}

type passed = {
  position : int;
  mode : Language.Mode.t;
  passed_place : passed_place option;
  is_step_self : bool;
  type_ : Types.ty;
  term : Logic.term;
}

val apply :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  is_ghost:bool ->
  Store.t ->
  origin:Core.origin ->
  result_type:Types.ty ->
  Callee.t ->
  passed list ->
  Vc.block * Store.t * Logic.term
