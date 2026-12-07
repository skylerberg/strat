type term =
  | Ghost of int
  | Source of string
  | Parameter of int
  | Integer of int
  | Result
  | Add of term * term
  | Subtract of term * term
  | Multiply of term * term
  | Compare of Language.Comparison.t * term * term
  | Not of term
  | And of term * term
  | Implies of term * term
  | Call of int * term list

let make_local_info kind type_ origin : Mir.local_info =
  { kind; type_; origin; has_several_bindings = false; is_bound_from_a_local = false }

let find_first_origin (code : Prover_tree.t) =
  match code.body.code.statements with
  | first :: _ -> first.origin
  | [] -> failwith "a body with no statement"

let prepend statements (code : Prover_tree.t) =
  {
    code with
    body =
      {
        code.body with
        code = { code.body.code with statements = statements @ code.body.code.statements };
      };
  }

type parameter_key = Read_local of Mir.local_kind | Position of int

type builder = {
  body : Prover_tree.body;
  origin : Source.origin;
  mutable locals : Mir.local_info list;
  mutable parameters : (parameter_key * Mir.local) list;
}

let add_local builder kind type_ =
  let local = List.length builder.locals in
  builder.locals <- builder.locals @ [ make_local_info kind type_ builder.origin ];
  local

let intern_parameter builder key kind type_ =
  match List.assoc_opt key builder.parameters with
  | Some local -> local
  | None ->
      let local = add_local builder kind type_ in
      builder.parameters <- builder.parameters @ [ (key, local) ];
      local

let find_source_local (body : Prover_tree.body) name =
  match
    List.find_index
      (fun (info : Mir.local_info) ->
        match info.kind with
        | Source { local; _ } -> Mir.find_local_name local = Some name
        | Temporary | Lent _ -> false)
      (Array.to_list body.locals)
  with
  | Some local -> local
  | None -> failwith ("the body has no local named " ^ name)

let make_place local : Mir.place = { root = Local local; projections = [] }

let rec compile builder emit term : Mir.operand =
  let use local type_ : Mir.operand =
    Use { place = make_place local; type_; origin = builder.origin }
  in
  let compute type_ value =
    let local = add_local builder Temporary type_ in
    emit
      ({
         kind = Basic (Runtime (Assign { target = make_place local; value }));
         origin = builder.origin;
       }
        : Prover_tree.statement);
    use local type_
  in
  let compute_spec type_ value =
    let local = add_local builder Temporary type_ in
    emit
      ({
         kind = Basic (Assign_specification { target = make_place local; value });
         origin = builder.origin;
       }
        : Prover_tree.statement);
    use local type_
  in
  let compute_integer operation left right =
    compute Types.Integer
      (Operation
         {
           operation;
           type_arguments = [ Type Types.Integer ];
           operands = [ compile builder emit left; compile builder emit right ];
         })
  in
  let compute_connective connective left right =
    let local = add_local builder Temporary Types.bool in
    emit
      ({
         kind =
           Choose
             {
               target = make_place local;
               choice =
                 Connective
                   {
                     connective;
                     left = compile_block builder left;
                     right = compile_block builder right;
                   };
             };
         origin = builder.origin;
       }
        : Prover_tree.statement);
    use local Types.bool
  in
  match term with
  | Ghost ghost -> compute_spec Types.Integer (Ghost ghost)
  | Source name ->
      let info = builder.body.locals.(find_source_local builder.body name) in
      use (intern_parameter builder (Read_local info.kind) info.kind info.type_) info.type_
  | Parameter position ->
      use (intern_parameter builder (Position position) Temporary Types.Integer) Types.Integer
  | Integer value -> Immediate { value = Integer (Z.of_int value); type_ = Types.Integer }
  | Result -> compute_spec Types.Integer Result
  | Add (left, right) -> compute_integer Add left right
  | Subtract (left, right) -> compute_integer Subtract left right
  | Multiply (left, right) -> compute_integer Multiply left right
  | Compare (comparison, left, right) ->
      let left = compile builder emit left in
      let right = compile builder emit right in
      compute Types.bool (Compare { comparison; left; right })
  | Not negated -> compute Types.bool (Not (compile builder emit negated))
  | And (left, right) -> compute_connective And left right
  | Implies (left, right) -> compute_connective Implies left right
  | Call (function_, arguments) ->
      let arguments = List.map (compile builder emit) arguments in
      compute_spec Types.Integer (Ghost_call { function_; arguments })

and compile_block builder term : Prover_tree.block =
  let statements = ref [] in
  let value = compile builder (fun statement -> statements := statement :: !statements) term in
  { statements = List.rev !statements; value = Some value }

let formula ?(arity = 0) body ~origin term : Prover_tree.formula =
  let builder = { body; origin; locals = []; parameters = [] } in
  List.iter
    (fun position -> ignore (intern_parameter builder (Position position) Temporary Types.Integer))
    (List.init arity Fun.id);
  let value = compile_block builder term in
  let positions, reads =
    List.partition (function Position _, _ -> true | Read_local _, _ -> false) builder.parameters
  in
  {
    parameters = List.map snd (List.sort compare positions @ reads);
    locals = Array.of_list builder.locals;
    value;
    type_ = Mir.extract_operand_type (Option.get value.value);
    origin;
    lambdas = [||];
    holds_when = [];
  }

