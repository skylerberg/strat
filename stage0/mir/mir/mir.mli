include module type of struct
  include Tree
end

module Graph = Graph
module Call_edges = Call_edges
module Size_change = Size_change

include module type of struct
  include Walk
end

include module type of struct
  include Parts
end

val find_local_name : Core.local -> string option

val list_callee_modified_parts :
  read_signature:(Path.t -> Types.signature option) ->
  Interface.Lookups.t ->
  Types.substitution ->
  callee ->
  int ->
  Types.modified list option

val make_body_part : ?interface:Interface.Environment.interface -> Core.t -> body_part
val make_contract_part : ?type_interface:Types.type_interface -> Path.t -> Core.t -> contract_part

module For_testing : sig
  val expand : t -> Graph.t
  val expand_formula : formula -> Graph.t
  val list_evaluated_asserts : t -> (int * t) list
end
