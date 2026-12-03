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
    ~initial:(Term.compile ~origin ~parameter_types:[] ~type_:Types.Integer Term.zero)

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

let compile_with_arguments ~origin ~arguments ~type_ term =
  Term.compile ~origin ~parameter_types:(List.map Mir.extract_operand_type arguments) ~type_ term

let assign ~origin ghost ~arguments term : Mir.statement =
  {
    kind =
      Basic
        (Ghost_assign
           {
             ghost;
             value = compile_with_arguments ~origin ~arguments ~type_:Types.Integer term;
             arguments;
           });
    origin;
  }

let add_to ~origin ghost ~arguments term =
  assign ~origin ghost ~arguments (Term.add (Term.counter ghost) term)

let generated origin check : Mir.ghost_reason = Generated { origin; check }

let assert_ ~origin ~check ~holds_when ~arguments term : Mir.statement =
  {
    kind =
      Basic
        (Ghost_assert
           {
             condition =
               {
                 (compile_with_arguments ~origin ~arguments ~type_:Types.bool term) with
                 holds_when;
               };
             by_bit_vector = false;
             arguments;
             reason = generated origin check;
           });
    origin;
  }

let choose ~origin ghost ~arguments ~condition ~witness ~check : Mir.statement =
  {
    kind =
      Basic
        (Ghost_choose
           {
             ghost;
             condition = compile_with_arguments ~origin ~arguments ~type_:Types.bool condition;
             witness = compile_with_arguments ~origin ~arguments ~type_:Types.Integer witness;
             arguments;
             reason = generated origin check;
           });
    origin;
  }

let invariant ~origin ~check ~holds_when ~arguments term : Mir.loop_clause =
  Invariant
    {
      clause =
        { (compile_with_arguments ~origin ~arguments ~type_:Types.bool term) with holds_when };
      arguments;
      reason = generated origin check;
    }
