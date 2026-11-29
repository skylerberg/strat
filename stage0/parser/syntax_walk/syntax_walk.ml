type visit = {
  expression : Syntax.expression -> unit;
  statement : Syntax.statement -> unit;
  pattern : Syntax.pattern -> unit;
  name : Syntax.name -> unit;
}

let ignore_all = { expression = ignore; statement = ignore; pattern = ignore; name = ignore }

let walk_path visit (path : Syntax.path) =
  List.iter visit.name path.modules;
  visit.name path.last

let walk_block visit (block : Syntax.block) = List.iter visit.statement block.statements

let rec walk_type_expression visit (type_ : Syntax.type_expression) =
  match type_.kind with
  | Path_type path -> walk_path_type visit path
  | Self_type key -> Option.iter visit.name key
  | Associated (base, key) ->
      visit.name base;
      visit.name key
  | Function_type { inputs; output; clauses } ->
      List.iter
        (fun (input : Syntax.function_input) ->
          Option.iter visit.name input.name;
          walk_type_expression visit input.type_)
        inputs;
      Option.iter (walk_type_expression visit) output;
      List.iter (walk_clause visit) clauses
  | View_type viewed -> walk_type_expression visit viewed
  | Type_error -> ()

and walk_path_type visit (path_type : Syntax.path_type) =
  walk_path visit path_type.path;
  List.iter (walk_type_argument visit) path_type.arguments

and walk_type_argument visit = function
  | Syntax.Type_argument type_ -> walk_type_expression visit type_
  | Count _ -> ()
  | Count_name name -> visit.name name
  | Constraint (name, type_) ->
      visit.name name;
      walk_type_expression visit type_

and walk_capability_reference visit (reference : Syntax.capability_reference) =
  match reference.kind with
  | Capability_path path -> walk_path_type visit path
  | Self_capabilities name | Generic_capability name -> visit.name name
  | Associated_capabilities (base, name) ->
      visit.name base;
      visit.name name

and walk_condition visit (condition : Syntax.condition) =
  List.iter
    (fun (bound : Syntax.bound_condition) ->
      walk_type_expression visit bound.subject;
      List.iter (walk_path_type visit) bound.bounds)
    condition

and walk_capability_use visit (use : Syntax.capability_use) =
  walk_capability_reference visit use.capability;
  Option.iter (walk_condition visit) use.unless;
  List.iter visit.expression use.unless_values

and walk_cost visit (cost : Syntax.cost) =
  (match cost.resource with
  | Calls (Call_parameter name) -> visit.name name
  | Calls (Call_capability capability) -> walk_path_type visit capability
  | Calls (Call_method (capability, name)) ->
      walk_path_type visit capability;
      visit.name name
  | Metric _ -> ());
  match cost.bound with Big_o value | At_most value | Exactly value -> visit.expression value

and walk_clause visit (clause : Syntax.clause) =
  (match clause.kind with
  | Uses uses -> List.iter (walk_capability_use visit) uses
  | Requires value | Ensures value -> visit.expression value
  | Decreases measures -> List.iter visit.expression measures
  | Modifies parts -> List.iter visit.expression parts
  | Cost cost -> walk_cost visit cost
  | Clause_error -> ());
  Option.iter (walk_condition visit) clause.condition

and walk_loop_clause visit (clause : Syntax.loop_clause) =
  (match clause.kind with
  | Invariant value -> visit.expression value
  | Loop_decreases measures -> List.iter visit.expression measures
  | Loop_cost cost -> walk_cost visit cost);
  Option.iter (walk_condition visit) clause.condition

and walk_string_literal visit (literal : Syntax.string_literal) =
  Option.iter (walk_path visit) literal.tag;
  List.iter (fun (value, _) -> visit.expression value) literal.rest

