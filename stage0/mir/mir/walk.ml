let list_choice_blocks = function
  | Tree.Cases cases ->
      List.concat_map
        (fun (case : Tree.case) -> (case.tests :: Option.to_list case.guard) @ [ case.value ])
        cases
  | Conditional { condition; then_; else_; _ } -> [ condition; then_; else_ ]
  | Connective { left; right; _ } -> [ left; right ]

let rec prune_block ~is_nested (block : Tree.block) : Tree.block =
  let leaves =
    match List.rev block.statements with
    | { kind = Jump (Return _ | Cancel _); _ } :: _ -> true
    | { kind = Jump Break; _ } :: _ -> not is_nested
    | _ -> false
  in
  if leaves then { statements = []; value = None }
  else { block with statements = List.map (prune_statement ~is_nested) block.statements }

and prune_statement ~is_nested (statement : Tree.statement) : Tree.statement =
  let prune = prune_block ~is_nested and prune_nested = prune_block ~is_nested:true in
  let kind : Tree.statement_kind =
    match statement.kind with
    | Choose { target; choice = Conditional { condition; then_; else_ } } ->
        Choose
          {
            target;
            choice =
              Conditional { condition = prune condition; then_ = prune then_; else_ = prune else_ };
          }
    | Choose { target; choice = Cases cases } ->
        Choose
          {
            target;
            choice =
              Cases
                (List.map
                   (fun (case : Tree.case) ->
                     {
                       Tree.tests = prune case.tests;
                       guard = Option.map prune case.guard;
                       value = prune case.value;
                     })
                   cases);
          }
    | Choose { target; choice = Connective { connective; left; right } } ->
        Choose
          { target; choice = Connective { connective; left = prune left; right = prune right } }
    | Assert_by_bit_vector bit_vector ->
        Assert_by_bit_vector { bit_vector with code = prune bit_vector.code }
    | While loop ->
        While
          {
            loop with
            condition = prune_nested loop.condition;
            body = prune_nested loop.body;
            failed = (prune { statements = loop.failed; value = None }).statements;
          }
    | For loop ->
        For { loop with bindings = prune_nested loop.bindings; body = prune_nested loop.body }
    | Fork fork -> Fork { fork with branches = List.map prune fork.branches }
    | Provide provide -> Provide { provide with body = prune provide.body }
    | Resume resume ->
        Resume
          {
            resume with
            exits =
              List.map
                (fun (exit : Tree.early_exit) -> { exit with resumed = prune exit.resumed })
                resume.exits;
          }
    | (Basic _ | Yield _ | Jump _) as kind -> kind
  in
  { statement with kind }

let prune_leaving_paths block = prune_block ~is_nested:false block

let list_nested_blocks (statement : Tree.statement) : Tree.block list =
  match statement.kind with
  | Basic (Assign { value = Specification (Quantified { matches; body; _ }); _ }) ->
      [ matches; body ]
  | Assert_by_bit_vector { code; _ } -> [ code ]
  | Choose { choice; _ } -> list_choice_blocks choice
  | While { condition; body; failed; _ } ->
      [ condition; body; { statements = failed; value = None } ]
  | For { elements; bindings; body; _ } ->
      Option.to_list (Option.map (fun (elements : Tree.elements) -> elements.count) elements)
      @ [ bindings; body ]
  | Fork { branches; _ } -> branches
  | Provide { body; _ } -> [ body ]
  | Resume { exits; _ } -> List.map (fun (exit : Tree.early_exit) -> exit.resumed) exits
  | Basic
      ( Assign
          {
            value =
              ( Operand _ | Operation _ | Compare _ | Not _ | Construct _ | Array _ | Is_variant _
              | Convert _ | Copy _ | Function_value _ | Lambda _ | Value_parameter _
              | Specification
                  ( Result | Entry _ | Visited | Final_result | Identical _ | Applied _
                  | Callee_cost _ | Map _ | Ghost_call _ | Ghost _ | Ghost_sum _ | Seed_total _ ) );
            _;
          }
      | Call _ | Lend _ | Live _ | Dead _ | Assert _ | Echo _ | Loan_start _ | Loan_end _
      | Ghost_assert _ | Ghost_assign _ | Ghost_choose _ | Proof _ | Evaluated_assert _ )
  | Yield _
  | Jump (Return _ | Break | Continue | Cancel _ | Unreachable | Written_unreachable | Todo) ->
      []

