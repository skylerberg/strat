let raise_bug format = Compiler_bug.raise_bug ~stage:"MIR" format

type block = int
type early_exit = { resume : block; returned : Instructions.local option }
type branch = { entry : block; blocks : block list }

type statement_kind =
  | Basic of Instructions.basic
  | Provide_start of { provided : Instructions.provided list; can_use_tasks : bool }
  | Provide_end

type statement = { kind : statement_kind; origin : Source.origin }
type resumption = { winner : Instructions.local; exits : early_exit list }

type loop_head = {
  iteration : Instructions.iteration;
  part : Instructions.local;
  elements : Instructions.loop_elements option;
  body : block;
  blocks : block list;
  after : block;
  resumption : resumption option;
  loop : Instructions.loop_info;
}

type terminator =
  | Goto of block
  | Branch of { condition : Instructions.operand; yes : block; no : block }
  | For of loop_head
  | Fork of {
      fork : Instructions.node;
      branches : branch list;
      join : block option;
      resumption : resumption option;
    }
  | Join of { fork : Instructions.node }
  | Iteration_end of { loop : block }
  | Return of Instructions.operand option
  | Cancel of {
      task : Instructions.task;
      winner : Instructions.local;
      number : int;
      returned : (Instructions.operand * Instructions.local) option;
    }
  | Unreachable
  | Written_unreachable
  | Todo

type basic_block = {
  statements : statement list;
  terminator : terminator;
  terminator_origin : Source.origin;
}

type body = {
  parameters : Instructions.local list;
  captures : Instructions.local list;
  locals : Instructions.local_info array;
  blocks : basic_block array;
  modifies : Types.modified list;
  views : Types.viewed list option;
}

type t = { body : body; lambdas : body array }

let list_exits = function
  | Some resumption -> List.map (fun exit -> exit.resume) resumption.exits
  | None -> []

let find_group : Instructions.task -> Instructions.node = function
  | Branch { fork; _ } -> fork
  | Iteration { loop } -> loop

let ends_branch read fork block =
  match read block with Some (Join { fork = joined }) -> joined = fork | _ -> false

let make_successors ~is_chained (read : block -> terminator option) count =
  let group_exits = Hashtbl.create 4 and chained = Hashtbl.create 4 in
  for block = 0 to count - 1 do
    match read block with
    | Some (For head) -> Hashtbl.replace group_exits head.loop.node (list_exits head.resumption)
    | Some (Fork { fork; branches; join; resumption; _ }) ->
        Hashtbl.replace group_exits fork (list_exits resumption);
        Option.iter
          (fun join ->
            if is_chained then
              let ends =
                List.map
                  (fun (branch : branch) ->
                    match List.find_opt (ends_branch read fork) branch.blocks with
                    | Some ended -> ended
                    | None -> raise_bug "a joined block has a branch that never ends")
                  branches
              in
              List.iter2 (Hashtbl.replace chained) (block :: ends)
                (List.map (fun (branch : branch) -> branch.entry) branches @ [ join ]))
          join
    | Some _ | None -> ()
  done;
  let list_group_exits group = Option.value (Hashtbl.find_opt group_exits group) ~default:[] in
  let list_loop_successors (head : loop_head) =
    [ head.body; head.after ] @ list_exits head.resumption
  in
  fun block ->
    match read block with
    | None -> []
    | Some terminator -> (
        match (Hashtbl.find_opt chained block, terminator) with
        | Some next, (Fork { fork; _ } | Join { fork }) -> next :: list_group_exits fork
        | None, Fork { fork; branches; _ } ->
            List.map (fun branch -> branch.entry) branches @ list_group_exits fork
        | None, Join { fork } -> list_group_exits fork
        | _, Goto block -> [ block ]
        | _, Branch { yes; no; _ } -> [ yes; no ]
        | _, For head -> list_loop_successors head
        | _, Iteration_end { loop } -> (
            match read loop with
            | Some (For head) -> list_loop_successors head
            | _ -> raise_bug "the end of an iteration names block %d, which is no loop" loop)
        | _, Cancel { task; _ } -> list_group_exits (find_group task)
        | _, (Return _ | Unreachable | Written_unreachable | Todo) -> [])

