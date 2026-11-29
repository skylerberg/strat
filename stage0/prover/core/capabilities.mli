val allows_panic : Env.t -> bool
val may_use_unconditionally : Env.t -> Types.capability -> Types.capability_set -> bool

val requires_conditional_check :
  Env.t -> is_spec:bool -> Types.capability_set -> Types.capability -> bool

val enter_pure : Env.t -> Env.t
val enter_capabilities : Env.t -> Types.capability_set -> Env.t

val check_panic :
  Env.t -> Obligation.location -> Catalog.Prover.obligation -> Logic.term -> Check.t list

val make_panic_check : Obligation.location -> Catalog.Prover.obligation -> Logic.term -> Check.t

val make_termination_check :
  Obligation.location -> Catalog.Prover.obligation -> Logic.term -> Check.t

val check_ruled_out_call : Env.t -> Obligation.location -> Callee.t -> Check.t option
val make_unmeasured_loop_check : Env.t -> Obligation.location -> Check.t