let rec visit_place visit origin (place : Tree.place) =
  visit origin place;
  List.iter
    (fun (projection : Tree.projection) ->
      match projection with
      | Element { index; _ } -> visit_operand visit index
      | Range { start; stop; _ } ->
          visit_operand visit start;
          Option.iter (visit_operand visit) stop
      | Field _ | Variant_field _ -> ())
    place.projections

and visit_operand visit : Tree.operand -> unit = function
  | Use { place; origin; _ } | Borrow { place; origin; _ } | Take { place; origin; _ } ->
      visit_place visit origin place
  | Immediate _ -> ()

let visit_target visit : Tree.operand Tree.target -> unit = function
  | Indirect function_value -> visit_operand visit function_value
  | Function _ | Trait_method _ | Capability_method _ | Intrinsic _ -> ()

let visit_call visit (call : Tree.call) =
  visit_target visit call.callee.target;
  List.iter (fun (argument : Tree.argument) -> visit_operand visit argument.value) call.arguments

let visit_rvalue visit origin (rvalue : Tree.rvalue) =
  let visit_operand = visit_operand visit in
  match rvalue with
  | Operand value | Not value | Convert { value; _ } | Copy value -> visit_operand value
  | Operation { operands; _ } | Array operands -> List.iter visit_operand operands
  | Compare { left; right; _ } | Specification (Identical (left, right)) ->
      visit_operand left;
      visit_operand right
  | Construct { fields; _ } -> List.iter (fun (_, field) -> visit_operand field) fields
  | Is_variant { place; _ } -> visit_place visit origin place
  | Lambda { captures; _ } ->
      List.iter (fun (capture : Tree.capture) -> visit_place visit origin capture.place) captures
  | Specification (Applied { arguments; _ } | Ghost_call { arguments; _ }) ->
      List.iter visit_operand arguments
  | Specification (Callee_cost { callee; _ }) -> visit_target visit callee
  | Specification (Ghost_sum { elements; _ } | Seed_total elements) -> visit_operand elements
  | Specification (Map entries) ->
      List.iter
        (fun (key, value) ->
          visit_operand key;
          visit_operand value)
        entries
  | Specification (Quantified { range = Over_range { start; stop; _ }; _ }) ->
      visit_operand start;
      visit_operand stop
  | Function_value _ | Value_parameter _
  | Specification
      (Result | Entry _ | Visited | Final_result | Ghost _ | Quantified { range = Over_type _; _ })
    ->
      ()