let walk_expression_children visit (value : Syntax.expression) =
  match value.kind with
  | Integer _ | Float _ | True | False | Todo | Unreachable | Break | Continue | Self_value
  | Self_type_value | Expression_error ->
      ()
  | Name name | Resolved { name; _ } -> visit.name name
  | String literal -> walk_string_literal visit literal
  | Member (base, name) ->
      visit.expression base;
      visit.name name
  | Try inner | Prefix (_, inner) | Mode (_, inner) | Echo inner | Parenthesized inner ->
      visit.expression inner
  | Is { value = tested; pattern; _ } ->
      visit.expression tested;
      visit.pattern pattern
  | Bracket (base, items) ->
      visit.expression base;
      List.iter
        (function
          | Syntax.Item item -> visit.expression item
          | Item_constraint (name, type_) ->
              visit.name name;
              walk_type_expression visit type_
          | Item_type type_ -> walk_type_expression visit type_)
        items
  | Call (callee, arguments) ->
      visit.expression callee;
      List.iter
        (fun (argument : Syntax.argument) ->
          Option.iter visit.name argument.label;
          visit.expression argument.value)
        arguments
  | With (base, updates) ->
      visit.expression base;
      List.iter
        (fun (update : Syntax.update) ->
          match update.kind with
          | Update { path; value } ->
              List.iter visit.name path;
              visit.expression value
          | Update_error -> ())
        updates
  | Binary { left; right; _ } ->
      visit.expression left;
      visit.expression right
  | Range { start; stop; _ } ->
      Option.iter visit.expression start;
      Option.iter visit.expression stop
  | Quantified { binder; body; _ } ->
      (match binder with
      | Binder_in (bound, collection) ->
          visit.pattern bound;
          visit.expression collection
      | Binder_type (name, type_) ->
          visit.name name;
          walk_type_expression visit type_);
      visit.expression body
  | Return value -> Option.iter visit.expression value
  | List items -> List.iter visit.expression items
  | Map entries ->
      List.iter
        (fun (key, value) ->
          visit.expression key;
          visit.expression value)
        entries
  | Lambda { parameters; body } ->
      List.iter
        (fun (parameter : Syntax.lambda_parameter) ->
          visit.pattern parameter.pattern;
          Option.iter
            (fun (annotation : Syntax.parameter_annotation) ->
              walk_type_expression visit annotation.type_)
            parameter.annotation)
        parameters;
      walk_block visit body
  | If { condition; then_; else_ } -> (
      visit.expression condition;
      walk_block visit then_;
      match else_ with
      | Some (Else body) -> walk_block visit body
      | Some (Else_if value) -> visit.expression value
      | None -> ())
  | Match { scrutinees; arms } ->
      List.iter visit.expression scrutinees;
      List.iter
        (fun (arm : Syntax.arm) ->
          List.iter visit.pattern arm.patterns;
          Option.iter visit.expression arm.guard;
          visit.statement arm.body)
        arms
  | Provide { implementations; body } ->
      List.iter visit.expression implementations;
      walk_block visit body
  | Block body -> walk_block visit body

let walk_statement_children visit (statement : Syntax.statement) =
  match statement.kind with
  | Let { pattern; annotation; value; else_; _ } ->
      visit.pattern pattern;
      Option.iter (walk_type_expression visit) annotation;
      visit.expression value;
      Option.iter (walk_block visit) else_
  | Expression value | Assert { value; _ } -> visit.expression value
  | Assignment { target; value; _ } ->
      visit.expression target;
      visit.expression value
  | For { pattern; annotation; iterable; clauses; body; _ } ->
      visit.pattern pattern;
      Option.iter (walk_type_expression visit) annotation;
      visit.expression iterable;
      List.iter (walk_loop_clause visit) clauses;
      walk_block visit body
  | While { condition; clauses; body } ->
      visit.expression condition;
      List.iter (walk_loop_clause visit) clauses;
      walk_block visit body
  | Parallel body | Concurrent body | Proof body -> walk_block visit body
  | Statement_error -> ()

let walk_constant visit = function
  | Syntax.Module_constant path -> walk_path visit path
  | Type_constant (path, name) ->
      walk_path visit path;
      visit.name name

let walk_literal visit = function
  | Syntax.Literal_string literal -> walk_string_literal visit literal
  | Literal_integer _ | Literal_true | Literal_false -> ()

let walk_range_end visit (range_end : Syntax.range_end) =
  match range_end.kind with
  | End_literal literal -> walk_literal visit literal
  | End_constant constant -> walk_constant visit constant

let walk_pattern_field visit (field : Syntax.pattern_field) =
  match field.kind with
  | Named_field (name, inner) ->
      visit.name name;
      visit.pattern inner
  | Field inner -> visit.pattern inner
  | Rest -> ()

