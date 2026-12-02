type ghost = { local : Mir.local; number : int }

type term =
  | Ghost of ghost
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

val find_first_origin : Mir.t -> Source.origin
val prepend : Mir.statement list -> Mir.t -> Mir.t
val declare_ghost : ?number:int -> Mir.t -> Mir.t * ghost
val formula : Mir.body -> origin:Source.origin -> term -> Mir.formula
val generated : Source.origin -> Mir.ghost_reason
val assign : ghost -> Mir.formula -> Mir.statement

val choose :
  ghost -> condition:Mir.formula -> witness:Mir.formula -> Mir.ghost_reason -> Mir.statement

val assert_ : Mir.formula -> Mir.ghost_reason -> Mir.statement

val define_ghost_function :
  ?parameter_types:Types.ty list ->
  ?result_type:Types.ty ->
  Mir.t ->
  Mir.ghost_definition ->
  Mir.t * int

val find_measure : Mir.statement -> Mir.formula
val lift_formula : Mir.formula -> parameters:string list -> Mir.formula * Types.ty list
val is_conditional : Mir.statement -> bool
val is_while : Mir.statement -> bool
val is_fork : Mir.statement -> bool
val is_return : Mir.statement -> bool
val find_source_local : Mir.body -> string -> Mir.local
val find_statement : (Mir.statement -> bool) -> Mir.t -> Mir.statement
val find_returned_origin : Mir.t -> Source.origin

val rewrite_first :
  (Mir.statement -> bool) -> (Mir.statement -> Mir.statement list) -> Mir.t -> Mir.t

val append_to_then : Mir.statement list -> Mir.statement -> Mir.statement
val append_to_loop_body : Mir.statement list -> Mir.statement -> Mir.statement
val add_loop_clause : Mir.loop_clause -> Mir.statement -> Mir.statement
val append_to_branch : int -> Mir.statement list -> Mir.statement -> Mir.statement
val append_to_branches : Mir.statement list -> Mir.statement -> Mir.statement