let visit_statement_places visit (statement : Tree.statement) =
  let visit_operand = visit_operand visit and visit_place = visit_place visit statement.origin in
  match statement.kind with
  | Basic (Assign { target; value }) ->
      visit_place target;
      visit_rvalue visit statement.origin value
  | Basic (Call { destination; call }) ->
      Option.iter visit_place destination;
      visit_call visit call
  | Basic (Lend { call; _ }) -> visit_call visit call
  | Basic (Assert value | Echo value | Loan_start { borrowed = value; _ })
  | Assert_by_bit_vector { condition = value; _ } ->
      visit_operand value
  | Choose { target; _ } -> visit_place target
  | Provide { target; provided; _ } ->
      visit_place target;
      List.iter (fun (provided : Tree.provided) -> visit_operand provided.value) provided
  | For { iteration; elements; _ } ->
      (match iteration with
      | Range { start; stop; _ } ->
          visit_operand start;
          visit_operand stop
      | Pull { cursor; next; _ } ->
          visit_place cursor;
          visit_target visit next.target);
      Option.iter
        (fun (elements : Tree.elements) ->
          visit_place elements.collection;
          match elements.element with
          | Sequence_element { place; _ } -> visit_place place
          | From_call _ -> ())
        elements
  | Basic
      (Ghost_assert { arguments; _ } | Ghost_assign { arguments; _ } | Ghost_choose { arguments; _ })
    ->
      List.iter visit_operand arguments
  | Yield part -> visit_operand part
  | Jump (Return returned) -> Option.iter visit_operand returned
  | Jump (Cancel { returned; _ }) -> Option.iter (fun (value, _) -> visit_operand value) returned
  | Jump (Break | Continue | Unreachable | Written_unreachable | Todo)
  | Basic (Live _ | Dead _ | Loan_end _ | Proof _ | Evaluated_assert _)
  | While _ | Fork _ | Resume _ ->
      ()

let rec visit_block ~on_locals ~on_value visit (block : Tree.block) =
  visit_statements ~on_locals ~on_value visit block.statements;
  Option.iter on_value block.value

and visit_statements ~on_locals ~on_value visit statements =
  List.iter
    (fun (statement : Tree.statement) ->
      visit statement;
      (match statement.kind with
      | Basic (Ghost_assert { condition = formula; _ } | Ghost_assign { value = formula; _ }) ->
          visit_formula ~on_locals ~on_value visit formula
      | Basic (Ghost_choose { condition; witness; _ }) ->
          visit_formula ~on_locals ~on_value visit condition;
          visit_formula ~on_locals ~on_value visit witness
      | Basic (Proof nested | Evaluated_assert nested) ->
          visit_nested ~on_locals ~on_value visit nested
      | While { loop; _ } | For { loop; _ } -> visit_loop ~on_locals ~on_value visit loop
      | Basic
          ( Assign _ | Call _ | Lend _ | Live _ | Dead _ | Assert _ | Echo _ | Loan_start _
          | Loan_end _ )
      | Choose _ | Assert_by_bit_vector _ | Fork _ | Provide _ | Resume _ | Yield _ | Jump _ ->
          ());
      List.iter (visit_block ~on_locals ~on_value visit) (list_nested_blocks statement))
    statements

and visit_formula ~on_locals ~on_value visit (formula : Tree.formula) =
  on_locals formula.locals;
  visit_block ~on_locals ~on_value visit formula.value;
  Array.iter (visit_body ~on_locals ~on_value visit) formula.lambdas

and visit_loop ~on_locals ~on_value visit (loop : Tree.loop) =
  List.iter
    (function
      | Tree.Invariant { clause; arguments; _ } ->
          List.iter on_value arguments;
          visit_formula ~on_locals ~on_value visit clause
      | Decreases measures -> List.iter (visit_formula ~on_locals ~on_value visit) measures
      | Cost { bound = Order_of amount | At_most amount | Exactly amount; _ } ->
          visit_formula ~on_locals ~on_value visit amount)
    loop.clauses

and visit_body ~on_locals ~on_value visit (body : Tree.body) =
  on_locals body.locals;
  visit_statements ~on_locals ~on_value visit body.statements

and visit_ghost_function ~on_locals ~on_value visit (ghost_function : Tree.ghost_function) =
  match ghost_function.definition with
  | Defined body -> visit_formula ~on_locals ~on_value visit body
  | Abstract { ensures; witness; _ } ->
      List.iter (visit_formula ~on_locals ~on_value visit) ensures;
      visit_formula ~on_locals ~on_value visit witness

and visit_nested ~on_locals ~on_value visit (nested : Tree.nested_tree) =
  visit_body ~on_locals ~on_value visit nested.body;
  Array.iter (visit_body ~on_locals ~on_value visit) nested.lambdas

