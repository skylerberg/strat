let raise_bug format = Compiler_bug.raise_bug ~stage:"MIR" format

type jump_targets = {
  break_ : Mir.Graph.block option;
  continue_ : Mir.Graph.terminator option;
  loop_provides : int;
  task_provides : (Mir.task * int) list;
  provides : int;
}

let split_resumption (statements : Prover_tree.statement list) =
  match statements with
  | { kind = Resume { winner; exits }; origin } :: rest -> (Some (winner, exits, origin), rest)
  | _ -> (None, statements)

let lower_rvalue : Prover_tree.rvalue -> Mir.rvalue = function
  | Operand value -> Operand value
  | Operation { operation; type_arguments; operands } ->
      Operation { operation; type_arguments; operands }
  | Compare { comparison; left; right } -> Compare { comparison; left; right }
  | Not value -> Not value
  | Construct { variant; fields; type_ } -> Construct { variant; fields; type_ }
  | Tuple elements -> Tuple elements
  | Array elements -> Array elements
  | Is_variant { place; variant } -> Is_variant { place; variant }
  | Convert { conversion; value; converts_function_expression } ->
      Convert { conversion; value; converts_function_expression }
  | Copy value -> Copy value
  | Function_value { path; instantiation; is_argument } ->
      Function_value { path; instantiation; is_argument }
  | Lambda { body; captures; is_argument } -> Lambda { body; captures; is_argument }
  | Value_parameter parameter -> Value_parameter parameter
  | Specification _ -> raise_bug "a specification's expression in code that runs"

let lower_basic : Prover_tree.basic -> Mir.basic option = function
  | Assign { target; value } -> Some (Assign { target; value = lower_rvalue value })
  | Call { destination; call } -> Some (Call { destination; call })
  | Lend { part; call } -> Some (Lend { part; call })
  | Live locals -> Some (Live locals)
  | Dead locals -> Some (Dead locals)
  | Assert condition -> Some (Assert condition)
  | Echo value -> Some (Echo value)
  | Loan_start { loan; borrowed; mode; duration } ->
      Some (Loan_start { loan; borrowed; mode; duration })
  | Loan_end loans -> Some (Loan_end loans)
  | Ghost_assert _ | Ghost_assign _ | Ghost_choose _ | Proof _ | Evaluated_assert _ -> None

