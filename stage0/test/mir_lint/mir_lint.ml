let rec list_place_locals (place : Mir.place) =
  (match place.root with Local local -> [ local ] | Constant _ | Literal _ -> [])
  @ List.concat_map
      (fun (projection : Mir.projection) ->
        match projection with
        | Element { index; _ } -> list_operand_locals index
        | Range { start; stop; _ } ->
            list_operand_locals start @ Option.fold ~none:[] ~some:list_operand_locals stop
        | Field _ | Variant_field _ -> [])
      place.projections

and list_operand_locals : Mir.operand -> Mir.local list = function
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> list_place_locals place
  | Immediate _ -> []

let list_call_locals (call : Mir.call) =
  (match call.callee.target with Indirect callee -> list_operand_locals callee | _ -> [])
  @ List.concat_map
      (fun (argument : Mir.argument) -> list_operand_locals argument.value)
      call.arguments

let list_written (place : Mir.place) =
  match place with
  | { root = Local local; projections = [] } -> ([], [ local ])
  | _ -> (list_place_locals place, [])

let rec list_rvalue_locals : Mir.rvalue -> Mir.local list = function
  | Operand value | Not value | Convert { value; _ } | Copy value -> list_operand_locals value
  | Operation { operands; _ } | Array operands -> List.concat_map list_operand_locals operands
  | Compare { left; right; _ } -> list_operand_locals left @ list_operand_locals right
  | Construct { fields; _ } -> List.concat_map (fun (_, field) -> list_operand_locals field) fields
  | Is_variant { place; _ } -> list_place_locals place
  | Lambda { captures; _ } ->
      List.concat_map (fun (capture : Mir.capture) -> list_place_locals capture.place) captures
  | Function_value _ | Value_parameter _ -> []
  | Specification (Result | Visited | Final_result) -> []
  | Specification (Entry local) -> [ local ]
  | Specification (Identical (first, second)) ->
      list_operand_locals first @ list_operand_locals second
  | Specification (Applied { arguments; _ } | Ghost_call { arguments; _ }) ->
      List.concat_map list_operand_locals arguments
  | Specification (Method_cost { method_; _ }) -> (
      match method_ with Indirect callee -> list_operand_locals callee | _ -> [])
  | Specification (Map entries) ->
      List.concat_map
        (fun (key, value) -> list_operand_locals key @ list_operand_locals value)
        entries
  | Specification (Quantified { range; parameter; matches; body; _ }) ->
      (match range with
        | Over_type _ -> []
        | Over_range { start; stop; _ } -> list_operand_locals start @ list_operand_locals stop)
      @ List.filter
          (fun local -> local <> parameter)
          (list_block_locals
             { statements = matches.statements @ body.statements; value = body.value })

and list_choice_locals : Mir.choice -> Mir.local list = function
  | Conditional { condition; then_; else_; _ } ->
      list_block_locals condition @ list_block_locals then_ @ list_block_locals else_
  | Cases cases ->
      List.concat_map
        (fun (case : Mir.case) ->
          list_block_locals case.tests
          @ Option.fold ~none:[] ~some:list_block_locals case.guard
          @ list_block_locals case.value)
        cases
  | Connective { left; right; _ } -> list_block_locals left @ list_block_locals right

and list_block_locals (block : Mir.block) =
  let read, given =
    List.fold_left
      (fun (read, given) (statement : Mir.statement) ->
        let reads, gives, _ = collect_tree_effects statement.kind in
        (List.filter (fun local -> not (List.mem local given)) reads @ read, gives @ given))
      ([], []) block.statements
  in
  List.filter
    (fun local -> not (List.mem local given))
    (Option.fold ~none:[] ~some:list_operand_locals block.value)
  @ read

and collect_tree_effects : Mir.statement_kind -> Mir.local list * Mir.local list * Mir.local list =
  function
  | Basic basic -> collect_effects basic
  | Choose { target; choice } ->
      let read, given = list_written target in
      (list_choice_locals choice @ read, given, [])
  | Assert_by_bit_vector { condition; _ } -> (list_operand_locals condition, [], [])
  | While _ | For _ | Fork _ | Provide _ | Resume _ | Yield _ | Jump _ ->
      failwith "a statement that holds blocks or jumps, where a formula holds none"

