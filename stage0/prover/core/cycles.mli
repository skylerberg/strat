val is_in_recursion_group : State.environment -> Path.t -> bool
val find_group_member : State.symbolic_state -> 'operand Mir.target -> Path.t option
val is_in_proof_cycle : State.environment -> Path.t -> bool
val list_inductive_heads : Lookups.t -> Path.t -> Path.t list
val is_computed_constant : Interface.Lookups.t -> Path.t -> Mir.t -> bool
val is_evaluated_constant : State.environment -> Path.t -> Mir.t -> bool
val reject_constant_cycle : State.symbolic_state -> is_constant:bool -> Mir.t -> unit

type circular_proof

val list_circular_clauses : State.symbolic_state -> type_:Types.ty -> circular_proof list
val list_circular_proofs : State.symbolic_state -> circular_proof list
val reject_circular_proof : State.symbolic_state -> circular_proof -> unit
