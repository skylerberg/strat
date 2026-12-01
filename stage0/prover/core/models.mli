type quantified_range =
  | Range_of_type of Types.ty
  | Range_of_integers of { low : Logic.term; high : Logic.term; inclusive : bool; type_ : Types.ty }

val run_under_binder :
  State.symbolic_state ->
  Logic.symbol ->
  Logic.sort ->
  Logic.term ->
  (State.symbolic_state -> 'read) ->
  State.symbolic_state * 'read * (Logic.term -> Logic.term)

val make_sequence_length : Types.ty -> Logic.term -> Logic.term

val index_sequence :
  State.environment -> Query.t -> Types.ty -> Logic.term -> Logic.term -> Logic.term option

val rank : State.environment -> Query.t -> Types.ty -> Logic.term -> Logic.term

val make_finite_function :
  Query.t ->
  Well_known.method_ ->
  arguments:Types.argument list ->
  Logic.sort ->
  (Logic.term * Logic.sort) list ->
  Logic.term ->
  Logic.term

val rank_model :
  State.environment -> Query.t -> Types.ty -> model:Types.ty -> impl:Path.t -> Logic.symbol -> unit

val find_model_function :
  State.environment -> Query.t -> Types.ty -> model:Types.ty -> (Logic.term -> Logic.term) option

val find_model :
  State.environment -> Query.t -> Types.ty -> Logic.term -> element:Types.ty -> Logic.term option

val quantify_over :
  State.symbolic_state ->
  Language.Quantifier.t ->
  quantified_range ->
  bind:(State.symbolic_state -> Logic.term -> Types.ty -> State.symbolic_state) ->
  read:(State.symbolic_state -> Logic.term -> State.symbolic_state * Logic.term) ->
  State.symbolic_state * Logic.term

val make_value_term : State.symbolic_state -> Types.value -> Logic.term
val make_array_model : State.symbolic_state -> Types.ty -> Logic.term -> Logic.term