let expand_body (body : Prover_tree.body) : Mir.Graph.body =
  let blocks : Mir.Graph.basic_block option Dynarray.t = Dynarray.create () in
  let take_fresh_number () =
    Dynarray.add_last blocks None;
    Dynarray.length blocks - 1
  in
  let list_blocks_since first =
    List.init (Dynarray.length blocks - first) (fun index -> first + index)
  in
  let close (index, emitted) terminator origin =
    Dynarray.set blocks index
      (Some { Mir.Graph.statements = List.rev emitted; terminator; terminator_origin = origin })
  in
  let make_assignment target value origin : Mir.Graph.statement =
    { kind = Basic (Assign { target; value = Operand value }); origin }
  in
  let find_place_local : Mir.place -> Mir.local option = function
    | { root = Local local; projections = [] } -> Some local
    | _ -> None
  in
  let find_whole_local : Mir.operand -> Mir.local option = function
    | Use { place; _ } -> find_place_local place
    | Borrow _ | Take _ | Immediate _ -> None
  in
  let is_use_of target (value : Mir.operand) =
    Option.is_some (find_whole_local value) && find_place_local target = find_whole_local value
  in
  let branch_on current (value : Mir.operand) ~yes ~no origin =
    match value with
    | Immediate { value = Boolean true; _ } -> close current (Goto yes) origin
    | Immediate { value = Boolean false; _ } -> close current (Goto no) origin
    | _ -> close current (Branch { condition = value; yes; no }) origin
  in
  let enter_task targets task =
    { targets with task_provides = (task, targets.provides) :: targets.task_provides }
  in
  let rec emit targets current (statements : Prover_tree.statement list) =
    match statements with
    | [] -> Some current
    | statement :: rest -> (
        let origin = statement.origin in
        let emit_rest current = emit targets (current, []) rest in
        match statement.kind with
        | Choose { target; choice = Connective { connective; left; right } } ->
            let evaluated = take_fresh_number ()
            and decided = take_fresh_number ()
            and joined = take_fresh_number () in
            let yes, no =
              match connective with
              | And | Implies -> (evaluated, decided)
              | Or -> (decided, evaluated)
            in
            branch targets current left.statements left.value ~yes ~no origin;
            ignore (expand_arm targets evaluated right ~target ~joined origin);
            close
              ( decided,
                [
                  make_assignment target
                    (Immediate { value = Boolean (connective <> And); type_ = Types.bool })
                    origin;
                ] )
              (Goto joined) origin;
            emit_rest joined
        | Choose { target; choice = Conditional { condition; then_; else_; _ } } ->
            let yes = take_fresh_number ()
            and no = take_fresh_number ()
            and joined = take_fresh_number () in
            branch targets current condition.statements condition.value ~yes ~no origin;
            let reaches_then = expand_arm targets yes then_ ~target ~joined origin in
            let reaches_else = expand_arm targets no else_ ~target ~joined origin in
            if reaches_then || reaches_else then emit_rest joined else None
        | Choose { target; choice = Cases cases } ->
            let joined = take_fresh_number () in
            let unmatched, reaches =
              List.fold_left
                (fun (current, reaches) (case : Prover_tree.case) ->
                  let matched = take_fresh_number () and next = take_fresh_number () in
                  branch targets current case.tests.statements case.tests.value ~yes:matched
                    ~no:next origin;
                  let reaches_value =
                    match case.guard with
                    | None -> expand_arm targets matched case.value ~target ~joined origin
                    | Some guard ->
                        let passed = take_fresh_number () in
                        branch targets (matched, []) guard.statements guard.value ~yes:passed
                          ~no:next origin;
                        expand_arm targets passed case.value ~target ~joined origin
                  in
                  ((next, []), reaches || reaches_value))
                (current, false) cases
            in
            close unmatched Unreachable origin;
            if reaches then emit_rest joined else None
        | Assert_by_bit_vector { condition; code; _ } ->
            let index, emitted = expand_block targets current code.statements in
            emit targets (index, { kind = Basic (Assert condition); origin } :: emitted) rest
        | While { condition; body; failed; _ } ->
            let header = take_fresh_number ()
            and inside = take_fresh_number ()
            and failing = take_fresh_number () in
            let after = take_fresh_number () in
            close current (Goto header) origin;
            branch targets (header, []) condition.statements condition.value ~yes:inside ~no:failing
              origin;
            let in_loop =
              {
                targets with
                break_ = Some after;
                continue_ = Some (Goto header);
                loop_provides = targets.provides;
              }
            in
            (match emit in_loop (inside, []) body.statements with
            | Some ended -> close ended (Goto header) origin
            | None -> ());
            close (expand_block targets (failing, []) failed) (Goto after) origin;
            emit_rest after
        | For { loop; iteration; part; elements; bindings; body } ->
            let resumption, rest = split_resumption rest in
            let index, emitted =
              match elements with
              | Some elements -> expand_block targets current elements.count.statements
              | None -> current
            in
            let after = take_fresh_number () in
            let inside = take_fresh_number () in
            let first = Dynarray.length blocks in
            let in_loop =
              enter_task
                {
                  targets with
                  break_ = Some after;
                  continue_ = Some (Iteration_end { loop = index });
                  loop_provides = targets.provides;
                }
                (Mir.Iteration { loop = loop.node })
            in
            (match emit in_loop (inside, []) (bindings.statements @ body.statements) with
            | Some ended -> (
                match loop.quantified with
                | None -> close ended (Iteration_end { loop = index }) origin
                | Some { quantifier; decides } ->
                    let next_iteration = take_fresh_number () in
                    close (next_iteration, []) (Iteration_end { loop = index }) origin;
                    let decision =
                      Mir.Use
                        {
                          place = { root = Local decides; projections = [] };
                          type_ = Types.bool;
                          origin;
                        }
                    in
                    let yes, no =
                      match quantifier with
                      | Exists -> (after, next_iteration)
                      | Forall -> (next_iteration, after)
                    in
                    branch_on ended decision ~yes ~no origin)
            | None -> ());
            let loop_blocks = inside :: list_blocks_since first in
            let resumption = Option.map (expand_resumption targets ~next:after) resumption in
            close (index, emitted)
              (For
                 {
                   iteration;
                   part;
                   elements =
                     Option.map
                       (fun (elements : Prover_tree.elements) : Mir.loop_elements ->
                         { element = elements.element; collection = elements.collection })
                       elements;
                   body = inside;
                   blocks = loop_blocks;
                   after;
                   resumption;
                   loop = { node = loop.node; schedule = loop.schedule; origin = loop.origin };
                 })
              origin;
            emit targets (after, []) rest
        | Fork { fork; branches } ->
            let resumption, rest = split_resumption rest in
            let join = take_fresh_number () in
            let branches =
              List.mapi
                (fun index (branch : Prover_tree.block) ->
                  let entry = take_fresh_number () in
                  let first = Dynarray.length blocks in
                  Option.iter
                    (fun ended -> close ended (Join { fork }) origin)
                    (emit
                       (enter_task targets (Mir.Branch { fork; index }))
                       (entry, []) branch.statements);
                  { Mir.Graph.entry; blocks = entry :: list_blocks_since first })
                branches
            in
            close current
              (Fork
                 {
                   fork;
                   branches;
                   join = Some join;
                   resumption = Option.map (expand_resumption targets ~next:join) resumption;
                 })
              origin;
            emit targets (join, []) rest
        | Provide { target; provided; can_use_tasks; body } -> (
            let index, emitted = current in
            let started =
              ( index,
                { Mir.Graph.kind = Provide_start { provided; can_use_tasks }; origin } :: emitted )
            in
            match
              ( emit { targets with provides = targets.provides + 1 } started body.statements,
                body.value )
            with
            | Some (index, emitted), Some value ->
                emit targets
                  ( index,
                    { kind = Provide_end; origin } :: make_assignment target value origin :: emitted
                  )
                  rest
            | None, None -> None
            | Some _, None | None, Some _ ->
                raise_bug "a `provide` block whose value and whose end disagree")
        | Resume _ -> raise_bug "a resumption that follows no task group"
        | Yield part ->
            let resume = take_fresh_number () in
            close current (Yield { part; resume }) origin;
            emit_rest resume
        | Jump jump ->
            let terminator, left_provides =
              match jump with
              | Return returned -> (Mir.Graph.Return returned, targets.provides)
              | Break -> (
                  match targets.break_ with
                  | Some after -> (Goto after, targets.provides - targets.loop_provides)
                  | None -> raise_bug "a `break` outside a loop")
              | Continue -> (
                  match targets.continue_ with
                  | Some continue_ -> (continue_, targets.provides - targets.loop_provides)
                  | None -> raise_bug "a `continue` outside a loop")
              | Cancel { task; winner; number; returned } -> (
                  match List.assoc_opt task targets.task_provides with
                  | Some task_provides ->
                      (Cancel { task; winner; number; returned }, targets.provides - task_provides)
                  | None -> raise_bug "a cancellation outside its task")
              | Unreachable -> (Unreachable, 0)
              | Written_unreachable -> (Written_unreachable, 0)
              | Todo -> (Todo, 0)
            in
            let index, emitted = current in
            close
              ( index,
                List.init left_provides (fun _ : Mir.Graph.statement ->
                    { kind = Provide_end; origin })
                @ emitted )
              terminator origin;
            None
        | Basic basic ->
            let index, emitted = current in
            let emitted =
              match lower_basic basic with
              | Some basic -> { Mir.Graph.kind = Basic basic; origin } :: emitted
              | None -> emitted
            in
            emit targets (index, emitted) rest)
  and expand_block targets current (statements : Prover_tree.statement list) =
    match emit targets current statements with
    | Some current -> current
    | None -> raise_bug "statements that control leaves, where it goes on after them"
  and branch targets current (statements : Prover_tree.statement list) (value : Mir.operand option)
      ~yes ~no origin =
    match value with
    | None -> (
        match emit targets current statements with
        | None -> ()
        | Some _ -> raise_bug "statements with no value, whose end control reaches")
    | Some value -> (
        match List.rev statements with
        | { kind = Choose { target; choice = Connective { connective; left; right } }; _ } :: before
          when is_use_of target value ->
            branch_connective targets connective right ~yes ~no origin ~left:(fun ~yes ~no ->
                branch targets current
                  (List.rev_append before left.statements)
                  left.value ~yes ~no origin)
        | { kind = Basic (Assign { target; value = Not negated; _ }); _ } :: before
          when is_use_of target value ->
            branch targets current (List.rev before) (Some negated) ~yes:no ~no:yes origin
        | _ -> branch_on (expand_block targets current statements) value ~yes ~no origin)
  and branch_connective targets connective (right : Prover_tree.block) ~left ~yes ~no origin =
    let evaluated = take_fresh_number () in
    (match connective with
    | And -> left ~yes:evaluated ~no
    | Or -> left ~yes ~no:evaluated
    | Implies -> left ~yes:evaluated ~no:yes);
    branch targets (evaluated, []) right.statements right.value ~yes ~no origin
  and expand_resumption targets ~next (winner, (exits : Prover_tree.early_exit list), origin) :
      Mir.Graph.resumption =
    {
      winner;
      exits =
        List.map
          (fun (exit : Prover_tree.early_exit) ->
            let entry = take_fresh_number () in
            Option.iter
              (fun ended -> close ended (Goto next) origin)
              (emit targets (entry, []) exit.resumed.statements);
            { Mir.Graph.resume = entry; returned = exit.returned })
          exits;
    }
  and expand_arm targets entry (block : Prover_tree.block) ~target ~joined origin =
    match (emit targets (entry, []) block.statements, block.value) with
    | Some (index, emitted), Some value ->
        close (index, make_assignment target value origin :: emitted) (Goto joined) origin;
        true
    | None, None -> false
    | Some _, None | None, Some _ -> raise_bug "a block whose value and whose end disagree"
  in
  let entry = take_fresh_number () in
  (match
     emit
       { break_ = None; continue_ = None; loop_provides = 0; task_provides = []; provides = 0 }
       (entry, []) body.code.statements
   with
  | None -> ()
  | Some _ -> raise_bug "a body whose end control reaches");
  {
    parameters = body.parameters;
    captures = body.captures;
    locals = body.locals;
    blocks = Mir.Graph.canonicalize (Dynarray.to_array blocks);
    modifies = body.modifies;
  }

let expand_parts body lambdas : Mir.Graph.t =
  { body = expand_body body; lambdas = Array.map expand_body lambdas }

let expand (code : Prover_tree.t) = expand_parts code.body code.lambdas
let expand_nested (nested : Prover_tree.nested_tree) = expand_parts nested.body nested.lambdas
