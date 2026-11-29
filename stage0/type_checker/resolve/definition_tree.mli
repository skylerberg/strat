type method_definition = { signature : Syntax.name Syntax.signature; body : Syntax.block option }

type kind =
  | Function of Syntax.function_definition
  | Method of method_definition
  | Method_error of { name : Syntax.name option }
  | Type_definition of Syntax.type_definition
  | Trait of Syntax.trait_header
  | Impl of Syntax.impl_header
  | Capability of Syntax.capability_header
  | Constant of Syntax.constant_definition
  | Test of Syntax.test_definition
  | Theorem of Syntax.theorem_definition
  | Law_proof of Syntax.law_proof_definition
  | Definition_error of {
      intended : Syntax.intended_kind option;
      name : Syntax.definition_name option;
    }

type t = { kind : kind; id : Syntax.id }

val walk_children : Syntax_walk.visit -> t -> unit
val walk : Syntax_walk.visit -> t -> unit
val collect_names : Source.Definition_span.t array -> t -> Syntax.name list
