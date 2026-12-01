type mutation = Catalog.Inference.mutation = Assignment | Passed_mut
type immutable = Read_only of string | Captured of string | Lent_read_only | Not_a_place

val find_immutable_name : State.state -> Syntax.name -> immutable option
val find_immutable : State.state -> State.env -> Syntax.expression -> immutable option
val mutate : State.state -> State.env -> by:mutation -> Syntax.expression -> unit

val check_keyword_operand :
  State.state -> State.env -> keyword:Syntax.expression -> mutates:bool -> Syntax.expression -> unit

val find_lent_field_mode : State.state -> Syntax.expression -> Types.ty -> Language.Mode.t option

val check_mode :
  State.state ->
  State.env ->
  Syntax.expression ->
  recipient:Catalog.Inference.recipient ->
  Language.Mode.t ->
  Types.ty ->
  unit

val note_place_without_keyword :
  State.state -> State.env -> Syntax.expression -> needs:Language.Mode.t -> unit

val find_view_of_borrowed_place :
  State.state -> State.env -> Syntax.expression -> actual:Types.ty -> Types.ty option

val view_satisfies_goals : State.state -> int -> Types.ty -> bool

val infer_view_of_borrowed_place :
  State.state -> State.env -> Syntax.expression -> actual:Types.ty -> expected:Types.ty -> unit

val note_owned_value : State.state -> State.env -> Syntax.expression -> unit