let canonicalize (closed : basic_block option array) =
  let read_block block =
    match closed.(block) with
    | Some basic -> basic
    | None -> raise_bug "block %d is reached and was never closed" block
  in
  let read block = Option.map (fun basic -> basic.terminator) closed.(block) in
  let list_successors = make_successors ~is_chained:false read (Array.length closed) in
  let visited = Array.make (Array.length closed) false and order = ref [] in
  let visit_from root =
    let reached = ref [] in
    let rec visit block =
      if not visited.(block) then begin
        visited.(block) <- true;
        ignore (read_block block);
        List.iter visit (list_successors block);
        reached := block :: !reached
      end
    in
    visit root;
    order := !order @ !reached
  in
  let is_joined branches fork =
    List.for_all
      (fun (branch : branch) ->
        List.exists (fun block -> visited.(block) && ends_branch read fork block) branch.blocks)
      branches
  in
  let rec reach_joins () =
    let joins =
      List.filter_map
        (fun block ->
          match read block with
          | Some (Fork { fork; branches; join = Some join; _ })
            when (not visited.(join)) && is_joined branches fork ->
              Some join
          | _ -> None)
        !order
    in
    if joins <> [] then begin
      List.iter visit_from joins;
      reach_joins ()
    end
  in
  visit_from 0;
  reach_joins ();
  let renumbered = Array.make (Array.length closed) None in
  List.iteri (fun index block -> renumbered.(block) <- Some index) !order;
  let read_target block =
    match renumbered.(block) with
    | Some index -> index
    | None -> raise_bug "a jump to block %d, which is unreachable" block
  in
  let renumber_blocks blocks = List.filter_map (fun block -> renumbered.(block)) blocks in
  let renumber_resumption =
    Option.map (fun resumption ->
        {
          resumption with
          exits =
            List.map (fun exit -> { exit with resume = read_target exit.resume }) resumption.exits;
        })
  in
  let innermost = Hashtbl.create 4 in
  List.iter
    (fun loop ->
      match (read_block loop).terminator with
      | For { blocks = inside; _ } ->
          let size = List.length inside in
          List.iter
            (fun block ->
              match Hashtbl.find_opt innermost block with
              | Some (_, known) when known <= size -> ()
              | _ -> Hashtbl.replace innermost block (loop, size))
            inside
      | _ -> ())
    !order;
  let renumber_loop block =
    match Hashtbl.find_opt innermost block with
    | Some (loop, _) -> read_target loop
    | None -> raise_bug "the end of an iteration outside every loop"
  in
  let renumber at = function
    | Goto block -> Goto (read_target block)
    | Branch branch ->
        Branch { branch with yes = read_target branch.yes; no = read_target branch.no }
    | For loop ->
        For
          {
            loop with
            body = read_target loop.body;
            blocks = renumber_blocks loop.blocks;
            after = read_target loop.after;
            resumption = renumber_resumption loop.resumption;
          }
    | Fork fork ->
        Fork
          {
            fork with
            branches =
              List.map
                (fun (branch : branch) ->
                  { entry = read_target branch.entry; blocks = renumber_blocks branch.blocks })
                fork.branches;
            join =
              (if is_joined fork.branches fork.fork then Option.map read_target fork.join else None);
            resumption = renumber_resumption fork.resumption;
          }
    | Iteration_end _ -> Iteration_end { loop = renumber_loop at }
    | (Join _ | Cancel _ | Return _ | Unreachable | Written_unreachable | Todo) as other -> other
  in
  Array.of_list
    (List.map
       (fun block ->
         let basic = read_block block in
         { basic with terminator = renumber block basic.terminator })
       !order)

let list_entry_locals (body : body) = body.parameters @ body.captures
let find_iteration_loop = function Iteration_end { loop } -> Some loop | _ -> None

let read_loop_head (body : body) loop =
  match body.blocks.(loop).terminator with
  | For head -> head
  | _ -> raise_bug "the end of an iteration names block %d, which is no loop" loop

let list_block_successors (body : body) =
  make_successors ~is_chained:true
    (fun block -> Some body.blocks.(block).terminator)
    (Array.length body.blocks)

let body_has_todo (body : body) =
  Array.exists (fun (basic : basic_block) -> basic.terminator = Todo) body.blocks

let has_todo (graph : t) = body_has_todo graph.body || Array.exists body_has_todo graph.lambdas

let list_changed_places ~list_modified (body : body) =
  let changed = ref [] in
  let note_all items = List.iter (fun item -> changed := item :: !changed) items in
  let note origin place =
    changed := { Instructions.origin; place; is_elements = false } :: !changed
  in
  let note_local origin local = note origin { Instructions.root = Local local; projections = [] } in
  Array.iter
    (fun (basic : basic_block) ->
      List.iter
        (fun (statement : statement) ->
          let origin = statement.origin in
          match statement.kind with
          | Basic basic ->
              note_all (Instructions.list_basic_changed_places ~list_modified origin basic)
          | Provide_start { provided; _ } ->
              List.iter (note origin) (Instructions.list_mut_provided_places provided)
          | Provide_end -> ())
        basic.statements;
      let origin = basic.terminator_origin in
      match basic.terminator with
      | For { iteration = Pull { cursor; next; _ }; _ } ->
          note_all (Instructions.list_passed_changed_places ~list_modified origin next 0 cursor)
      | Return (Some (Borrow { place; mode = Language.Mode.Mut; _ })) -> note origin place
      | Cancel { winner; returned; _ } ->
          note_local origin winner;
          Option.iter
            (fun (operand, local) ->
              (match operand with
              | Instructions.Borrow { place; mode = Language.Mode.Mut; _ } -> note origin place
              | Borrow _ | Use _ | Take _ | Immediate _ -> ());
              note_local origin local)
            returned
      | Goto _ | Branch _
      | For { iteration = Range _; _ }
      | Fork _ | Join _ | Iteration_end _ | Return _ | Unreachable | Written_unreachable | Todo ->
          ())
    body.blocks;
  List.rev !changed