let walk_pattern_children visit (pattern : Syntax.pattern) =
  match pattern.kind with
  | Wildcard | Pattern_error -> ()
  | Binding name -> visit.name name
  | Qualified_constant constant -> walk_constant visit constant
  | Literal literal -> walk_literal visit literal
  | Pattern_range { start; stop; _ } ->
      walk_range_end visit start;
      walk_range_end visit stop
  | Variant { name; fields } ->
      visit.name name;
      Option.iter (List.iter (walk_pattern_field visit)) fields
  | Record fields -> List.iter (walk_pattern_field visit) fields
  | Tuple patterns | Alternatives patterns -> List.iter visit.pattern patterns

let walk_generic_parameter visit (parameter : Syntax.generic_parameter) =
  match parameter.kind with
  | Type_parameter (name, bounds) ->
      visit.name name;
      List.iter (walk_path_type visit) bounds
  | Value_parameter (name, type_) ->
      visit.name name;
      walk_type_expression visit type_
  | Generic_error -> ()

let walk_type_head visit (head : Syntax.type_head) =
  walk_path visit head.path;
  List.iter (walk_generic_parameter visit) head.generics

let walk_definition_name visit = function
  | Syntax.Plain_name name -> visit.name name
  | Member_name (head, name) ->
      walk_type_head visit head;
      visit.name name

let walk_parameter visit (parameter : Syntax.parameter) =
  match parameter.kind with
  | Named_parameter { name; type_; default; _ } ->
      visit.name name;
      walk_type_expression visit type_;
      Option.iter visit.expression default
  | Self_parameter _ | Parameter_error -> ()

let walk_signature_parts visit (signature : _ Syntax.signature) =
  List.iter (walk_generic_parameter visit) signature.generics;
  List.iter (walk_parameter visit) signature.parameters;
  (match signature.result with
  | Some (Returns type_ | Lends (_, type_)) -> walk_type_expression visit type_
  | None -> ());
  List.iter (walk_clause visit) signature.clauses

let walk_function_signature visit (signature : Syntax.definition_name Syntax.signature) =
  walk_definition_name visit signature.name;
  walk_signature_parts visit signature

let walk_method_signature visit (signature : Syntax.name Syntax.signature) =
  visit.name signature.name;
  walk_signature_parts visit signature

let walk_field visit (field : Syntax.field) =
  match field.kind with
  | Field_declaration { name; type_; default } ->
      visit.name name;
      walk_type_expression visit type_;
      Option.iter visit.expression default
  | Field_error -> ()

let walk_type_definition visit ({ name; generics; body; clauses; _ } : Syntax.type_definition) =
  visit.name name;
  List.iter (walk_generic_parameter visit) generics;
  (match body with
  | Fields fields -> List.iter (walk_field visit) fields
  | Variants variants ->
      List.iter
        (fun (variant : Syntax.variant) ->
          visit.name variant.name;
          Option.iter (List.iter (walk_field visit)) variant.fields)
        variants
  | Type_todo -> ());
  List.iter
    (fun (clause : Syntax.type_clause) ->
      match clause.kind with
      | Type_invariant value | Potential value -> visit.expression value
      | Derives traits -> List.iter (walk_path_type visit) traits)
    clauses

let walk_trait_header visit ({ name; generics; requires; members } : Syntax.trait_header) =
  visit.name name;
  List.iter (walk_generic_parameter visit) generics;
  List.iter (walk_path_type visit) requires;
  List.iter
    (fun (member : Syntax.trait_member Syntax.node) ->
      match member.kind with
      | Associated_type (name, bounds) ->
          visit.name name;
          List.iter (walk_path_type visit) bounds
      | Associated_capability name -> visit.name name
      | Law law ->
          visit.name law.name;
          List.iter (walk_parameter visit) law.parameters;
          List.iter visit.expression law.requires;
          walk_block visit law.body
      | Trait_member_error -> ())
    members

