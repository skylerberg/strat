val list_laws : State.environment -> Path.t -> (State.source * Prover_tree.law) list
val list_law_parameter_types : substitution:Types.substitution -> Prover_tree.law -> Types.ty list

val bind_law_parameters :
  State.symbolic_state ->
  State.source ->
  substitution:Types.substitution ->
  Prover_tree.law ->
  Logic.term list ->
  State.symbolic_state

val is_assuming_law : Query.t -> bool
val can_assume_laws : State.symbolic_state -> Types.trait_reference -> Types.ty -> bool

val assume_laws :
  State.symbolic_state -> Types.trait_reference -> Types.ty -> method_name:string -> unit
