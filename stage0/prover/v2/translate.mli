val make_theory : Env.t -> Theory.t

val translate_function :
  ?substitution:Types.substitution -> Lookups.t -> Env.source -> path:Path.t -> Obligation.outcome

val translate_type : Lookups.t -> Env.source -> path:Path.t -> Obligation.outcome
val translate_constant : Lookups.t -> Env.source -> path:Path.t -> Obligation.outcome
val merge_outcomes : Obligation.outcome list -> Obligation.outcome
