type node = Core.id
type source_local = Core.local
type 'operand target = 'operand Core.target
type provided_capability = Core.provided
type specification_function = Core.specification_function
type local = int

type local_kind =
  | Source of { local : source_local; mode : Language.Mode.t; is_var : bool; is_binding : bool }
  | Temporary
  | Lent of Language.Mode.t

type local_info = {
  kind : local_kind;
  type_ : Types.ty;
  origin : Source.origin;
  has_several_bindings : bool;
  is_bound_from_a_local : bool;
}

type constant = Unit | Integer of Z.t | Float of float | Boolean of bool

type place = { root : root; projections : projection list }

and root =
  | Local of local
  | Constant of { path : Path.t; substitution : Types.substitution }
  | Literal of { value : Language.Literal.t; type_ : Types.ty }

and projection =
  | Field of string
  | Variant_field of { variant : string; field : string }
  | Element of { node : node; index : operand; sequence : Types.ty; origin : Source.origin }
  | Range of {
      node : node;
      start : operand;
      stop : operand option;
      sequence : Types.ty;
      origin : Source.origin;
    }

and operand =
  | Use of { place : place; type_ : Types.ty; origin : Source.origin }
  | Borrow of { place : place; type_ : Types.ty; mode : Language.Mode.t; origin : Source.origin }
  | Take of { place : place; type_ : Types.ty; origin : Source.origin }
  | Immediate of { value : constant; type_ : Types.ty }

type callee = { target : operand target; uses : Types.capability_set }

type function_argument =
  | Function_reference of { path : Path.t; origin : Source.origin }
  | Lambda_expression of { body : int; origin : Source.origin; type_ : Types.ty }

type argument = {
  mode : Language.Mode.t;
  value : operand;
  function_ : function_argument option;
  is_lent_capture : bool;
}

type call = { callee : callee; arguments : argument list; origin : Source.origin }
type capture = { local : source_local; type_ : Types.ty; place : place; is_modified : bool }

type provided = {
  mode : Language.Mode.t;
  value : operand;
  type_ : Types.ty;
  provides : provided_capability list;
  origin : Source.origin;
}

type loan_duration =
  | Loop_body
  | Provide_body
  | Rest_of_statement
  | Operand_evaluation
  | Alias_scope of source_local

type task = Branch of { fork : node; index : int } | Iteration of { loop : node }

type iteration =
  | Range of { start : operand; stop : operand; inclusive : bool }
  | Pull of { cursor : place; next : callee; next_origin : Source.origin }

type ghost_reason =
  | Written
  | Generated of { origin : Source.origin; check : Catalog.Ghost.generated_check }

type rvalue =
  | Operand of operand
  | Operation of {
      operation : Intrinsic.scalar;
      type_arguments : Types.argument list;
      operands : operand list;
    }
  | Compare of { comparison : Language.Comparison.t; left : operand; right : operand }
  | Not of operand
  | Construct of { variant : string option; fields : (string * operand) list; type_ : Types.ty }
  | Array of operand list
  | Is_variant of { place : place; variant : string }
  | Convert of { conversion : Core.conversion; value : operand }
  | Copy of operand
  | Function_value of { path : Path.t; instantiation : Types.instantiation; is_argument : bool }
  | Lambda of { body : int; captures : capture list; is_argument : bool }
  | Value_parameter of Types.parameter
  | Specification of specification

and choice =
  | Conditional of { condition : block; then_ : block; else_ : block }
  | Cases of case list
  | Connective of { connective : Language.Connective.t; left : block; right : block }

and specification =
  | Result
  | Entry of local
  | Visited
  | Final_result
  | Identical of operand * operand
  | Applied of {
      function_ : specification_function;
      arguments : operand list;
      unconverted : Types.ty list;
    }
  | Callee_cost of { metric : Language.Metric.t; callee : operand target }
  | Map of (operand * operand) list
  | Quantified of {
      quantifier : Language.Quantifier.t;
      range : quantifier_range;
      parameter : local;
      matches : block;
      body : block;
    }
  | Ghost_call of { function_ : int; arguments : operand list }
  | Ghost of int
  | Ghost_sum of { function_ : int; elements : operand }
  | Seed_total of operand

and case = { tests : block; guard : block option; value : block }

and quantifier_range =
  | Over_type of Types.ty
  | Over_range of { start : operand; stop : operand; inclusive : bool }

and block = { statements : statement list; value : operand option }

and formula = {
  parameters : local list;
  locals : local_info array;
  value : block;
  type_ : Types.ty;
  origin : Source.origin;
  lambdas : body array;
  holds_when : Types.condition;
}

and bound = Order_of of formula | At_most of formula | Exactly of formula

and cost = {
  origin : Source.origin;
  amortized : bool;
  expected : bool;
  resource : Core.resource;
  bound : bound;
  holds_when : Types.condition;
}

and loop_clause =
  | Invariant of { clause : formula; arguments : operand list; reason : ghost_reason }
  | Decreases of formula list
  | Cost of cost

