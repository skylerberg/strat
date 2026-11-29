val merge_outcomes : Obligation.outcome list -> Obligation.outcome

val verify_function :
  ?substitution:Types.substitution -> Lookups.t -> Env.source -> path:Path.t -> Obligation.outcome

val verify_constant : Lookups.t -> Env.source -> path:Path.t -> Obligation.outcome
val verify_type : Lookups.t -> Env.source -> path:Path.t -> Obligation.outcome

val verify_impl :
  ?substitution:Types.substitution ->
  Lookups.t ->
  Env.source ->
  path:Path.t ->
  Obligation.outcome option

val verify_law_proof : Lookups.t -> Env.source -> path:Path.t -> Obligation.outcome option