and collect_effects : Mir.basic -> Mir.local list * Mir.local list * Mir.local list = function
  | Assign { target; value; _ } ->
      let read, given = list_written target in
      (list_rvalue_locals value @ read, given, [])
  | Call { destination; call } ->
      let read, given = Option.fold ~none:([], []) ~some:list_written destination in
      (list_call_locals call @ read, given, [])
  | Lend { part; call } -> (list_call_locals call, [ part ], [])
  | Live locals -> ([], locals, [])
  | Dead locals -> ([], [], locals)
  | Assert value | Echo value -> (list_operand_locals value, [], [])
  | Loan_start { borrowed; _ } -> (list_operand_locals borrowed, [], [])
  | Loan_end _ | Ghost_assert _ | Ghost_assign _ | Ghost_choose _ | Proof _ | Evaluated_assert _ ->
      ([], [], [])

let collect_graph_effects :
    Mir.Graph.statement_kind -> Mir.local list * Mir.local list * Mir.local list = function
  | Basic basic -> collect_effects basic
  | Provide_start { provided; _ } ->
      ( List.concat_map
          (fun (provided : Mir.provided) -> list_operand_locals provided.value)
          provided,
        [],
        [] )
  | Provide_end -> ([], [], [])

let list_resumption_reads : Mir.Graph.resumption option -> Mir.local list = function
  | Some { winner; _ } -> [ winner ]
  | None -> []

let list_exit_entries : Mir.Graph.resumption option -> Mir.Graph.block list = function
  | Some { exits; _ } -> List.map (fun (exit : Mir.Graph.early_exit) -> exit.resume) exits
  | None -> []

let list_terminator_reads : Mir.Graph.terminator -> Mir.local list = function
  | Branch { condition; _ } -> list_operand_locals condition
  | For { iteration = Range { start; stop; _ }; resumption; _ } ->
      list_operand_locals start @ list_operand_locals stop @ list_resumption_reads resumption
  | For { iteration = Pull { cursor; _ }; resumption; _ } ->
      list_place_locals cursor @ list_resumption_reads resumption
  | Fork { resumption; _ } -> list_resumption_reads resumption
  | Yield { part; _ } -> list_operand_locals part
  | Return (Some value) | Cancel { returned = Some (value, _); _ } -> list_operand_locals value
  | Goto _ | Join _ | Iteration_end _
  | Return None
  | Cancel { returned = None; _ }
  | Unreachable | Written_unreachable | Todo ->
      []

let alive = 1
let ended = 2

