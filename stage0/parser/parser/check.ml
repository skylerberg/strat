type enclosing_loop = No_loop | In_loop | Across_lambda

type context = {
  is_specification : bool;
  allows_assert : bool;
  is_function_body : bool;
  enclosing_loop : enclosing_loop;
}

let plain =
  {
    is_specification = false;
    allows_assert = false;
    is_function_body = false;
    enclosing_loop = No_loop;
  }

let enter_specification context = { context with is_specification = true }
let enter_proof context = { context with is_specification = true; allows_assert = true }
let report cursor id problem = Cursor.report cursor (Cursor.read_file_span cursor id) problem

let rec check_expression cursor context (value : Syntax.expression) =
  (match value.kind with
  | Echo _ when context.is_specification -> report cursor value.id Echo_in_specification
  | Break | Continue -> check_loop_exit cursor context value
  | _ -> ());
  match value.kind with
  | Lambda { parameters; body; _ } ->
      List.iter
        (fun (parameter : Syntax.lambda_parameter) ->
          Option.iter
            (fun (annotation : Syntax.parameter_annotation) ->
              check_types cursor context annotation.type_)
            parameter.annotation)
        parameters;
      let enclosing_loop =
        match context.enclosing_loop with No_loop -> No_loop | _ -> Across_lambda
      in
      check_block cursor { context with allows_assert = false; enclosing_loop } body
  | _ -> check_parts cursor context value

and check_parts cursor context value =
  Syntax_walk.walk_expression_children
    {
      Syntax_walk.ignore_all with
      expression = check_expression cursor context;
      statement = check_statement cursor context;
    }
    value

and check_loop_exit cursor context (value : Syntax.expression) =
  let word : Syntax_catalog.Parsing.loop_exit =
    match value.kind with Break -> Break_exit | _ -> Continue_exit
  in
  match (context.enclosing_loop, value.kind) with
  | In_loop, _ -> ()
  | No_loop, _ -> report cursor value.id (Loop_exit_outside_loop word)
  | Across_lambda, _ -> report cursor value.id (Loop_exit_across_lambda word)

and check_block cursor context (body : Syntax.block) =
  List.iter (check_statement cursor context) body.statements

and check_types ?(parameter = false) cursor context type_ =
  check_placement cursor ~top:parameter type_;
  Syntax_walk.walk_type_expression
    {
      Syntax_walk.ignore_all with
      expression = check_expression cursor (enter_specification context);
    }
    type_

and check_placement cursor ~top (type_ : Syntax.type_expression) =
  match type_.kind with
  | Function_type { parameters; return_type; clauses; _ } ->
      if not top then
        List.iter
          (fun (clause : Syntax.clause) ->
            match clause.kind with
            | Requires _ -> report cursor clause.id Misplaced_callback_requires
            | Ensures _ -> report cursor clause.id Misplaced_callback_ensures
            | _ -> ())
          clauses;
      List.iter
        (fun (parameter : Syntax.function_parameter) ->
          check_placement cursor ~top:false parameter.type_)
        parameters;
      Option.iter (check_placement cursor ~top:false) return_type
  | Path_type path -> check_path_placement cursor path
  | Tuple_type elements -> List.iter (check_placement cursor ~top:false) elements
  | View_type viewed -> check_placement cursor ~top:false viewed
  | Mut_type borrowed -> check_placement cursor ~top:false borrowed
  | Self_type _ | Associated _ | Type_error -> ()

and check_path_placement cursor (path : Syntax.path_type) =
  List.iter
    (function
      | Syntax.Type_argument type_ | Constraint (_, type_) ->
          check_placement cursor ~top:false type_
      | Count _ | Count_name _ -> ())
    path.arguments

and check_loop_clauses cursor context clauses =
  let visit =
    {
      Syntax_walk.ignore_all with
      expression = check_expression cursor (enter_specification context);
    }
  in
  List.iter (Syntax_walk.walk_loop_clause visit) clauses

