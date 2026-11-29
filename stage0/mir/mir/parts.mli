type code = { tree : Tree.t; graph : Graph.t; evaluated_asserts : (int * Graph.t) list }
type body_part = Body of code | Initializer of code | No_code

type contract_part = {
  contract : Tree.contract option;
  defaults : code Tree.default list;
  laws : Tree.law list;
  type_clauses : Tree.type_clauses option;
}

type lookups = {
  find_form_origin : Path.t -> (Interface.form_origin * Types.substitution) option;
  read_body_part : Path.key -> body_part;
  read_contract_part : Path.key -> contract_part;
}

type 'form sourced = { source : Path.key; form : 'form }

val find_code : body_part -> Tree.t option
val read_body_part : lookups -> Path.t -> body_part sourced option
val read_code : lookups -> Path.t -> Tree.t sourced option
val read_graph : lookups -> Path.t -> Graph.t sourced option
val read_initializer : lookups -> Path.t -> Tree.t sourced option
val read_initializer_graph : lookups -> Path.t -> Graph.t sourced option
val read_contract : lookups -> Path.t -> Tree.contract sourced option
val read_type_clauses : lookups -> Path.t -> Tree.type_clauses sourced option
val read_defaults : lookups -> Path.t -> code Tree.default list sourced option
val read_evaluated_assert : lookups -> Path.t -> int -> Graph.t sourced option