let check definition (body : Mir.Graph.body) =
  let count = Array.length body.blocks and locals = Array.length body.locals in
  let raise_problem format =
    Printf.ksprintf (fun text -> Harness.fail "%s: %s" definition text) format
  in
  let describe local =
    let kind =
      match body.locals.(local).kind with
      | Source { local; _ } -> "source " ^ Option.value (Mir.find_local_name local) ~default:"?"
      | Temporary -> "temporary"
      | Lent _ -> "lent"
      | Ghost _ -> "ghost"
      | Ghost_parameter _ -> "ghost parameter"
    in
    let origin =
      Array.fold_left
        (fun origin (basic : Mir.Graph.basic_block) ->
          List.fold_left
            (fun origin (statement : Mir.Graph.statement) ->
              match (origin, statement.kind) with
              | ( None,
                  Basic (Assign { target = { root = Local assigned; projections = [] }; value; _ })
                )
                when assigned = local ->
                  Some
                    (match value with
                    | Operand (Use _) -> "use"
                    | Operand (Borrow _) -> "borrow"
                    | Operand _ -> "operand"
                    | Operation _ -> "operation"
                    | Compare _ -> "compare"
                    | Not _ -> "not"
                    | Construct _ -> "construct"
                    | Array _ -> "array"
                    | Is_variant _ -> "is_variant"
                    | Convert _ -> "convert"
                    | Copy _ -> "copy"
                    | Function_value _ -> "function"
                    | Lambda _ -> "lambda"
                    | Value_parameter _ -> "value_parameter"
                    | Specification _ -> "specification")
              | ( None,
                  Basic (Call { destination = Some { root = Local assigned; projections = [] }; _ })
                )
                when assigned = local ->
                  Some "call"
              | None, Basic (Lend { part; _ }) when part = local -> Some "lend"
              | _ -> origin)
            origin basic.statements)
        None body.blocks
    in
    kind ^ " " ^ Option.value origin ~default:"unassigned"
  in
  let check_block index =
    if index < 0 || index >= count then raise_problem "a jump to block %d" index
  in
  let check_local index = if index < 0 || index >= locals then raise_problem "local _%d" index in
  let loans =
    Array.fold_left
      (fun most (basic : Mir.Graph.basic_block) ->
        List.fold_left
          (fun most (statement : Mir.Graph.statement) ->
            match statement.kind with
            | Basic (Loan_start { loan; _ }) -> max most (loan + 1)
            | _ -> most)
          most basic.statements)
      0 body.blocks
  in
  let bindings = Array.make locals 0 in
  Array.iter
    (fun (basic : Mir.Graph.basic_block) ->
      List.iter
        (fun (statement : Mir.Graph.statement) ->
          match statement.kind with
          | Basic
              (Assign
                 {
                   target = { root = Local bound; projections = [] };
                   value = Operand (Borrow _);
                   _;
                 }) -> (
              bindings.(bound) <- bindings.(bound) + 1;
              match body.locals.(bound).kind with
              | Lent _ | Source { mode = Read | Mut; _ } -> ()
              | Temporary | Source { mode = Own; _ } | Ghost _ | Ghost_parameter _ ->
                  raise_problem "_%d (%s) is bound to a place, and is declared to own its value"
                    bound (describe bound))
          | _ -> ())
        basic.statements)
    body.blocks;
  Array.iteri
    (fun bound count ->
      if count > 1 <> body.locals.(bound).has_several_bindings then
        raise_problem "_%d (%s) is bound to a place by %d statements" bound (describe bound) count)
    bindings;
  let list_successors = Mir.Graph.list_block_successors body in
  Array.iteri
    (fun block (basic : Mir.Graph.basic_block) ->
      List.iter
        (fun (statement : Mir.Graph.statement) ->
          let read, given, ends = collect_graph_effects statement.kind in
          List.iter check_local (read @ given @ ends))
        basic.statements;
      List.iter check_local (list_terminator_reads basic.terminator);
      List.iter check_block (list_successors block);
      match basic.terminator with
      | For { part; body = inside; blocks; after; _ } ->
          check_local part;
          List.iter check_block (inside :: after :: blocks)
      | Fork { branches; join; _ } ->
          List.iter
            (fun (branch : Mir.Graph.branch) ->
              List.iter check_block (branch.entry :: branch.blocks))
            branches;
          Option.iter check_block join
      | _ -> ())
    body.blocks;
  let parts = ref [] in
  Array.iteri
    (fun index (basic : Mir.Graph.basic_block) ->
      (match Mir.Graph.find_iteration_loop basic.terminator with
      | Some loop -> (
          match body.blocks.(loop).terminator with
          | For { blocks; _ } when List.mem index blocks -> ()
          | _ ->
              raise_problem "block %d ends an iteration of %d, which is not a loop around it" index
                loop)
      | None -> ());
      match basic.terminator with
      | For { part; body = inside; blocks; after; resumption; _ } ->
          parts := part :: !parts;
          if not (List.mem inside blocks) then
            raise_problem "a loop's body %d is not among its blocks" inside;
          List.iter
            (fun inner ->
              match body.blocks.(inner).terminator with
              | Cancel _ -> ()
              | _ ->
                  List.iter
                    (fun target ->
                      if
                        target <> after
                        && (not (List.mem target blocks))
                        && not (List.mem target (list_exit_entries resumption))
                      then
                        raise_problem "block %d of the loop at %d jumps out to %d" inner index
                          target)
                    (list_successors inner))
            blocks
      | Fork { fork; branches; join; resumption; _ } ->
          let entries = List.map (fun (branch : Mir.Graph.branch) -> branch.entry) branches in
          List.iteri
            (fun position (branch : Mir.Graph.branch) ->
              let next =
                match (join, List.nth_opt entries (position + 1)) with
                | Some _, Some next -> Some next
                | join, _ -> join
              in
              List.iter
                (fun inner ->
                  match body.blocks.(inner).terminator with
                  | Join { fork = joined } when joined = fork ->
                      if list_successors inner <> Option.to_list next @ list_exit_entries resumption
                      then
                        raise_problem "branch %d of the block at %d joins to another block" position
                          index
                  | Cancel _ -> ()
                  | _ ->
                      List.iter
                        (fun target ->
                          if not (List.mem target branch.blocks) then
                            raise_problem "branch %d of the block at %d jumps out to %d" position
                              index target)
                        (list_successors inner))
                branch.blocks)
            branches
      | _ -> ())
    body.blocks;
  let held_by_exits =
    Array.fold_left
      (fun held (basic : Mir.Graph.basic_block) ->
        match basic.terminator with
        | Cancel { returned = Some (value, _); _ } -> list_operand_locals value @ held
        | _ -> held)
      [] body.blocks
  in
  let locals_in = Array.init (2 * count) (fun _ -> Array.make locals 0)
  and loans_in = Array.init (2 * count) (fun _ -> Array.make loans 0)
  and reached = Array.make (2 * count) false in
  List.iter (fun parameter -> locals_in.(0).(parameter) <- alive) (body.parameters @ body.captures);
  reached.(0) <- true;
  let pending = Queue.create () in
  Queue.add 0 pending;
  let flow target (state, open_loans) =
    let changed = ref (not reached.(target)) in
    reached.(target) <- true;
    Array.iteri
      (fun index value ->
        let merged = locals_in.(target).(index) lor value in
        if merged <> locals_in.(target).(index) then (
          locals_in.(target).(index) <- merged;
          changed := true))
      state;
    Array.iteri
      (fun index value ->
        let merged = loans_in.(target).(index) lor value in
        if merged <> loans_in.(target).(index) then (
          loans_in.(target).(index) <- merged;
          changed := true))
      open_loans;
    if !changed then Queue.add target pending
  in
  let entered = Hashtbl.create 4 in
  let run ~report node =
    let state = Array.copy locals_in.(node) and open_loans = Array.copy loans_in.(node) in
    let read at local =
      if report && state.(local) land ended <> 0 then
        raise_problem "block %d reads _%d where a path has ended it" at local
    in
    let apply at (statement : Mir.Graph.statement) =
      let read_locals, given, ends = collect_graph_effects statement.kind in
      List.iter (read at) read_locals;
      List.iter (fun local -> state.(local) <- alive) given;
      List.iter (fun local -> state.(local) <- ended) ends;
      match statement.kind with
      | Basic (Loan_start { loan; _ }) -> open_loans.(loan) <- alive
      | Basic (Loan_end ended_loans) ->
          List.iter (fun loan -> open_loans.(loan) <- ended) ended_loans
      | _ -> ()
    in
    let list_still_alive ~kept =
      List.filter
        (fun local -> state.(local) land alive <> 0 && not (List.mem local kept))
        (List.init locals Fun.id)
    in
    let list_still_open ~kept =
      List.filter
        (fun loan -> open_loans.(loan) land alive <> 0 && not (List.mem loan kept))
        (List.init loans Fun.id)
    in
    let check_return at value =
      let kept =
        body.parameters @ body.captures @ !parts @ held_by_exits
        @ match value with Some value -> list_operand_locals value | None -> []
      in
      if report then begin
        (match list_still_alive ~kept with
        | [] -> ()
        | local :: _ ->
            raise_problem "block %d returns with _%d alive (%s)" at local (describe local));
        match list_still_open ~kept:[] with
        | [] -> ()
        | loan :: _ -> raise_problem "block %d returns with loan %d open" at loan
      end
    in
    let check_iteration_end at =
      match Mir.Graph.find_iteration_loop body.blocks.(at).terminator with
      | Some loop ->
          (if report then
             match Hashtbl.find_opt entered loop with
             | Some (alive_then, open_then) -> (
                 (match list_still_alive ~kept:(alive_then @ !parts @ held_by_exits) with
                 | [] -> ()
                 | local :: _ -> raise_problem "block %d ends an iteration with _%d alive" at local);
                 match list_still_open ~kept:open_then with
                 | [] -> ()
                 | loan :: _ -> raise_problem "block %d ends an iteration with loan %d open" at loan
                 )
             | None -> ());
          flow (count + loop) (state, open_loans)
      | None -> ()
    in
    if node >= count then begin
      let loop = node - count in
      match body.blocks.(loop).terminator with
      | For { part; body = inside; after; resumption; _ } ->
          let iterating = Array.copy state in
          iterating.(part) <- alive;
          flow inside (iterating, open_loans);
          List.iter
            (fun target -> flow target (state, open_loans))
            (after :: list_exit_entries resumption)
      | _ -> ()
    end
    else
      let basic = body.blocks.(node) in
      List.iter (apply node) basic.statements;
      List.iter (read node) (list_terminator_reads basic.terminator);
      match basic.terminator with
      | For _ ->
          if not (Hashtbl.mem entered node) then
            Hashtbl.replace entered node (list_still_alive ~kept:[], list_still_open ~kept:[]);
          flow (count + node) (state, open_loans)
      | Iteration_end _ -> check_iteration_end node
      | Return value -> check_return node value
      | Cancel { task = Iteration _; _ } -> check_iteration_end node
      | _ -> List.iter (fun target -> flow target (state, open_loans)) (list_successors node)
  in
  while not (Queue.is_empty pending) do
    run ~report:false (Queue.pop pending)
  done;
  Array.iteri (fun node is_reached -> if is_reached then run ~report:true node) reached

