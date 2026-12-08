val find_target : Resolve.resolved -> Syntax.name -> Resolve.target option
val is_member_constant : Tables.t -> Syntax.expression -> bool
val is_place : Resolve.resolved -> Tables.t -> Syntax.expression -> bool
val find_keyword_operation : Syntax.expression -> (Syntax.id * Syntax.expression) option

type keyword_operand = Operation of { receiver : Syntax.expression } | Place | Temporary

val classify_keyword_operand : Resolve.resolved -> Tables.t -> Syntax.expression -> keyword_operand
val is_mut_borrow : Resolve.resolved -> Tables.t -> Syntax.expression -> bool
val is_mut_typed : Tables.t -> Syntax.expression -> bool
val is_plain_string_literal : Syntax.expression -> bool
val is_borrowed : Resolve.resolved -> Tables.t -> Syntax.expression -> bool
val classify_scrutinee_mode : Resolve.resolved -> Tables.t -> Syntax.expression -> Language.Mode.t
