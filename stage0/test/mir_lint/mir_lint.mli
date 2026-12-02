val list_place_locals : Mir.place -> Mir.local list
val list_operand_locals : Mir.operand -> Mir.local list
val check : string -> Mir.Graph.body -> unit
val check_graph : string -> Mir.Graph.t -> unit

type ghost_problem =
  | Ghost_writes_real_local of { local : Mir.local }
  | Real_code_names_ghost of { local : Mir.local }
  | Reads_unassigned_ghost of { ghost : int }
  | Ghost_data_race of { ghost : int }
  | Duplicate_ghost_number of { ghost : int }
  | Recursive_ghost_function of { function_ : int }

val show_ghost_problem : ghost_problem -> string
val list_ghost_problems : Mir.t -> ghost_problem list
val check_tree : string -> Mir.t -> unit
val check_file : Database.t -> Path.file -> unit
