type desugaring = Source.desugaring = Rewrite | For_loop | Quantifier | Try

type origin = Source.origin =
  | Written of Source.node_id
  | Desugared of { construct : Source.node_id; desugaring : desugaring }

type pattern_constant =
  | Boolean_constant of bool
  | Integer_constant of Z.t
  | String_constant of string
  | Named_constant of Path.t

type range_bound = Integer_bound of Z.t | Constant_bound of Path.t

type callee = { target : operand Shared_types.target; uses : Types.capability_set }

and call = {
  callee : callee;
  arguments : argument list;
  evaluation_order : int list;
  lends : Language.Mode.t option;
  lending_arguments : lending_argument list;
}

and lending_argument = { position : int; extends_value : bool }
and argument = { mode : Language.Mode.t; value : operand }
and operand = Place of place | Value of expression

and place =
  | Local of { local : Shared_types.local; type_ : Types.ty; origin : origin }
  | Constant of {
      path : Path.t;
      substitution : Types.substitution;
      type_ : Types.ty;
      origin : origin;
    }
  | Field of { base : place; field : string; type_ : Types.ty; origin : origin }
  | Element of {
      id : Shared_types.id;
      base : place;
      index : expression;
      type_ : Types.ty;
      origin : origin;
    }
  | Range of {
      id : Shared_types.id;
      base : place;
      start : expression;
      stop : expression option;
      type_ : Types.ty;
      origin : origin;
    }
  | Lent of expression
  | Temporary of expression

and expression = { id : Shared_types.id; origin : origin; type_ : Types.ty; kind : kind }

and kind =
  | Integer of Z.t
  | Float of float
  | Boolean of bool
  | Literal of Language.Literal.t
  | Use of place
  | Copy of operand
  | Function_value of { path : Path.t; instantiation : Types.instantiation }
  | Value_parameter of Types.parameter
  | Lambda of {
      parameters : pattern list;
      captures : capture list;
      body : block;
      result : Types.ty;
    }
  | Construct of { variant : string option; fields : (string * operand) list }
  | Collection_literal of { elements : expression list; construction : construction }
  | Map_literal of { entries : (expression * expression) list }
  | Record_update of { base : expression; updates : (string list * expression) list }
  | Call of call
  | Operator of { operation : Intrinsic.scalar; arguments : expression list }
  | Compare of { comparison : Language.Comparison.t; left : expression; right : expression }
  | Not of expression
  | Connective of { connective : Language.Connective.t; left : expression; right : expression }
  | Matches of { value : operand; pattern : pattern }
  | Convert of { conversion : Shared_types.conversion; value : expression }
  | If of { condition : expression; then_ : block; else_ : block option }
  | Match of { scrutinees : operand list; arms : arm list }
  | Block of block
  | Provide of { implementations : implementation list; body : block }
  | Return of expression option
  | Break
  | Continue
  | Todo
  | Unreachable
  | Echo of expression
  | Result
  | Old of expression
  | Current_target
  | Quantified of { quantifier : Language.Quantifier.t; binder : binder; body : expression }
  | Visited
  | Final_result
  | Identical of expression * expression
  | Specification_function of {
      function_ : Shared_types.specification_function;
      arguments : expression list;
    }
  | Method_cost of { metric : Language.Metric.t; method_ : operand Shared_types.target }

and capture = { local : Shared_types.local; type_ : Types.ty }
and construction = Array | Specification_only

and binder =
  | Over_type of { local : Shared_types.local; type_ : Types.ty }
  | Over_range of { pattern : pattern; start : expression; stop : expression; inclusive : bool }
  | Over_elements of { pattern : pattern; elements : elements }

and implementation = {
  origin : origin;
  mode : Language.Mode.t;
  value : operand;
  type_ : Types.ty;
  provides : Shared_types.provided list;
}

and block = { statements : statement list; value : expression option }
and statement = { id : Shared_types.id; origin : origin; kind : statement_kind }

and statement_kind =
  | Let of { pattern : pattern; value : operand; else_ : block option }
  | Evaluate of expression
  | Assign of { target : place; value : expression }
  | Compound_assign of {
      target : place;
      operand : operand;
      bound : Shared_types.local;
      value : expression;
    }
  | For of {
      pattern : pattern;
      iteration : iteration;
      clauses : loop_clause conditional list;
      body : block;
      mode : Language.Loop_mode.t;
    }
  | While of { condition : expression; clauses : loop_clause conditional list; body : block }
  | Parallel of statement list
  | Concurrent of statement list
  | Proof of block
  | Assert of { condition : condition; by : Language.Proof_method.t option }
  | Yield of { mode : Language.Mode.t; part : operand }

and iteration =
  | Integer_range of { start : expression; stop : expression; inclusive : bool }
  | Elements of elements
  | Cursor of { cursor : place; next : callee; next_origin : origin }

and elements = { count : expression; position : pattern; element : place; lends : Language.Mode.t }
and loop_clause = Invariant of expression | Decreases of expression list | Cost of cost
and 'clause conditional = { holds_when : Types.condition; clause : 'clause }
and cost = { origin : origin; amortized : bool; resource : Shared_types.resource; bound : bound }
and bound = Order_of of expression | At_most of expression | Exactly of expression
and condition = { value : expression; executable : bool }
and arm = { patterns : pattern list; guard : expression option; body : block; origin : origin }
and pattern = { id : Shared_types.id; origin : origin; type_ : Types.ty; kind : pattern_kind }

and pattern_kind =
  | Wildcard
  | Bind of { local : Shared_types.local; is_var : bool; mode : Language.Mode.t; may_alias : bool }
  | Variant of { variant : string; fields : (string * pattern) list }
  | Record of (string * pattern) list
  | Literal of pattern_constant
  | Range of { start : range_bound; stop : range_bound; inclusive : bool }
  | Equal_to of { value : pattern_constant; equal : callee }
  | Alternatives of pattern list

type parameter = {
  local : Shared_types.local;
  mode : Language.Mode.t;
  type_ : Types.ty;
  default : expression option;
  callback_contract : callback_contract option;
}

and callback_contract = {
  inputs : Shared_types.local list;
  requires : expression list;
  ensures : expression list;
}

type conditional_use = { capability : Types.capability; unless : expression list }

type contract = {
  conditional_uses : conditional_use list;
  requires : condition conditional list;
  ensures : expression conditional list;
  decreases : expression conditional list;
  costs : cost conditional list;
}

type law = {
  name : string;
  parameters : parameter list;
  requires : expression list;
  body : block;
  origin : origin;
}

type definition =
  | Function of { parameters : parameter list; contract : contract; body : block option }
  | Type of {
      defaults : (string option * string * expression) list;
      invariants : condition list;
      potential : expression option;
    }
  | Trait of law list
  | Constant of expression option
  | Test of block option
  | Law_proof of { parameters : parameter list; body : block option }
  | Empty

type t = { definition : definition; origin : origin }
