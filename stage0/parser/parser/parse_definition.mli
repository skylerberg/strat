type parsed_definition =
  | Standalone_definition of Syntax.definition
  | Trait_definition of {
      visibility : Syntax.visibility option;
      header : Syntax.trait_header;
      id : Syntax.id;
      method_pieces : Split.piece list;
    }
  | Impl_definition of {
      visibility : Syntax.visibility option;
      header : Syntax.impl_header;
      id : Syntax.id;
      method_pieces : Split.piece list;
    }
  | Capability_definition of {
      visibility : Syntax.visibility option;
      header : Syntax.capability_header;
      id : Syntax.id;
      method_pieces : Split.piece list;
    }

val parse_trait_method : Cursor.t -> Syntax.trait_method
val parse_impl_method : Cursor.t -> Syntax.impl_method
val parse_capability_method : Cursor.t -> Syntax.capability_method
val parse_definition : Cursor.t -> parsed_definition

type example =
  | Whole of parsed_definition
  | Signature_alone of Syntax.visibility option * Syntax.definition_name Syntax.signature

val parse_example : Cursor.t -> example