let walk_impl_header visit ({ trait_; type_; uses; members } : Syntax.impl_header) =
  walk_path_type visit trait_;
  walk_type_head visit type_;
  List.iter (walk_capability_reference visit) uses;
  List.iter
    (fun (member : Syntax.impl_member Syntax.node) ->
      match member.kind with
      | Associated_definition (name, type_) ->
          visit.name name;
          walk_type_expression visit type_
      | Capability_definition (name, capabilities) ->
          visit.name name;
          List.iter (walk_capability_use visit) capabilities
      | Impl_member_error -> ())
    members

let walk_trait_method visit (method_ : Syntax.trait_method) =
  match method_.kind with
  | Trait_method { signature; body } ->
      walk_method_signature visit signature;
      Option.iter (walk_block visit) body
  | Trait_method_error { name } -> Option.iter visit.name name

let walk_impl_method visit (method_ : Syntax.impl_method) =
  match method_.kind with
  | Impl_method { signature; body } ->
      walk_method_signature visit signature;
      walk_block visit body
  | Impl_method_error { name } -> Option.iter visit.name name

let walk_capability_method visit (method_ : Syntax.capability_method) =
  match method_.kind with
  | Capability_method signature -> walk_method_signature visit signature
  | Capability_method_error { name } -> Option.iter visit.name name

let walk_constant_definition visit ({ name; type_; value } : Syntax.constant_definition) =
  walk_definition_name visit name;
  walk_type_expression visit type_;
  visit.expression value

let walk_test_definition visit ({ name; uses; body } : Syntax.test_definition) =
  walk_string_literal visit name;
  List.iter (walk_capability_reference visit) uses;
  walk_block visit body

let walk_theorem_definition visit
    ({ name; generics; parameters; clauses; body } : Syntax.theorem_definition) =
  visit.name name;
  List.iter (walk_generic_parameter visit) generics;
  List.iter (walk_parameter visit) parameters;
  List.iter (walk_clause visit) clauses;
  walk_block visit body

let walk_law_proof_definition visit ({ trait_; law; type_; body } : Syntax.law_proof_definition) =
  walk_path_type visit trait_;
  visit.name law;
  walk_type_head visit type_;
  walk_block visit body

let walk_definition_children visit (definition : Syntax.definition) =
  match definition.kind with
  | Function { signature; body } ->
      walk_function_signature visit signature;
      walk_block visit body
  | Type_definition type_definition -> walk_type_definition visit type_definition
  | Trait { header; methods } ->
      walk_trait_header visit header;
      List.iter (walk_trait_method visit) methods
  | Impl { header; methods } ->
      walk_impl_header visit header;
      List.iter (walk_impl_method visit) methods
  | Capability { header; methods } ->
      visit.name header.name;
      List.iter (walk_capability_method visit) methods
  | Constant constant -> walk_constant_definition visit constant
  | Test test -> walk_test_definition visit test
  | Theorem theorem -> walk_theorem_definition visit theorem
  | Law_proof proof -> walk_law_proof_definition visit proof
  | Definition_error { name; _ } -> Option.iter (walk_definition_name visit) name

let make_deep_visitor visit =
  let rec deep =
    {
      expression =
        (fun value ->
          visit.expression value;
          walk_expression_children deep value);
      statement =
        (fun statement ->
          visit.statement statement;
          walk_statement_children deep statement);
      pattern =
        (fun pattern ->
          visit.pattern pattern;
          walk_pattern_children deep pattern);
      name = visit.name;
    }
  in
  deep

let make_expression_visitor on_expression =
  let rec visit =
    {
      ignore_all with
      expression = on_expression;
      statement = (fun statement -> walk_statement_children visit statement);
    }
  in
  visit

let walk_expression visit value = (make_deep_visitor visit).expression value

let contains_break (body : Syntax.block) =
  let has_break = ref false in
  let rec visit =
    {
      ignore_all with
      statement =
        (fun statement ->
          match statement.kind with
          | For _ | While _ -> ()
          | _ -> walk_statement_children visit statement);
      expression =
        (fun value ->
          match value.kind with
          | Break -> has_break := true
          | Lambda _ -> ()
          | _ -> walk_expression_children visit value);
    }
  in
  walk_block visit body;
  !has_break

let sort_names (spans : Source.Definition_span.t array) names =
  List.stable_sort
    (fun (left : Syntax.name) (right : Syntax.name) ->
      compare spans.(left.id).start spans.(right.id).start)
    names
