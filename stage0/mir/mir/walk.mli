val list_nested_blocks : Tree.statement -> Tree.block list
val prune_leaving_paths : Tree.block -> Tree.block
val iter_code : (Tree.statement -> unit) -> Tree.t -> unit
val list_ghost_calls : Tree.ghost_function -> int list
val iter_run_block : (Tree.statement -> unit) -> Tree.block -> unit
val iter_run_statements : (Tree.statement -> unit) -> Tree.statement list -> unit
val iter_run_code : (Tree.statement -> unit) -> Tree.t -> unit
val iter_run_nested : (Tree.statement -> unit) -> Tree.nested_tree -> unit
val list_assigned_ghosts : Tree.block list -> int list
val iter_formula : (Tree.statement -> unit) -> Tree.formula -> unit
val visit_place : (Source.origin -> Tree.place -> unit) -> Source.origin -> Tree.place -> unit
val iter_places : (Source.origin -> Tree.place -> unit) -> Tree.t -> unit
val iter_formula_places : (Source.origin -> Tree.place -> unit) -> Tree.formula -> unit
val iter_locals : (Tree.local_info -> unit) -> Tree.t -> unit
val iter_formula_locals : (Tree.local_info -> unit) -> Tree.formula -> unit
val list_leading_fields : Tree.projection list -> string list
val list_mut_provided_places : Tree.provided list -> Tree.place list

type changed = { origin : Source.origin; place : Tree.place; is_elements : bool }

val classify_changed_part : changed -> string list * bool
val list_parameter_arguments : Tree.call -> Tree.argument list

val list_changed_places :
  list_modified:(Tree.callee -> int -> Types.modified list option) ->
  Tree.statement list ->
  changed list

val find_callee : Tree.statement -> Tree.callee option
val is_in_sequence : Tree.place -> bool
val extract_operand_type : Tree.operand -> Types.ty
