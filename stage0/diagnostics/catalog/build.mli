val at : Source.origin -> Nodes.node Description.location
val over : Source.origin Description.range -> Nodes.node Description.location
val quote : Source.origin -> Nodes.node Description.piece
val quote_over : Source.origin Description.range -> Nodes.node Description.piece
val after : Source.origin -> Nodes.node Description.location
val replace : Source.origin -> Nodes.node Description.piece list -> Nodes.node Description.edit

val insert_before :
  Source.origin -> Nodes.node Description.piece list -> Nodes.node Description.edit

val insert_after : Source.origin -> Nodes.node Description.piece list -> Nodes.node Description.edit

val delete :
  Source.origin Description.boundary ->
  Source.origin Description.boundary ->
  Nodes.node Description.edit

val remove_entry :
  Source.origin Description.range ->
  Source.origin Description.siblings ->
  Nodes.node Description.edit

val remove_lines : Source.origin Description.range -> Nodes.node Description.edit

val list_spelling_fixes :
  Source.origin -> written:string -> string list -> Nodes.node Description.fix list

val write_hidden : Path.t -> Language.Visibility.t -> string
val show_callee : Path.t -> string
val name_call : Path.t option -> string
val describe_call : ?callee:Path.t -> Source.origin -> Nodes.node Description.piece list

val add_lines_after :
  Source.origin -> Nodes.node Description.piece list list -> Nodes.node Description.edit

val show_field_path : string -> string list -> string
