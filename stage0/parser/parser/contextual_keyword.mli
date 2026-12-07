type t =
  | Amortized
  | Expected
  | Metric of Language.Metric.t
  | Calls
  | O
  | Potential
  | By
  | Bit_vector
  | Evaluation
  | Captures
  | Tuple
  | Generic
  | Capability
  | Impl
  | Indirect
  | Internal
  | Law
  | Opaque
  | Test
  | Theorem
  | Trait
  | Type

val spellings : (string * t) list
val of_token : Token.kind -> t option
val is : Cursor.t -> t -> bool
val accept : Cursor.t -> t -> bool
val resources : t list

val expect :
  ?suggested:t list ->
  Cursor.t ->
  accepted:t list ->
  category:Syntax_catalog.Parsing.cost_word ->
  expected:Syntax_catalog.Parsing.expected ->
  t
