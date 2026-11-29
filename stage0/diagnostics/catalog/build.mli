val at : Source.origin -> Nodes.node Description.location
val over : Source.origin Description.range -> Nodes.node Description.location
val quote : Source.origin -> Nodes.node Description.piece
val quote_over : Source.origin Description.range -> Nodes.node Description.piece
val after : Source.origin -> Nodes.node Description.location
val write_hidden : Path.t -> Language.Visibility.t -> string
val show_callee : Path.t -> string
val name_call : Path.t option -> string
val describe_call : ?callee:Path.t -> Source.origin -> Nodes.node Description.piece list
val show_field_path : string -> string list -> string
