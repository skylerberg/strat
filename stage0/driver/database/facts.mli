val resolved : Resolve.section -> Resolve.resolved Tracker.fact
val grant : Interface.Environment.grant Tracker.fact
val trait_header : Resolve.trait_header Tracker.fact
val constant_value : Interface.Constants.outcome Tracker.fact
val header : Interface.Environment.header Tracker.fact
val elaborated : Interface.Environment.elaborated_interface Tracker.fact
val interface : Interface.Environment.interface Tracker.view
val checked_interface : Interface.Environment.interface Tracker.view
val checked_elaborated : Interface.Environment.elaborated_interface Tracker.view
val type_facts : Interface.Environment.type_facts Tracker.fact
val signature_check : unit Tracker.fact

type contract = {
  checked : Infer.contract;
  mir : Prover_tree.contract_part;
  default_graphs : Mir.code Mir.default list;
}

val contract : contract Tracker.fact
val checked_contract : Infer.contract Tracker.view
val default_graphs : Mir.code Mir.default list Tracker.view
val contract_mir : Prover_tree.contract_part Tracker.view

type checked_body = { checked : Infer.checked; graph : Mir.body_part; tree : Prover_tree.body_part }

val body : checked_body Tracker.fact
val checked_body : Infer.checked Tracker.view
val body_form : Core.t Tracker.view
val body_graph : Mir.body_part Tracker.view
val body_tree : Prover_tree.body_part Tracker.view

val ownership_modes :
  ((Syntax.id * Language.Mode.t) list * (Source.node_id * Source.node_id) list) Tracker.view

type call_node = { callees : Path.t list; needs_termination_verdict : bool }

val call_node : call_node Tracker.fact
val callees : Path.t list Tracker.view
val needs_termination_verdict : bool Tracker.view
val recursion_group : Path.t list Tracker.fact
val proof_group : Path.t list Tracker.fact
val termination : Size_change.verdict Tracker.fact
val aborts_outside_group : bool Tracker.fact
val may_abort : bool Tracker.fact
val ownership : (Mir.node list * Mir.node list) list Tracker.fact
val proof : unit Tracker.fact
val lowered : (Lowering.lowered, Lowering.unbuildable) result Tracker.fact
val test_key : (string, Lowering.unbuildable) result Tracker.fact
val evaluation : Lowering.evaluation Tracker.fact
val test_run : Lowering.test_pass Tracker.fact
val rank_profile : Profile.t -> int
val unit : Profile.t -> string Tracker.fact
val unit_text : Profile.t -> string Tracker.fact