let check_graph definition (mir : Mir.Graph.t) =
  check definition mir.body;
  Array.iter (check definition) mir.lambdas

type ghost_problem =
  | Ghost_writes_real_local of { local : Mir.local }
  | Real_code_names_ghost of { local : Mir.local }
  | Reads_unassigned_ghost of { ghost : int }
  | Ghost_data_race of { ghost : int }
  | Duplicate_ghost_number of { ghost : int }
  | Recursive_ghost_function of { function_ : int }

let show_ghost_problem = function
  | Ghost_writes_real_local { local } ->
      Printf.sprintf "ghost code writes _%d, which is no ghost" local
  | Real_code_names_ghost { local } -> Printf.sprintf "code that runs names the ghost _%d" local
  | Reads_unassigned_ghost { ghost } ->
      Printf.sprintf "a formula reads ghost %d on a path that does not assign it" ghost
  | Ghost_data_race { ghost } ->
      Printf.sprintf "two branches of a fork access ghost %d, and one of them assigns it" ghost
  | Duplicate_ghost_number { ghost } ->
      Printf.sprintf "more than one local of the tree declares ghost %d" ghost
  | Recursive_ghost_function { function_ } ->
      Printf.sprintf "ghost function %d calls itself" function_

let is_ghost_statement : Mir.basic -> bool = function
  | Ghost_assert _ | Ghost_assign _ | Ghost_choose _ | Proof _ | Evaluated_assert _ -> true
  | Assign _ | Call _ | Lend _ | Live _ | Dead _ | Assert _ | Echo _ | Loan_start _ | Loan_end _ ->
      false

