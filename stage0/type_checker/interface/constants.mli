type value = Constant_value.t =
  | Integer of Z.t
  | Boolean of bool
  | Text of string
  | Constructed of { type_ : Path.t; variant : string option; fields : (string * value) list }
  | Tuple of value list

type outcome = Constant_value.outcome =
  | Known of value
  | Calls_function
  | Depends_on_itself
  | Unevaluated

type integer = { bits : int; is_signed : bool }

val evaluate_expression :
  Lookups.elaboration ->
  Resolve.resolved ->
  integer:integer option ->
  Syntax.expression ->
  Constant_value.outcome

val evaluate_constant : Lookups.elaboration -> Path.t -> Constant_value.outcome

type count = Count of Z.t | Invalid_count of Catalog.Interface.count_error | Unevaluated_count

val evaluate_count : Lookups.elaboration -> Path.t -> count