let generated origin = Prover_tree.Generated { origin; check = Assertion }

let declare_ghost ?(initial = 0) (code : Prover_tree.t) =
  let declaration : Prover_tree.ghost_declaration =
    {
      ghost_type = Types.Integer;
      initial = formula code.body ~origin:(find_first_origin code) (Integer initial);
    }
  in
  ({ code with ghosts = Array.append code.ghosts [| declaration |] }, Array.length code.ghosts)

let assign ghost (value : Prover_tree.formula) : Prover_tree.statement =
  { kind = Basic (Ghost_assign { ghost; value }); origin = value.origin }

let choose ghost ~(condition : Prover_tree.formula) ~witness reason : Prover_tree.statement =
  { kind = Basic (Ghost_choose { ghost; condition; witness; reason }); origin = condition.origin }

let assert_ (condition : Prover_tree.formula) reason : Prover_tree.statement =
  {
    kind = Basic (Ghost_assert { condition; by_bit_vector = false; reason });
    origin = condition.origin;
  }

let define_ghost_function ?(parameter_types = [ Types.Integer ]) ?(result_type = Types.Integer)
    (code : Prover_tree.t) definition =
  ( {
      code with
      ghost_functions =
        Array.append code.ghost_functions [| { parameter_types; result_type; definition } |];
    },
    Array.length code.ghost_functions )

let find_measure (statement : Prover_tree.statement) =
  match statement.kind with
  | While { loop; _ } | For { loop; _ } -> (
      match
        List.find_map
          (function Prover_tree.Decreases (measure :: _) -> Some measure | _ -> None)
          loop.clauses
      with
      | Some measure -> measure
      | None -> failwith "the loop has no measure")
  | _ -> failwith "the statement is no loop"

let lift_formula (formula : Prover_tree.formula) ~parameters =
  let find name =
    match
      List.find_opt
        (fun local ->
          match formula.locals.(local).kind with
          | Source { local = source; _ } -> Mir.find_local_name source = Some name
          | Temporary | Lent _ -> false)
        formula.parameters
    with
    | Some local -> local
    | None -> failwith ("the formula reads no " ^ name)
  in
  let ordered = List.map find parameters in
  if List.length ordered <> List.length formula.parameters then
    failwith "the formula reads a local that is no parameter of the function";
  ( { formula with parameters = ordered },
    List.map (fun local -> formula.locals.(local).type_) ordered )

let is_conditional (statement : Prover_tree.statement) =
  match statement.kind with Choose { choice = Conditional _; _ } -> true | _ -> false

let is_while (statement : Prover_tree.statement) =
  match statement.kind with While _ -> true | _ -> false

let is_fork (statement : Prover_tree.statement) =
  match statement.kind with Fork _ -> true | _ -> false

let is_return (statement : Prover_tree.statement) =
  match statement.kind with Jump (Return _) -> true | _ -> false

let find_statement is_wanted (code : Prover_tree.t) =
  match List.find_opt is_wanted code.body.code.statements with
  | Some statement -> statement
  | None -> failwith "the body has no such statement"

let find_returned_origin code =
  match (find_statement is_return code).kind with
  | Jump (Return (Some (Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ }))) -> origin
  | _ -> failwith "the body returns no place"

let rewrite_first is_wanted rewrite (code : Prover_tree.t) =
  let rec replace = function
    | statement :: rest when is_wanted statement -> rewrite statement @ rest
    | statement :: rest -> statement :: replace rest
    | [] -> failwith "the body has no such statement"
  in
  {
    code with
    body =
      {
        code.body with
        code = { code.body.code with statements = replace code.body.code.statements };
      };
  }

let append (block : Prover_tree.block) statements =
  { block with statements = block.statements @ statements }

let append_to_then statements (statement : Prover_tree.statement) =
  match statement.kind with
  | Choose { target; choice = Conditional { condition; then_; else_ } } ->
      {
        statement with
        kind =
          Choose
            { target; choice = Conditional { condition; then_ = append then_ statements; else_ } };
      }
  | _ -> failwith "the statement is no conditional"

let append_to_loop_body statements (statement : Prover_tree.statement) =
  match statement.kind with
  | While loop -> { statement with kind = While { loop with body = append loop.body statements } }
  | _ -> failwith "the statement is no while loop"

let add_loop_clause clause (statement : Prover_tree.statement) =
  match statement.kind with
  | While written ->
      {
        statement with
        kind =
          While
            {
              written with
              loop = { written.loop with clauses = written.loop.clauses @ [ clause ] };
            };
      }
  | _ -> failwith "the statement is no while loop"

let append_to_branches statements (statement : Prover_tree.statement) =
  match statement.kind with
  | Fork fork ->
      {
        statement with
        kind =
          Fork
            { fork with branches = List.map (fun branch -> append branch statements) fork.branches };
      }
  | _ -> failwith "the statement is no fork"
