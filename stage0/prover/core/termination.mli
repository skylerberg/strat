type t

val create : State.t -> parameters:Mir.parameter list -> decreases:Mir.formula list -> t
val hooks : t -> State.termination_hooks
val find_induction_premise : t -> Axioms.induction_premise
val emit_entry_checks : t -> State.t -> unit
val check_body : t -> State.t -> Mir.t -> unit
val make_compared_measure : Language.Comparison.t -> Logic.term -> Logic.term -> Logic.term option
val find_induction_bound : Env.t -> (Types.ty * Logic.term) list -> Logic.term option
