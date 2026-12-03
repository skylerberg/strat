type t = {
  declarations : Mir.ghost_declaration Dynarray.t;
  functions : Mir.ghost_function Dynarray.t;
}

let create (code : Mir.t) =
  {
    declarations = Dynarray.of_array code.ghosts;
    functions = Dynarray.of_array code.ghost_functions;
  }

let finish table (code : Mir.t) =
  {
    code with
    ghosts = Dynarray.to_array table.declarations;
    ghost_functions = Dynarray.to_array table.functions;
  }

let declare table ~type_ ~initial =
  let ghost = Dynarray.length table.declarations in
  Dynarray.add_last table.declarations { ghost_type = type_; initial };
  ghost

let declare_counter table ~origin =
  declare table ~type_:Types.Integer
    ~initial:(Some (Term.compile ~origin ~arguments:[] ~type_:Types.Integer Term.zero))

let declare_snapshot table ~type_ = declare table ~type_ ~initial:None

let define table ~parameter_types ~result_type ?(substitution = Types.no_substitution) definition =
  let function_ = Dynarray.length table.functions in
  Dynarray.add_last table.functions { parameter_types; result_type; definition; substitution };
  function_

let read_operand : Mir.operand -> Mir.operand = function
  | Use { place; type_; origin }
  | Borrow { place; type_; origin; _ }
  | Take { place; type_; origin } ->
      Use { place; type_; origin }
  | Immediate _ as immediate -> immediate

let assign ~origin ghost term : Mir.statement =
  let arguments = Term.list_reads [ term ] in
  {
    kind =
      Basic
        (Ghost_assign
           {
             ghost;
             value = Term.compile ~origin ~arguments ~type_:(Term.type_of term) term;
             arguments;
           });
    origin;
  }

let add_to ~origin ghost term = assign ~origin ghost (Term.add (Term.counter ghost) term)
let generated origin check : Mir.ghost_reason = Generated { origin; check }

let assert_ ~origin ~check ~holds_when term : Mir.statement =
  let arguments = Term.list_reads [ term ] in
  {
    kind =
      Basic
        (Ghost_assert
           {
             condition =
               { (Term.compile ~origin ~arguments ~type_:Types.bool term) with holds_when };
             by_bit_vector = false;
             arguments;
             reason = generated origin check;
           });
    origin;
  }

let choose ~origin ghost ~condition ~witness ~check : Mir.statement =
  let arguments = Term.list_reads [ condition; witness ] in
  {
    kind =
      Basic
        (Ghost_choose
           {
             ghost;
             condition = Term.compile ~origin ~arguments ~type_:Types.bool condition;
             witness = Term.compile ~origin ~arguments ~type_:Types.Integer witness;
             arguments;
             reason = generated origin check;
           });
    origin;
  }

let invariant ~origin ~check ~holds_when term : Mir.loop_clause =
  let arguments = Term.list_reads [ term ] in
  Invariant
    {
      clause = { (Term.compile ~origin ~arguments ~type_:Types.bool term) with holds_when };
      arguments;
      reason = generated origin check;
    }
