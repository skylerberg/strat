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
  | Yield of { part : Instructions.operand; resume : block }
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
}

type t = { body : body; lambdas : body array }

val canonicalize : basic_block option array -> basic_block array
val list_entry_locals : body -> Instructions.local list
val find_iteration_loop : terminator -> block option
val read_loop_head : body -> block -> loop_head
val list_block_successors : body -> block -> block list
val has_todo : t -> bool

val list_changed_places :
  list_modified:(Instructions.callee -> int -> Types.modified list option) ->
  body ->
  Instructions.changed list
