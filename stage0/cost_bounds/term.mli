type t =
  | Integer of Z.t
  | Boolean of bool
  | Ghost of { ghost : int; type_ : Types.ty }
  | Parameter of int
  | Result of Types.ty
  | Visited of Types.ty
  | Field of { value : t; field : string; type_ : Types.ty }
  | Variant_field of { value : t; variant : string; field : string; type_ : Types.ty }
  | Is_variant of { value : t; variant : string }
  | Call of { function_ : int; arguments : t list; type_ : Types.ty }
  | Sum of { function_ : int; elements : t }
  | Intrinsic of {
      operation : Intrinsic.operation;
      type_arguments : Types.argument list;
      arguments : t list;
      type_ : Types.ty;
    }
  | Add of t * t
  | Subtract of t * t
  | Multiply of t * t
  | Max of t * t
  | If of { condition : t; then_ : t; else_ : t; type_ : Types.ty }
  | Compare of Language.Comparison.t * t * t
  | Not of t
  | Connective of Language.Connective.t * t * t

val integer : int -> t
val zero : t
val one : t
val add : t -> t -> t
val subtract : t -> t -> t
val multiply : t -> t -> t
val sum : t list -> t
val at_least_zero : t -> t
val conjunction : t list -> t
val implies : t -> t -> t
val choose : condition:t -> t -> t -> t
val counter : int -> t
val node_of_origin : Source.origin -> Mir.node
val shift_parameters : int -> t -> t
val mentions_parameter : (int -> bool) -> t -> bool

val compile :
  origin:Source.origin -> parameter_types:Types.ty list -> type_:Types.ty -> t -> Mir.formula