and visit_code ~on_locals ~on_value visit (code : Tree.t) =
  visit_body ~on_locals ~on_value visit code.body;
  Array.iter (visit_body ~on_locals ~on_value visit) code.lambdas;
  Array.iter
    (fun (declaration : Tree.ghost_declaration) ->
      Option.iter (visit_formula ~on_locals ~on_value visit) declaration.initial)
    code.ghosts;
  Array.iter (visit_ghost_function ~on_locals ~on_value visit) code.ghost_functions

let iter_code visit code = visit_code ~on_locals:ignore ~on_value:ignore visit code

let list_ghost_calls ghost_function =
  let callees = ref [] in
  visit_ghost_function ~on_locals:ignore ~on_value:ignore
    (fun (statement : Tree.statement) ->
      match statement.kind with
      | Basic (Assign { value = Specification (Ghost_call { function_; _ }); _ }) ->
          callees := function_ :: !callees
      | _ -> ())
    ghost_function;
  List.rev !callees

let rec iter_run_statements visit statements =
  List.iter
    (fun (statement : Tree.statement) ->
      visit statement;
      List.iter (iter_run_block visit) (list_nested_blocks statement))
    statements

and iter_run_block visit (block : Tree.block) = iter_run_statements visit block.statements

let iter_run_bodies visit (body : Tree.body) lambdas =
  iter_run_statements visit body.statements;
  Array.iter (fun (lambda : Tree.body) -> iter_run_statements visit lambda.statements) lambdas

let iter_run_code visit (code : Tree.t) = iter_run_bodies visit code.body code.lambdas

let list_assigned_ghosts (blocks : Tree.block list) =
  let assigned = ref [] in
  List.iter
    (iter_run_block (fun (statement : Tree.statement) ->
         match statement.kind with
         | Basic (Ghost_assign { ghost; _ } | Ghost_choose { ghost; _ }) ->
             assigned := ghost :: !assigned
         | _ -> ()))
    blocks;
  List.sort_uniq compare !assigned

let iter_run_nested visit (nested : Tree.nested_tree) =
  iter_run_bodies visit nested.body nested.lambdas

let iter_formula visit formula = visit_formula ~on_locals:ignore ~on_value:ignore visit formula

let iter_places visit code =
  visit_code ~on_locals:ignore ~on_value:(visit_operand visit) (visit_statement_places visit) code

let iter_formula_places visit formula =
  visit_formula ~on_locals:ignore ~on_value:(visit_operand visit) (visit_statement_places visit)
    formula

let iter_locals visit code = visit_code ~on_locals:(Array.iter visit) ~on_value:ignore ignore code

let iter_formula_locals visit formula =
  visit_formula ~on_locals:(Array.iter visit) ~on_value:ignore ignore formula

let rec list_leading_fields : Tree.projection list -> string list = function
  | Field field :: projections -> field :: list_leading_fields projections
  | (Variant_field _ | Element _ | Range _) :: _ | [] -> []

let append_fields (place : Tree.place) fields =
  { place with projections = place.projections @ List.map (fun field -> Tree.Field field) fields }

let list_mut_provided_places (provided : Tree.provided list) =
  List.filter_map
    (fun (implementation : Tree.provided) ->
      match (implementation.mode, implementation.value) with
      | Language.Mode.Mut, Borrow { place; _ } -> Some place
      | Mut, (Use _ | Take _ | Immediate _) | (Read | Own), _ -> None)
    provided

type changed = { origin : Source.origin; place : Tree.place; is_elements : bool }

let classify_changed_part (changed : changed) =
  let fields = list_leading_fields changed.place.projections in
  ( fields,
    match List.drop (List.length fields) changed.place.projections with
    | [] -> changed.is_elements
    | (Element _ | Range _) :: _ -> true
    | (Field _ | Variant_field _) :: _ -> false )

let list_parameter_arguments (call : Tree.call) =
  List.filter (fun (argument : Tree.argument) -> not argument.is_lent_capture) call.arguments

