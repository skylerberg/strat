val check_function_signature : Cursor.t -> Syntax.definition_name Syntax.signature -> unit
val check_definition : Cursor.t -> Syntax.definition -> unit
val check_trait_header : Cursor.t -> Syntax.trait_header -> unit
val check_impl_header : Cursor.t -> Syntax.impl_header -> unit
val check_trait_method : Cursor.t -> Syntax.trait_method -> unit
val check_impl_method : Cursor.t -> Syntax.impl_method -> unit
val check_capability_method : Cursor.t -> Syntax.capability_method -> unit