and quantified = { quantifier : Language.Quantifier.t; decides : local }

and loop = {
  node : node;
  clauses : loop_clause list;
  schedule : Language.Loop_mode.t;
  origin : Source.origin;
  quantified : quantified option;
}

and elements = { element : loop_element; collection : place; count : block }

and loop_element =
  | From_call of local
  | Sequence_element of { place : place; mode : Language.Mode.t }

and compared = {
  statements : statement list;
  comparison : Language.Comparison.t;
  left : operand;
  right : operand;
}

and early_exit = { resumed : block; returned : local option }
and statement = { kind : statement_kind; origin : Source.origin }

and basic =
  | Assign of { target : place; value : rvalue }
  | Call of { destination : place option; call : call }
  | Lend of { part : local; call : call }
  | Live of local list
  | Dead of local list
  | Assert of operand
  | Echo of operand
  | Loan_start of {
      loan : int;
      borrowed : operand;
      mode : Language.Mode.t;
      duration : loan_duration;
    }
  | Loan_end of int list
  | Ghost_assert of {
      condition : formula;
      by_bit_vector : bool;
      arguments : operand list;
      reason : ghost_reason;
    }
  | Ghost_assign of { ghost : local; value : formula; arguments : operand list }
  | Ghost_choose of {
      ghost : local;
      condition : formula;
      witness : formula;
      arguments : operand list;
      reason : ghost_reason;
    }
  | Proof of nested_tree
  | Evaluated_assert of nested_tree

and statement_kind =
  | Basic of basic
  | Choose of { target : place; choice : choice }
  | Assert_by_bit_vector of { condition : operand; names : local list; code : block }
  | While of {
      loop : loop;
      condition : block;
      body : block;
      failed : statement list;
      compared : compared option;
    }
  | For of {
      loop : loop;
      iteration : iteration;
      part : local;
      elements : elements option;
      bindings : block;
      body : block;
    }
  | Fork of { fork : node; concurrent : bool; branches : block list }
  | Provide of { target : place; provided : provided list; can_use_tasks : bool; body : block }
  | Resume of { winner : local; exits : early_exit list }
  | Yield of operand
  | Jump of jump

and jump =
  | Return of operand option
  | Break
  | Continue
  | Cancel of { task : task; winner : local; number : int; returned : (operand * local) option }
  | Unreachable
  | Written_unreachable
  | Todo

and body = {
  parameters : local list;
  captures : local list;
  locals : local_info array;
  statements : statement list;
  is_functional : bool;
  value_type : Types.ty option;
  modifies : Types.modified list;
}

and ghost_definition =
  | Defined of formula
  | Abstract of { ensures : formula list; witness : formula; reason : ghost_reason }

and ghost_function = {
  parameter_types : Types.ty list;
  result_type : Types.ty;
  definition : ghost_definition;
  substitution : Types.substitution;
}

and ghost_declaration = { ghost_type : Types.ty; initial : formula option }
and nested_tree = { body : body; lambdas : body array }

and t = {
  body : body;
  lambdas : body array;
  ghosts : ghost_declaration array;
  ghost_functions : ghost_function array;
}

let rec reaches_end statements = List.for_all falls_through statements

and falls_through (statement : statement) =
  match statement.kind with
  | Jump _ -> false
  | Choose { choice = Conditional { then_; else_; _ }; _ } ->
      reaches_end then_.statements || reaches_end else_.statements
  | Choose { choice = Cases cases; _ } ->
      List.exists (fun (case : case) -> reaches_end case.value.statements) cases
  | Provide { body; _ } -> reaches_end body.statements
  | Basic _
  | Choose { choice = Connective _; _ }
  | Assert_by_bit_vector _ | While _ | For _ | Fork _ | Resume _ | Yield _ ->
      true

let make_body ~parameters ~captures ~locals ~statements ~is_functional ~value_type ~modifies =
  if reaches_end statements then
    Compiler_bug.raise_bug ~stage:"MIR" "a body whose end control reaches";
  { parameters; captures; locals; statements; is_functional; value_type; modifies }

let with_statements (body : body) statements =
  make_body ~parameters:body.parameters ~captures:body.captures ~locals:body.locals ~statements
    ~is_functional:body.is_functional ~value_type:body.value_type ~modifies:body.modifies

type 'code default = { variant : string option; name : string; value : 'code }
type conditional_use = { capability : Types.capability; unless : formula list }
type callback = { inputs : source_local list; requires : formula list; ensures : formula list }
type parameter = { local : source_local; mode : Language.Mode.t; type_ : Types.ty }

type contract = {
  parameters : parameter list;
  conditional_uses : conditional_use list;
  requires : formula list;
  ensures : formula list;
  decreases : formula list;
  costs : cost list;
  callbacks : (int * callback) list;
}

type type_clauses = {
  invariants : formula list;
  potential : formula option;
  potential_bound : formula option;
}

type law = {
  name : string;
  parameters : (source_local * Types.ty) list;
  requires : formula list;
  states : formula;
}
