type code = { graph : Graph.t option; evaluated_asserts : (int * Graph.t) list }
type 'code part = Body of 'code | Initializer of 'code | No_code
type body_part = code part
type 'code default = { variant : string option; name : string; value : 'code }

type lookups = {
  find_source : Path.t -> Path.key option;
  read_body_part : Path.key -> body_part;
  read_defaults : Path.key -> code default list;
}

type 'form sourced = { source : Path.key; form : 'form }

val find_part_body : 'code part -> 'code option
val find_part_initializer : 'code part -> 'code option
val find_default_value : string option -> string -> 'code default list -> 'code option
val read_graph : lookups -> Path.t -> Graph.t sourced option
val read_initializer_graph : lookups -> Path.t -> Graph.t sourced option
val read_evaluated_assert : lookups -> Path.t -> int -> Graph.t sourced option
