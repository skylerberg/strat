val list_nested_blocks : Tree.statement -> Tree.block list
val iter_code : (Tree.statement -> unit) -> Tree.t -> unit
val list_ghost_calls : Tree.ghost_function -> int list
val iter_run_block : (Tree.statement -> unit) -> Tree.block -> unit
val iter_run_code : (Tree.statement -> unit) -> Tree.t -> unit
val iter_run_nested : (Tree.statement -> unit) -> Tree.nested_tree -> unit
val list_assigned_ghosts : Tree.block list -> int list
val iter_formula : (Tree.statement -> unit) -> Tree.formula -> unit
val visit_place : (Source.origin -> Mir.place -> unit) -> Source.origin -> Mir.place -> unit
val iter_places : (Source.origin -> Mir.place -> unit) -> Tree.t -> unit
val iter_formula_places : (Source.origin -> Mir.place -> unit) -> Tree.formula -> unit
val iter_locals : (Mir.local_info -> unit) -> Tree.t -> unit
val iter_formula_locals : (Mir.local_info -> unit) -> Tree.formula -> unit

val list_changed_places :
  list_modified:(Mir.callee -> int -> Types.modified list option) ->
  Tree.block list ->
  Mir.changed list

val find_callee : Tree.statement -> Mir.callee option
