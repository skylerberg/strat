module Obligation = Obligation
module Lookups = Lookups

type proof =
  | Obligations of Obligation.outcome
  | Unsupported of {
      location : Obligation.location;
      construct : Catalog.Prover.construct;
      foreign : Path.t option;
    }
  | Not_proven_here

val prove : Lookups.t -> Names.key -> proof

val list_owned_evaluations :
  Interface.Lookups.t ->
  Path.t ->
  body:Prover_tree.body_part ->
  defaults:Prover_tree.t Mir.default list ->
  Catalog.Codegen.evaluated list

type proof_state = {
  site : Catalog.Prover.t;
  is_proven : bool;
  trusts_compiled_code : bool;
  failure : Catalog.Prover.t option;
}

val list_requests : proof -> Solver.request list
val list_refutation_requests : proof -> Solver.answer list -> Solver.request list

val list_proof_states :
  proof -> answers:Solver.answer list -> refutations:Solver.answer list -> proof_state list

module For_testing : sig
  val list_queries : proof -> (Catalog.Prover.t * string) list
end
