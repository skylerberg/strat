val note_unfinished : State.symbolic_state -> unit
val run_ghost_code : State.symbolic_state -> Prover_tree.nested_tree -> Logic.term
val run_proof_definition : State.symbolic_state -> Prover_tree.t -> Logic.term
val assume_extensional : State.symbolic_state -> Types.ty -> Logic.term -> Logic.term -> unit

val apply_list_literal :
  State.symbolic_state -> Invocation.site -> Logic.term list -> State.symbolic_state * Logic.term

val apply_map_literal :
  State.symbolic_state ->
  ty:Types.ty ->
  location:Obligation.location ->
  (Source.origin option * Logic.term * Logic.term) list ->
  State.symbolic_state * Logic.term

val make_literal_value : State.symbolic_state -> Types.ty -> Language.Literal.t -> Logic.term

val project_field :
  State.symbolic_state ->
  Types.ty ->
  string option ->
  string ->
  Types.ty ->
  Logic.term ->
  Logic.term

val note_run : State.symbolic_state -> Catalog.Codegen.evaluated -> Logic.symbol -> unit
val evaluate_constant : State.symbolic_state -> Path.t -> Types.substitution -> Logic.term

val apply_construct :
  State.symbolic_state ->
  Invocation.site ->
  string option ->
  (string * Logic.term) list ->
  State.symbolic_state * Logic.term

val make_text_match :
  State.environment ->
  Query.t ->
  Obligation.location ->
  Types.ty ->
  Logic.term ->
  string ->
  Logic.term

val apply_specification_function :
  State.symbolic_state ->
  location:Obligation.location ->
  Prover_tree.specification_function ->
  Logic.term list ->
  unconverted:Types.ty list ->
  types:Types.ty list ->
  State.symbolic_state * Logic.term