let list_target_locals (target : Mir.operand Mir.target) =
  match target with
  | Indirect callee -> list_operand_locals callee
  | Function _ | Trait_method _ | Capability_method _ | Intrinsic _ -> []

let list_real_locals (statement : Mir.statement) =
  match statement.kind with
  | Basic basic when is_ghost_statement basic -> []
  | Basic basic ->
      let read, given, ends = collect_effects basic in
      read @ given @ ends
  | Choose { target; _ } -> list_place_locals target
  | Assert_by_bit_vector { condition; names; _ } -> list_operand_locals condition @ names
  | While { compared; _ } ->
      Option.fold ~none:[]
        ~some:(fun (compared : Mir.compared) ->
          list_operand_locals compared.left @ list_operand_locals compared.right)
        compared
  | For { iteration; part; elements; _ } ->
      part
      ::
      (match iteration with
      | Range { start; stop; _ } -> list_operand_locals start @ list_operand_locals stop
      | Pull { cursor; next; _ } -> list_place_locals cursor @ list_target_locals next.target)
      @ Option.fold ~none:[]
          ~some:(fun (elements : Mir.elements) ->
            list_place_locals elements.collection
            @
            match elements.element with
            | Sequence_element { place; _ } -> list_place_locals place
            | From_call local -> [ local ])
          elements
  | Provide { target; provided; _ } ->
      list_place_locals target
      @ List.concat_map
          (fun (provided : Mir.provided) -> list_operand_locals provided.value)
          provided
  | Resume { winner; exits } ->
      winner :: List.filter_map (fun (exit : Mir.early_exit) -> exit.returned) exits
  | Yield value | Jump (Return (Some value)) -> list_operand_locals value
  | Jump (Cancel { winner; returned; _ }) ->
      winner
      :: Option.fold ~none:[]
           ~some:(fun (value, local) -> local :: list_operand_locals value)
           returned
  | Fork _ | Jump (Return None | Break | Continue | Unreachable | Written_unreachable | Todo) -> []