let list_changed_places ~list_modified (statements : Tree.statement list) =
  let changed = ref [] in
  let note origin place = changed := { origin; place; is_elements = false } :: !changed in
  let note_passed origin callee position place =
    match list_modified callee position with
    | Some modified ->
        List.iter
          (fun (part : Types.modified) ->
            changed :=
              {
                origin;
                place = append_fields place part.field_path;
                is_elements = part.is_elements;
              }
              :: !changed)
          modified
    | None -> note origin place
  in
  let note_arguments origin (call : Tree.call) =
    List.iteri
      (fun position (argument : Tree.argument) ->
        match argument with
        | {
         mode = Language.Mode.Mut;
         value = Borrow { place; _ } | Use { place; _ };
         is_lent_capture;
         _;
        } ->
            if is_lent_capture then note origin place
            else note_passed origin call.callee position place
        | { mode = Mut; value = Take _ | Immediate _; _ } | { mode = Read | Own; _ } -> ())
      call.arguments
  in
  let note_local origin local = note origin { Tree.root = Local local; projections = [] } in
  let rec visit statements =
    List.iter
      (fun (statement : Tree.statement) ->
        let origin = statement.origin in
        (match statement.kind with
        | Basic (Assign { target; value = Operand (Borrow { place; mode = Language.Mode.Mut; _ }) })
          ->
            note origin target;
            note origin place
        | Basic (Assign { target; _ }) | Choose { target; _ } -> note origin target
        | Basic (Call { destination; call }) ->
            Option.iter (note origin) destination;
            note_arguments origin call
        | Basic (Lend { call; _ }) -> note_arguments origin call
        | Provide { target; provided; _ } ->
            note origin target;
            List.iter (note origin) (list_mut_provided_places provided)
        | For { iteration = Pull { cursor; next; _ }; _ } -> note_passed origin next 0 cursor
        | Yield (Borrow { place; _ }) -> note origin place
        | Jump (Cancel { winner; returned; _ }) ->
            note_local origin winner;
            Option.iter (fun (_, local) -> note_local origin local) returned
        | Basic
            ( Live _ | Dead _ | Assert _ | Echo _ | Loan_start _ | Loan_end _ | Ghost_assert _
            | Ghost_assign _ | Ghost_choose _ | Proof _ | Evaluated_assert _ )
        | Assert_by_bit_vector _ | While _ | Fork _ | Resume _
        | For { iteration = Range _; _ }
        | Yield (Use _ | Take _ | Immediate _)
        | Jump (Return _ | Break | Continue | Unreachable | Written_unreachable | Todo) ->
            ());
        List.iter
          (fun (nested : Tree.block) -> visit nested.statements)
          (list_nested_blocks statement))
      statements
  in
  visit statements;
  List.rev !changed

let find_callee (statement : Tree.statement) : Tree.callee option =
  match statement.kind with
  | Basic (Call { call; _ } | Lend { call; _ }) -> Some call.callee
  | For { iteration = Pull { next; _ }; _ } -> Some next
  | Basic
      ( Assign _ | Live _ | Dead _ | Assert _ | Echo _ | Loan_start _ | Loan_end _ | Ghost_assert _
      | Ghost_assign _ | Ghost_choose _ | Proof _ | Evaluated_assert _ )
  | For { iteration = Range _; _ }
  | Choose _ | Assert_by_bit_vector _ | While _ | Fork _ | Provide _ | Resume _ | Yield _ | Jump _
    ->
      None

let is_in_sequence (place : Tree.place) =
  List.exists
    (fun (projection : Tree.projection) ->
      match projection with Element _ | Range _ -> true | Field _ | Variant_field _ -> false)
    place.projections

let extract_operand_type : Tree.operand -> Types.ty = function
  | Use { type_; _ } | Borrow { type_; _ } | Take { type_; _ } | Immediate { type_; _ } -> type_
