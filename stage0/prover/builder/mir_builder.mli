type body_parts = { tree : Prover_tree.body_part; graph : Mir.body_part }

type contract_parts = {
  contract : Prover_tree.contract_part;
  default_graphs : Mir.code Mir.default list;
}

val make_body_part : ?interface:Interface.Environment.interface -> Core.t -> body_parts
val make_contract_part : ?type_interface:Types.type_interface -> Path.t -> Core.t -> contract_parts

module For_testing : sig
  val make_graph_code : Prover_tree.t -> Mir.code
end
