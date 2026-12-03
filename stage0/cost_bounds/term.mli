type t =
  | Integer of Z.t
  | Boolean of bool
  | Ghost of { ghost : int; type_ : Types.ty }
  | Read of Mir.operand
  | Prior of t
  | Measured of Types.ty
  | Empty_sequence of Types.ty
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
  | Function_call of {
      path : Path.t;
      instantiation : Types.instantiation;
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
val choose : condition:t -> t -> t -> t
val counter : int -> t
val type_of : t -> Types.ty
val map_priors : (t -> t) -> t -> t
val list_priors : t -> t list
val list_ghosts : t -> int list
val list_integers : t -> Z.t list
val list_calls : t -> int list
val reads : (Mir.operand -> bool) -> t -> bool
val is_same_read : Mir.operand -> Mir.operand -> bool
val list_reads : t list -> Mir.operand list

val compile :
  origin:Source.origin -> arguments:Mir.operand list -> type_:Types.ty -> t -> Mir.formula

val compile_measured :
  origin:Source.origin -> measured:Types.ty -> type_:Types.ty -> t -> Mir.formula