let list_ghost_reads ~iter =
  let reads = ref [] in
  iter (fun (info : Mir.local_info) ->
      match info.kind with
      | Ghost ghost -> reads := ghost :: !reads
      | Source _ | Temporary | Lent _ | Ghost_parameter _ -> ());
  List.sort_uniq compare !reads

let list_formula_ghost_reads formula =
  list_ghost_reads ~iter:(fun visit -> Mir.iter_formula_locals visit formula)

let list_loop_formulas (loop : Mir.loop) =
  List.concat_map
    (function
      | Mir.Invariant { clause; _ } -> [ clause ]
      | Decreases measures -> measures
      | Cost { bound = Order_of amount | At_most amount | Exactly amount; _ } -> [ amount ])
    loop.clauses

let list_assigned_ghosts (block : Mir.block) =
  let assigned = ref [] in
  Mir.iter_run_block
    (fun (statement : Mir.statement) ->
      match statement.kind with
      | Basic (Ghost_assign { ghost; _ } | Ghost_choose { ghost; _ }) ->
          assigned := ghost :: !assigned
      | _ -> ())
    block;
  List.sort_uniq compare !assigned

let list_nested_ghost_reads (nested : Mir.nested_tree) =
  let code : Mir.t = { body = nested.body; lambdas = nested.lambdas; ghost_functions = [||] } in
  list_ghost_reads ~iter:(fun visit -> Mir.iter_locals visit code)

let list_block_ghost_reads (block : Mir.block) =
  let reads = ref [] in
  Mir.iter_run_block
    (fun (statement : Mir.statement) ->
      let formulas =
        match statement.kind with
        | Basic (Ghost_assert { condition = formula; _ } | Ghost_assign { value = formula; _ }) ->
            [ formula ]
        | Basic (Ghost_choose { condition; witness; _ }) -> [ condition; witness ]
        | While { loop; _ } | For { loop; _ } -> list_loop_formulas loop
        | _ -> []
      in
      List.iter (fun formula -> reads := list_formula_ghost_reads formula @ !reads) formulas;
      match statement.kind with
      | Basic (Proof nested | Evaluated_assert nested) ->
          reads := list_nested_ghost_reads nested @ !reads
      | _ -> ())
    block;
  List.sort_uniq compare !reads

