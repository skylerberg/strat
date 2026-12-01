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

val canonicalize : basic_block option array -> basic_block array
val list_entry_locals : body -> Tree.local list
val find_iteration_loop : terminator -> block option
val read_loop_head : body -> block -> loop_head
val list_block_successors : body -> block -> block list

module For_testing : sig
  val list_successors : terminator -> block list
end
