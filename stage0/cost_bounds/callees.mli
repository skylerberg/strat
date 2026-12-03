type clause = {
  cost : Mir.cost;
  substitution : Types.substitution;
  written_in : Path.t;
  owner : Model.owner;
}

type named = { path : Path.t; clauses : clause list }

type t =
  | Named of named
  | Bound_method of { self_type : Types.ty; declared : named }
  | By_fields of {
      trait : Types.trait_reference;
      name : string;
      self_type : Types.ty;
      derived : Path.t option;
    }
  | Provider_method of { capability : Path.t; name : string }
  | Function_value of Mir.operand
  | Intrinsic of Intrinsic.operation

val list_clauses : Context.lookups -> Path.t -> substitution:Types.substitution -> clause list
val find_named_path : Context.lookups -> Mir.operand Mir.target -> Path.t option
val resolve : Context.lookups -> Mir.operand Mir.target -> t

val resolve_named :
  Context.lookups -> Path.t -> Types.instantiation -> fixed:Types.substitution -> named

val list_expected : Context.lookups -> Path.t -> Mir.cost list
