val axioms_for_rank :
  Env.t -> declare:(Logic.declaration -> unit) -> Types.ty -> Types.ty list * Logic.term list

val make_power_facts : Logic.term -> Logic.term -> Logic.term list * (Logic.term * Logic.term)
val make_power_order : Logic.term -> Logic.term -> Logic.term -> Logic.term
val make_log_facts : Logic.term -> halving:bool -> Logic.term list * Logic.term option
val make_log_order : Logic.term -> Logic.term -> Logic.term
val axioms_for_potential_credit : Symbols.t -> Logic.symbol -> Logic.term list
val find_constant_initializer : Env.t -> Path.t -> (Env.source option * Mir.t) option
val initializer_calls_function : Env.t -> Mir.t -> bool
val find_default_constant_value : Env.t -> Path.t -> Interface.Constants.outcome
