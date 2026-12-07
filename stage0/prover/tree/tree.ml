type specification_function = Core.specification_function

type ghost_reason =
  | Written
  | Generated of { origin : Source.origin; check : Catalog.Ghost.generated_check }

type rvalue =
  | Operand of Mir.operand
  | Operation of {
      operation : Intrinsic.scalar;
      type_arguments : Types.argument list;
      operands : Mir.operand list;
    }
  | Compare of { comparison : Language.Comparison.t; left : Mir.operand; right : Mir.operand }
  | Not of Mir.operand
  | Construct of { variant : string option; fields : (string * Mir.operand) list; type_ : Types.ty }
  | Tuple of Mir.operand list
  | Array of Mir.operand list
  | Is_variant of { place : Mir.place; variant : string }
  | Convert of {
      conversion : Core.conversion;
      value : Mir.operand;
      converts_function_expression : bool;
    }
  | Copy of Mir.operand
  | Function_value of { path : Path.t; instantiation : Types.instantiation; is_argument : bool }
  | Lambda of { body : int; captures : Mir.capture list; is_argument : bool }
  | Value_parameter of Types.parameter
  | Specification of specification

and choice =
  | Conditional of { condition : block; then_ : block; else_ : block }
  | Cases of case list
  | Connective of { connective : Language.Connective.t; left : block; right : block }

and specification =
  | Result
  | Entry of Mir.local
  | Visited
  | Final_result
  | Identical of Mir.operand * Mir.operand
  | Applied of {
      function_ : specification_function;
      arguments : Mir.operand list;
      unconverted : Types.ty list;
    }
  | Method_cost of { metric : Language.Metric.t; method_ : Mir.operand Mir.target }
  | Map of (Mir.operand * Mir.operand) list
  | Quantified of {
      quantifier : Language.Quantifier.t;
      range : quantifier_range;
      parameter : Mir.local;
      matches : block;
      body : block;
    }
  | Ghost_call of { function_ : int; arguments : Mir.operand list }
  | Ghost of int

and case = { tests : block; guard : block option; value : block }

and quantifier_range =
  | Over_type of Types.ty
  | Over_range of { start : Mir.operand; stop : Mir.operand; inclusive : bool }

and block = { statements : statement list; value : Mir.operand option }

and formula = {
  parameters : Mir.local list;
  locals : Mir.local_info array;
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
  | Invariant of { clause : formula; reason : ghost_reason }
  | Decreases of formula list
  | Cost of cost

and quantified = { quantifier : Language.Quantifier.t; decides : Mir.local }

and loop = {
  node : Mir.node;
  clauses : loop_clause list;
  schedule : Language.Loop_mode.t;
  origin : Source.origin;
  quantified : quantified option;
}

and elements = { element : Mir.loop_element; collection : Mir.place; count : block }

and compared = {
  statements : statement list;
  comparison : Language.Comparison.t;
  left : Mir.operand;
  right : Mir.operand;
}

and early_exit = { resumed : block; returned : Mir.local option }
and statement = { kind : statement_kind; origin : Source.origin }

and basic =
  | Assign of { target : Mir.place; value : rvalue }
  | Call of { destination : Mir.place option; call : Mir.call }
  | Lend of { part : Mir.local; call : Mir.call }
  | Live of Mir.local list
  | Dead of Mir.local list
  | Assert of Mir.operand
  | Echo of Mir.operand
  | Loan_start of {
      loan : int;
      borrowed : Mir.operand;
      mode : Language.Mode.t;
      duration : Mir.loan_duration;
    }
  | Loan_end of int list
  | Ghost_assert of { condition : formula; by_bit_vector : bool; reason : ghost_reason }
  | Ghost_assign of { ghost : Mir.local; value : formula }
  | Ghost_choose of {
      ghost : Mir.local;
      condition : formula;
      witness : formula;
      reason : ghost_reason;
    }
  | Proof of nested_tree
  | Evaluated_assert of nested_tree

and statement_kind =
  | Basic of basic
  | Choose of { target : Mir.place; choice : choice }
  | Assert_by_bit_vector of { condition : Mir.operand; names : Mir.local list; code : block }
  | While of {
      loop : loop;
      condition : block;
      body : block;
      failed : statement list;
      compared : compared option;
    }
  | For of {
      loop : loop;
      iteration : Mir.iteration;
      part : Mir.local;
      elements : elements option;
      bindings : block;
      body : block;
    }
  | Fork of { fork : Mir.node; branches : block list }
  | Provide of {
      target : Mir.place;
      provided : Mir.provided list;
      can_use_tasks : bool;
      body : block;
    }
  | Resume of { winner : Mir.local; exits : early_exit list }
  | Yield of Mir.operand
  | Jump of jump

and jump =
  | Return of Mir.operand option
  | Break
  | Continue
  | Cancel of {
      task : Mir.task;
      winner : Mir.local;
      number : int;
      returned : (Mir.operand * Mir.local) option;
    }
  | Unreachable
  | Written_unreachable
  | Todo

and body = {
  parameters : Mir.local list;
  captures : Mir.local list;
  locals : Mir.local_info array;
  code : block;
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
}

and ghost_declaration = { ghost_type : Types.ty; initial : formula }
and nested_tree = { body : body; lambdas : body array }

and t = {
  body : body;
  lambdas : body array;
  ghosts : ghost_declaration array;
  ghost_functions : ghost_function array;
}

type requirement = { clause : formula; is_executable : bool }
type conditional_use = { capability : Types.capability; unless : requirement list }

type callback = {
  parameters : Mir.source_local list;
  requires : formula list;
  ensures : formula list;
}

type parameter = { local : Mir.source_local; mode : Language.Mode.t; type_ : Types.ty }

type contract = {
  parameters : parameter list;
  conditional_uses : conditional_use list;
  requires : requirement list;
  ensures : formula list;
  decreases : formula list;
  costs : cost list;
  callbacks : (int * callback) list;
  transparent_body : Source.origin option;
}

type type_clauses = { invariants : requirement list; potential : formula option }

type law = {
  name : string;
  parameters : (Mir.source_local * Types.ty) list;
  requires : formula list;
  states : formula;
}
