type t

val create : Mir.t -> t
val finish : t -> Mir.t -> Mir.t
val declare : t -> type_:Types.ty -> initial:Mir.formula -> int
val declare_counter : t -> origin:Source.origin -> int

val define :
  t ->
  parameter_types:Types.ty list ->
  result_type:Types.ty ->
  ?substitution:Types.substitution ->
  Mir.ghost_definition ->
  int

val read_operand : Mir.operand -> Mir.operand
val assign : origin:Source.origin -> int -> arguments:Mir.operand list -> Term.t -> Mir.statement
val add_to : origin:Source.origin -> int -> arguments:Mir.operand list -> Term.t -> Mir.statement

val assert_ :
  origin:Source.origin ->
  check:Catalog.Ghost.generated_check ->
  holds_when:Types.condition ->
  arguments:Mir.operand list ->
  Term.t ->
  Mir.statement

val choose :
  origin:Source.origin ->
  int ->
  arguments:Mir.operand list ->
  condition:Term.t ->
  witness:Term.t ->
  check:Catalog.Ghost.generated_check ->
  Mir.statement

val invariant :
  origin:Source.origin ->
  check:Catalog.Ghost.generated_check ->
  holds_when:Types.condition ->
  arguments:Mir.operand list ->
  Term.t ->
  Mir.loop_clause
