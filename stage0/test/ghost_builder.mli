type term =
  | Ghost of int
  | Source of string
  | Parameter of int
  | Integer of int
  | Result
  | Add of term * term
  | Subtract of term * term
  | Multiply of term * term
  | Compare of Language.Comparison.t * term * term
  | Not of term
  | And of term * term
  | Implies of term * term
  | Call of int * term list

val find_first_origin : Prover_tree.t -> Source.origin
val prepend : Prover_tree.statement list -> Prover_tree.t -> Prover_tree.t
val declare_ghost : ?initial:int -> Prover_tree.t -> Prover_tree.t * int
val formula : ?arity:int -> Prover_tree.body -> origin:Source.origin -> term -> Prover_tree.formula
val generated : Source.origin -> Prover_tree.ghost_reason
val assign : int -> Prover_tree.formula -> Prover_tree.statement

val choose :
  int ->
  condition:Prover_tree.formula ->
  witness:Prover_tree.formula ->
  Prover_tree.ghost_reason ->
  Prover_tree.statement

val assert_ : Prover_tree.formula -> Prover_tree.ghost_reason -> Prover_tree.statement

val define_ghost_function :
  ?parameter_types:Types.ty list ->
  ?result_type:Types.ty ->
  Prover_tree.t ->
  Prover_tree.ghost_definition ->
  Prover_tree.t * int

val find_measure : Prover_tree.statement -> Prover_tree.formula

val lift_formula :
  Prover_tree.formula -> parameters:string list -> Prover_tree.formula * Types.ty list

val is_conditional : Prover_tree.statement -> bool
val is_while : Prover_tree.statement -> bool
val is_fork : Prover_tree.statement -> bool
val is_return : Prover_tree.statement -> bool
val find_source_local : Prover_tree.body -> string -> Mir.local
val find_statement : (Prover_tree.statement -> bool) -> Prover_tree.t -> Prover_tree.statement
val find_returned_origin : Prover_tree.t -> Source.origin

val rewrite_first :
  (Prover_tree.statement -> bool) ->
  (Prover_tree.statement -> Prover_tree.statement list) ->
  Prover_tree.t ->
  Prover_tree.t

val append_to_then : Prover_tree.statement list -> Prover_tree.statement -> Prover_tree.statement

val append_to_loop_body :
  Prover_tree.statement list -> Prover_tree.statement -> Prover_tree.statement

val add_loop_clause : Prover_tree.loop_clause -> Prover_tree.statement -> Prover_tree.statement

val append_to_branches :
  Prover_tree.statement list -> Prover_tree.statement -> Prover_tree.statement