type assigned = Unreachable | Assigned of int list

let join_assigned left right =
  match (left, right) with
  | Unreachable, other | other, Unreachable -> other
  | Assigned left, Assigned right -> Assigned (List.filter (fun ghost -> List.mem ghost right) left)

let check_ghost_body (body : Mir.body) =
  let problems = ref [] in
  let report problem = problems := problem :: !problems in
  let find_ghost local =
    match body.locals.(local).kind with
    | Ghost ghost -> Some ghost
    | Source _ | Temporary | Lent _ | Ghost_parameter _ -> None
  in
  let check_reads assigned reads =
    match assigned with
    | Unreachable -> ()
    | Assigned assigned ->
        List.iter
          (fun ghost ->
            if not (List.mem ghost assigned) then report (Reads_unassigned_ghost { ghost }))
          reads
  in
  let assign assigned local =
    match (assigned, find_ghost local) with
    | Assigned ghosts, Some ghost -> Assigned (ghost :: ghosts)
    | Assigned _, None ->
        report (Ghost_writes_real_local { local });
        assigned
    | Unreachable, _ -> Unreachable
  in
  let check_real_value = function
    | Some value ->
        List.iter
          (fun local ->
            if Option.is_some (find_ghost local) then report (Real_code_names_ghost { local }))
          (list_operand_locals value)
    | None -> ()
  in
  let rec walk_block assigned (block : Mir.block) =
    let after = List.fold_left walk_statement assigned block.statements in
    check_real_value block.value;
    after
  and walk_discarded assigned block = ignore (walk_block assigned block)
  and walk_statement assigned (statement : Mir.statement) =
    List.iter
      (fun local ->
        if Option.is_some (find_ghost local) then report (Real_code_names_ghost { local }))
      (list_real_locals statement);
    match statement.kind with
    | Basic (Ghost_assert { condition; _ }) ->
        check_reads assigned (list_formula_ghost_reads condition);
        assigned
    | Basic (Ghost_assign { ghost; value }) ->
        check_reads assigned (list_formula_ghost_reads value);
        assign assigned ghost
    | Basic (Ghost_choose { ghost; condition; witness; _ }) ->
        check_reads assigned (list_formula_ghost_reads witness);
        let chosen = assign assigned ghost in
        check_reads chosen (list_formula_ghost_reads condition);
        chosen
    | Basic (Proof nested | Evaluated_assert nested) ->
        check_reads assigned (list_nested_ghost_reads nested);
        assigned
    | Basic
        ( Assign _ | Call _ | Lend _ | Live _ | Dead _ | Assert _ | Echo _ | Loan_start _
        | Loan_end _ )
    | Yield _ ->
        assigned
    | Choose { choice = Conditional { condition; then_; else_ }; _ } ->
        let tested = walk_block assigned condition in
        join_assigned (walk_block tested then_) (walk_block tested else_)
    | Choose { choice = Cases cases; _ } ->
        snd
          (List.fold_left
             (fun (reaching, joined) (case : Mir.case) ->
               let tested = walk_block reaching case.tests in
               let guarded = Option.fold ~none:tested ~some:(walk_block tested) case.guard in
               (tested, join_assigned joined (walk_block guarded case.value)))
             (assigned, Unreachable) cases)
    | Choose { choice = Connective { left; right; _ }; _ } ->
        let after_left = walk_block assigned left in
        walk_discarded after_left right;
        after_left
    | While { loop; condition; body; failed; compared } ->
        List.iter
          (fun formula -> check_reads assigned (list_formula_ghost_reads formula))
          (list_loop_formulas loop);
        let tested = walk_block assigned condition in
        walk_discarded tested body;
        walk_discarded tested { statements = failed; value = None };
        Option.iter
          (fun (compared : Mir.compared) ->
            walk_discarded tested { statements = compared.statements; value = None })
          compared;
        tested
    | For { loop; elements; bindings; body; _ } ->
        List.iter
          (fun formula -> check_reads assigned (list_formula_ghost_reads formula))
          (list_loop_formulas loop);
        let counted =
          Option.fold ~none:assigned
            ~some:(fun (elements : Mir.elements) -> walk_block assigned elements.count)
            elements
        in
        walk_discarded (walk_block counted bindings) body;
        counted
    | Fork { branches; _ } ->
        List.iter (walk_discarded assigned) branches;
        let accesses =
          List.map
            (fun branch ->
              ( List.filter_map find_ghost (list_assigned_ghosts branch),
                list_block_ghost_reads branch ))
            branches
        in
        List.iteri
          (fun index (assigned_here, read_here) ->
            List.iteri
              (fun other (assigned_there, read_there) ->
                if index < other then
                  List.iter
                    (fun ghost -> report (Ghost_data_race { ghost }))
                    (List.sort_uniq compare
                       (List.filter
                          (fun ghost -> List.mem ghost assigned_there || List.mem ghost read_there)
                          assigned_here
                       @ List.filter (fun ghost -> List.mem ghost read_here) assigned_there)))
              accesses)
          accesses;
        assigned
    | Provide { body; _ } -> walk_block assigned body
    | Resume { exits; _ } ->
        List.iter (fun (exit : Mir.early_exit) -> walk_discarded assigned exit.resumed) exits;
        assigned
    | Assert_by_bit_vector { code; _ } ->
        walk_discarded assigned code;
        assigned
    | Jump _ -> Unreachable
  in
  walk_discarded (Assigned []) body.code;
  List.rev !problems

