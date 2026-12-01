type visit = {
  expression : Syntax.expression -> unit;
  statement : Syntax.statement -> unit;
  pattern : Syntax.pattern -> unit;
  name : Syntax.name -> unit;
}

val ignore_all : visit
val list_function_inputs : Syntax.function_inputs -> Syntax.function_input list
val make_expression_visitor : (Syntax.expression -> unit) -> visit
val walk_expression_children : visit -> Syntax.expression -> unit
val walk_statement_children : visit -> Syntax.statement -> unit
val walk_type_expression : visit -> Syntax.type_expression -> unit
val walk_clause : visit -> Syntax.clause -> unit
val walk_loop_clause : visit -> Syntax.loop_clause -> unit
val walk_generic_parameter : visit -> Syntax.generic_parameter -> unit
val walk_definition_name : visit -> Syntax.definition_name -> unit
val walk_signature : visit -> Syntax.signature -> unit
val walk_definition_children : visit -> Syntax.definition -> unit
val walk_expression : visit -> Syntax.expression -> unit
val walk_definition : visit -> Syntax.definition -> unit
val contains_break : Syntax.block -> bool
val collect_names : Source.Definition_span.t array -> Syntax.definition -> Syntax.name list
