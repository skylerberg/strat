let raise_bug format = Compiler_bug.raise_bug ~stage:"MIR" format

type block = int
type early_exit = { resume : block; returned : Tree.local option }
type branch = { entry : block; blocks : block list }

type statement_kind =
  | Basic of Tree.basic
  | Provide_start of { provided : Tree.provided list; can_use_tasks : bool }
  | Provide_end

type statement = { kind : statement_kind; origin : Source.origin }

type loop_head = {
  iteration : Tree.iteration;
  part : Tree.local;
  elements : Tree.elements option;
  body : block;
  blocks : block list;
  after : block;
  resumed : block option;
  loop : Tree.loop;
}

type terminator =
  | Goto of block
  | Branch of { condition : Tree.operand; yes : block; no : block }
  | For of loop_head
  | Fork of {
      fork : Tree.node;
      concurrent : bool;
      branches : branch list;
      join : block option;
      resumed : block option;
    }
  | Join of { fork : Tree.node; next : block option; resumed : block option }
  | Iteration_end of { loop : block }
  | Yield of { mode : Language.Mode.t; part : Tree.yielded; resume : block }
  | Return of Tree.operand option
  | Cancel of {
      task : Tree.task;
      resumed : block;
      winner : Tree.local;
      number : int;
      returned : (Tree.operand * Tree.local) option;
    }
  | Resume of { winner : Tree.local; exits : early_exit list }
  | Unreachable
  | Written_unreachable
  | Todo

type basic_block = {
  statements : statement list;
  terminator : terminator;
  terminator_origin : Source.origin;
}

type body = {
  parameters : Tree.local list;
  captures : Tree.local list;
  locals : Tree.local_info array;
  blocks : basic_block array;
}

type t = { body : body; lambdas : body array }

let list_entries branches = List.map (fun branch -> branch.entry) branches

let list_successors = function
  | Goto block -> [ block ]
  | Branch { yes; no; _ } -> [ yes; no ]
  | For { body; after; resumed; _ } -> [ body; after ] @ Option.to_list resumed
  | Fork { branches; join; resumed; _ } ->
      (match (join, branches) with
        | Some _, first :: _ -> [ first.entry ]
        | Some join, [] -> [ join ]
        | None, _ -> list_entries branches)
      @ Option.to_list resumed
  | Join { next; resumed; _ } -> Option.to_list next @ Option.to_list resumed
  | Yield { resume; _ } -> [ resume ]
  | Cancel { resumed; _ } -> [ resumed ]
  | Resume { exits; _ } -> List.map (fun exit -> exit.resume) exits
  | Iteration_end _ | Return _ | Unreachable | Written_unreachable | Todo -> []

type fork_shape = { branches : branch list; join : block option }

let canonicalize (closed : basic_block option array) =
  let read_block block =
    match closed.(block) with
    | Some basic -> basic
    | None -> raise_bug "block %d is reached and was never closed" block
  in
  let shapes = Hashtbl.create 4 and branch_ends = Hashtbl.create 4 in
  Array.iter
    (function
      | Some { terminator = Fork { fork; branches; join; _ }; _ } ->
          Hashtbl.replace shapes fork { branches; join };
          List.iteri
            (fun index (branch : branch) ->
              List.iter
                (fun block ->
                  match closed.(block) with
                  | Some { terminator = Join { fork = joined; _ }; _ } when joined = fork ->
                      Hashtbl.replace branch_ends block index
                  | _ -> ())
                branch.blocks)
            branches
      | _ -> ())
    closed;
  let read_shape fork =
    match Hashtbl.find_opt shapes fork with
    | Some shape -> shape
    | None -> raise_bug "the end of a branch of a block that does not fork"
  in
  let ended = Hashtbl.create 4 in
  let count_ended fork = Option.value (Hashtbl.find_opt ended fork) ~default:0 in
  let is_joined fork = count_ended fork = List.length (read_shape fork).branches in
  let list_join fork = if is_joined fork then Option.to_list (read_shape fork).join else [] in
  let visited = Array.make (Array.length closed) false and order = ref [] in
  let rec visit block =
    if not visited.(block) then begin
      visited.(block) <- true;
      List.iter visit
        (match (read_block block).terminator with
        | Fork { fork; branches; resumed; _ } ->
            list_entries branches @ Option.to_list resumed @ list_join fork
        | Join { fork; resumed; _ } ->
            Hashtbl.replace ended fork (count_ended fork + 1);
            Option.to_list resumed @ list_join fork
        | terminator -> list_successors terminator);
      order := block :: !order
    end
  in
  visit 0;
  let renumbered = Array.make (Array.length closed) None in
  List.iteri (fun index block -> renumbered.(block) <- Some index) !order;
  let read_target block =
    match renumbered.(block) with
    | Some index -> index
    | None -> raise_bug "a jump to block %d, which is unreachable" block
  in
  let renumber_blocks blocks = List.filter_map (fun block -> renumbered.(block)) blocks in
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
  let find_join fork =
    if is_joined fork then Option.map read_target (read_shape fork).join else None
  in
  let find_next fork at =
    if is_joined fork then
      match List.nth_opt (read_shape fork).branches (Hashtbl.find branch_ends at + 1) with
      | Some next -> Some (read_target next.entry)
      | None -> find_join fork
    else None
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
            resumed = Option.map read_target loop.resumed;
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
            join = find_join fork.fork;
            resumed = Option.map read_target fork.resumed;
          }
    | Join { fork; resumed; _ } ->
        Join { fork; next = find_next fork at; resumed = Option.map read_target resumed }
    | Yield yielded -> Yield { yielded with resume = read_target yielded.resume }
    | Cancel cancel -> Cancel { cancel with resumed = read_target cancel.resumed }
    | Resume { winner; exits } ->
        Resume
          {
            winner;
            exits = List.map (fun exit -> { exit with resume = read_target exit.resume }) exits;
          }
    | Iteration_end _ -> Iteration_end { loop = renumber_loop at }
    | (Return _ | Unreachable | Written_unreachable | Todo) as other -> other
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

let list_block_successors (body : body) block =
  let terminator = body.blocks.(block).terminator in
  (match find_iteration_loop terminator with
    | Some loop -> list_successors (For (read_loop_head body loop))
    | None -> [])
  @ list_successors terminator

module For_testing = struct
  let list_successors = list_successors
end