let list_recursive_ghost_functions (ghost_functions : Mir.ghost_function array) =
  let reaches_itself start =
    let visited = Hashtbl.create 4 in
    let rec reaches index =
      List.exists
        (fun callee ->
          callee = start
          || (not (Hashtbl.mem visited callee))
             && begin
               Hashtbl.replace visited callee ();
               reaches callee
             end)
        (Mir.list_ghost_calls ghost_functions.(index))
    in
    reaches start
  in
  List.filter_map
    (fun index ->
      if reaches_itself index then Some (Recursive_ghost_function { function_ = index }) else None)
    (List.init (Array.length ghost_functions) Fun.id)

let list_duplicate_ghost_numbers (code : Mir.t) =
  let declared =
    List.concat_map
      (fun (body : Mir.body) ->
        List.filter_map
          (fun (info : Mir.local_info) ->
            match info.kind with
            | Ghost ghost -> Some ghost
            | Source _ | Temporary | Lent _ | Ghost_parameter _ -> None)
          (Array.to_list body.locals))
      (code.body :: Array.to_list code.lambdas)
  in
  List.map
    (fun ghost -> Duplicate_ghost_number { ghost })
    (List.sort_uniq compare
       (List.filter (fun ghost -> List.length (List.filter (( = ) ghost) declared) > 1) declared))

let list_ghost_problems (code : Mir.t) =
  List.concat_map check_ghost_body (code.body :: Array.to_list code.lambdas)
  @ list_duplicate_ghost_numbers code
  @ list_recursive_ghost_functions code.ghost_functions

let check_tree definition (code : Mir.t) =
  match list_ghost_problems code with
  | [] -> ()
  | problems ->
      Harness.fail "%s: %s" definition (String.concat "; " (List.map show_ghost_problem problems))

let check_file database (file : Path.file) =
  let parts = Database.For_testing.make_mir_lookups database in
  List.iter
    (fun (declaration : Names.declaration) ->
      let key = declaration.key in
      let definition = Names.show_key key in
      match
        try parts.read_body_part key
        with Compiler_bug.Bug bug -> Harness.fail "%s: %s" definition bug.message
      with
      | Body code ->
          check_tree definition code.tree;
          check_graph definition code.graph;
          List.iter (fun (_, asserted) -> check_graph definition asserted) code.evaluated_asserts
      | Initializer _ | No_code -> ())
    ((Database.make_name_lookups database).list_declarations_in file)
