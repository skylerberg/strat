type visit = {
  expression : Syntax.expression -> unit;
  statement : Syntax.statement -> unit;
  pattern : Syntax.pattern -> unit;
  name : Syntax.name -> unit;
}

val ignore_all : visit
val make_deep_visitor : visit -> visit
val make_expression_visitor : (Syntax.expression -> unit) -> visit
val walk_expression_children : visit -> Syntax.expression -> unit
val walk_statement_children : visit -> Syntax.statement -> unit
val walk_block : visit -> Syntax.block -> unit
val walk_type_expression : visit -> Syntax.type_expression -> unit
val walk_clause : visit -> Syntax.clause -> unit
val walk_loop_clause : visit -> Syntax.loop_clause -> unit
val walk_generic_parameter : visit -> Syntax.generic_parameter -> unit
val walk_definition_name : visit -> Syntax.definition_name -> unit
val walk_function_signature : visit -> Syntax.definition_name Syntax.signature -> unit
val walk_method_signature : visit -> Syntax.name Syntax.signature -> unit
val walk_type_definition : visit -> Syntax.type_definition -> unit
val walk_trait_header : visit -> Syntax.trait_header -> unit
val walk_impl_header : visit -> Syntax.impl_header -> unit
val walk_trait_method : visit -> Syntax.trait_method -> unit
val walk_impl_method : visit -> Syntax.impl_method -> unit
val walk_capability_method : visit -> Syntax.capability_method -> unit
val walk_constant_definition : visit -> Syntax.constant_definition -> unit
val walk_test_definition : visit -> Syntax.test_definition -> unit
val walk_theorem_definition : visit -> Syntax.theorem_definition -> unit
val walk_law_proof_definition : visit -> Syntax.law_proof_definition -> unit
val walk_definition_children : visit -> Syntax.definition -> unit
val walk_expression : visit -> Syntax.expression -> unit
val contains_break : Syntax.block -> bool
val sort_names : Source.Definition_span.t array -> Syntax.name list -> Syntax.name list