and check_statement cursor context (statement : Syntax.statement) =
  match statement.kind with
  | Let { annotation; value; else_; _ } ->
      Option.iter (check_types cursor context) annotation;
      check_expression cursor context value;
      Option.iter (check_block cursor context) else_
  | For { annotation; iterable; clauses; body; _ } ->
      Option.iter (check_types cursor context) annotation;
      check_expression cursor context iterable;
      check_loop_clauses cursor context clauses;
      check_block cursor { context with enclosing_loop = In_loop } body
  | While { condition; clauses; body } ->
      check_expression cursor context condition;
      check_loop_clauses cursor context clauses;
      check_block cursor { context with enclosing_loop = In_loop } body
  | Concurrent body -> check_block cursor context body
  | Proof body ->
      if not context.is_function_body then report cursor statement.id Misplaced_proof;
      check_block cursor (enter_proof context) body
  | Assert _ ->
      if not context.allows_assert then report cursor statement.id Misplaced_assert;
      check_statement_parts cursor context statement
  | Expression _ | Assignment _ | Statement_error -> check_statement_parts cursor context statement

and check_statement_parts cursor context (parent : Syntax.statement) =
  Syntax_walk.walk_statement_children
    {
      Syntax_walk.ignore_all with
      expression = check_expression cursor context;
      statement = check_statement cursor context;
    }
    parent

let rec has_mut_type (type_ : Syntax.type_expression) =
  match type_.kind with
  | Mut_type _ -> true
  | View_type inner -> has_mut_type inner
  | Tuple_type elements -> List.exists has_mut_type elements
  | Path_type path ->
      List.exists
        (function
          | Syntax.Type_argument argument | Constraint (_, argument) -> has_mut_type argument
          | Count _ | Count_name _ -> false)
        path.arguments
  | Function_type _ | Self_type _ | Associated _ | Type_error -> false

let check_parameters ?(returns_mut = false) cursor (parameters : Syntax.parameter list) =
  List.iter
    (fun (parameter : Syntax.parameter) ->
      match parameter.kind with
      | Named_parameter { name; type_; default; _ } ->
          if name.text = "result" then report cursor name.id Parameter_named_result;
          if returns_mut && name.text = "final" then
            report cursor name.id Borrow_parameter_named_final;
          check_types ~parameter:true cursor plain type_;
          Option.iter (check_expression cursor plain) default
      | Self_parameter _ | Parameter_error -> ())
    parameters

let rec check_trait_arguments cursor (trait_ : Syntax.path_type) =
  List.iter
    (function
      | Syntax.Type_argument type_ | Constraint (_, type_) -> check_trait_argument cursor type_
      | Count _ | Count_name _ -> ())
    trait_.arguments

and check_trait_argument cursor (type_ : Syntax.type_expression) =
  let report_associated_type () =
    report cursor type_.id
      (Associated_type_argument { argument = Cursor.read_file_span cursor type_.id })
  in
  match type_.kind with
  | Path_type path -> check_trait_arguments cursor path
  | Function_type _ -> report cursor type_.id Function_type_argument
  | Associated _ | Self_type (Some _) -> report_associated_type ()
  | Tuple_type elements -> List.iter (check_trait_argument cursor) elements
  | View_type viewed -> check_trait_argument cursor viewed
  | Mut_type borrowed -> check_trait_argument cursor borrowed
  | Self_type None | Type_error -> ()

let check_header_trait cursor (trait_ : Syntax.path_type) =
  List.iter
    (function
      | Syntax.Constraint (name, type_) ->
          let span =
            Cursor.make_file_span cursor
              (Source.Definition_span.make (Cursor.read_span cursor name.id).start
                 (Cursor.read_span cursor type_.id).stop)
          in
          Cursor.report cursor span
            (Constraint_on_trait
               {
                 constraint_ = span;
                 name = name.text;
                 chosen = Cursor.read_file_span cursor type_.id;
               })
      | Type_argument _ | Count _ | Count_name _ -> ())
    trait_.arguments;
  check_trait_arguments cursor trait_

let make_specification_visitor cursor =
  { Syntax_walk.ignore_all with expression = check_expression cursor (enter_specification plain) }

let check_clauses cursor clauses =
  List.iter (Syntax_walk.walk_clause (make_specification_visitor cursor)) clauses

let check_generic_parameters cursor generics =
  List.iter (Syntax_walk.walk_generic_parameter (make_specification_visitor cursor)) generics

let check_function_name cursor (name : Syntax.definition_name) =
  let name = match name with Plain_name name | Member_name (_, name) -> name in
  if name.text = "old" then report cursor name.id Function_named_old
  else if name.text = "identical" then report cursor name.id Function_named_identical

