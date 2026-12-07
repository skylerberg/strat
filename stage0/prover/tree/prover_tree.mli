include module type of struct
  include Tree
end

include module type of struct
  include Walk
end

type body_part = Tree.t Mir.part

type contract_part = {
  contract : Tree.contract option;
  defaults : Tree.t Mir.default list;
  laws : Tree.law list;
  type_clauses : Tree.type_clauses option;
}

type lookups = {
  find_source : Path.t -> Path.key option;
  read_body_part : Path.key -> body_part;
  read_contract_part : Path.key -> contract_part;
}

val find_code : body_part -> Tree.t option
val read_body_part : lookups -> Path.t -> body_part Mir.sourced option
val read_code : lookups -> Path.t -> Tree.t Mir.sourced option
val read_initializer : lookups -> Path.t -> Tree.t Mir.sourced option
val read_contract : lookups -> Path.t -> Tree.contract Mir.sourced option
val read_type_clauses : lookups -> Path.t -> Tree.type_clauses Mir.sourced option
val read_defaults : lookups -> Path.t -> Tree.t Mir.default list Mir.sourced option
val list_evaluated_assert_origins : Tree.t -> int list
