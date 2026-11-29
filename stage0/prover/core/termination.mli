type t

val create :
  State.t ->
  parameters:Mir.parameter list ->
  decreases:Mir.formula list ->
  t
  * State.termination_hooks
  * (callee:Path.t ->
    Contracts.clauses ->
    substitution:Types.substitution ->
    inputs:Logic.term list ->
    Logic.term option)
  * (State.t -> unit)

val check_body : t -> State.t -> Mir.t -> unit
val make_compared_measure : Language.Comparison.t -> Logic.term -> Logic.term -> Logic.term option
val find_induction_bound : Env.t -> (Types.ty * Logic.term) list -> Logic.term option