let check_proof_signature cursor (signature : Syntax.signature) =
  let reject_mode id = function
    | Some Syntax.Mut -> report cursor id (Not_in_proof_function Proof_mut_parameter)
    | Some Syntax.Own -> report cursor id (Not_in_proof_function Proof_own_parameter)
    | None -> ()
  in
  List.iter
    (fun (parameter : Syntax.parameter) ->
      match parameter.kind with
      | Self_parameter mode | Named_parameter { mode; _ } -> reject_mode parameter.id mode
      | Parameter_error -> ())
    signature.parameters;
  (match signature.result with
  | Some type_ when has_mut_type type_ ->
      report cursor type_.id (Not_in_proof_function Proof_mut_result)
  | Some _ | None -> ());
  List.iter
    (fun (clause : Syntax.clause) ->
      match clause.kind with
      | Uses _ -> report cursor clause.id (Not_in_proof_function Proof_uses)
      | Cost _ -> report cursor clause.id (Not_in_proof_function Proof_cost)
      | Modifies _ -> report cursor clause.id (Not_in_proof_function Proof_modifies)
      | Views _ -> report cursor clause.id (Not_in_proof_function Proof_views)
      | Requires _ | Ensures _ | Decreases _ | Clause_error -> ())
    signature.clauses

let check_signature cursor (signature : Syntax.signature) =
  check_function_name cursor signature.name;
  Syntax_walk.walk_definition_name (make_specification_visitor cursor) signature.name;
  check_generic_parameters cursor signature.generics;
  let returns_mut = Option.fold ~none:false ~some:has_mut_type signature.result in
  check_parameters ~returns_mut cursor signature.parameters;
  Option.iter (check_types cursor plain) signature.result;
  check_clauses cursor signature.clauses;
  if signature.is_proof_fn then check_proof_signature cursor signature

let check_function_definition cursor (definition : Syntax.function_definition) =
  check_signature cursor definition.signature;
  check_block cursor
    { plain with is_function_body = true; is_specification = definition.signature.is_proof_fn }
    definition.body

let check_fields cursor (fields : Syntax.field list) =
  List.iter
    (fun (field : Syntax.field) ->
      match field.kind with
      | Field_declaration { type_; default; _ } ->
          check_types cursor plain type_;
          Option.iter (check_expression cursor plain) default
      | Field_error -> ())
    fields

let check_definition cursor (definition : Syntax.definition) =
  match definition.kind with
  | Function function_ -> check_function_definition cursor function_
  | Method_declaration declared -> check_signature cursor declared
  | Type_definition { generics; body; clauses; _ } ->
      check_generic_parameters cursor generics;
      (match body with
      | Fields list -> check_fields cursor list
      | Variants variants ->
          List.iter
            (fun (variant : Syntax.variant) -> Option.iter (check_fields cursor) variant.fields)
            variants
      | Type_todo -> ());
      List.iter
        (fun (clause : Syntax.type_clause) ->
          match clause.kind with
          | Type_invariant value | Potential value ->
              check_expression cursor (enter_specification plain) value
          | Derives _ -> ())
        clauses
  | Trait { generics; members; _ } ->
      check_generic_parameters cursor generics;
      List.iter
        (fun (member : Syntax.trait_member Syntax.node) ->
          match member.kind with
          | Law law ->
              check_parameters cursor law.parameters;
              List.iter (check_expression cursor (enter_specification plain)) law.requires;
              check_block cursor (enter_specification plain) law.body
          | Associated_type _ | Associated_capability _ | Trait_member_error -> ())
        members
  | Impl { trait_; type_; members } ->
      check_header_trait cursor trait_;
      check_generic_parameters cursor type_.generics;
      List.iter
        (fun (member : Syntax.impl_member Syntax.node) ->
          match member.kind with
          | Associated_definition (_, type_) -> check_types cursor plain type_
          | Capability_definition _ | Impl_member_error -> ())
        members
  | Capability_impl { capability; type_; _ } ->
      check_header_trait cursor capability;
      check_generic_parameters cursor type_.generics
  | Capability _ -> ()
  | Constant { type_; value; _ } ->
      check_types cursor plain type_;
      check_expression cursor plain value
  | Test { body; _ } -> check_block cursor { plain with allows_assert = true } body
  | Theorem { generics; parameters = theorem_parameters; clauses = theorem_clauses; body; _ } ->
      check_generic_parameters cursor generics;
      check_parameters cursor theorem_parameters;
      check_clauses cursor theorem_clauses;
      check_block cursor (enter_proof plain) body
  | Law_proof { body; _ } -> check_block cursor (enter_proof plain) body
  | Definition_error _ -> ()
