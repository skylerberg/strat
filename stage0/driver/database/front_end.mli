val parse : Path.file -> string -> Syntax.file * Renderer.file_diagnostic list
val invalidate_exports : Tracker.t -> unit
val invalidate_module : Tracker.t -> int -> unit
val invalidate_packages : Tracker.t -> Path.package list -> unit
val load_all_exports : Tracker.t -> Path.package list * Resolve.Exports.t

val load_dependencies_by_package :
  Tracker.t -> Path.package list -> (Path.package, Path.package) Hashtbl.t

val visible_packages_of :
  (Path.package, Path.package) Hashtbl.t -> Path.package -> Path.package list

val build_module_data :
  Resolve.Namespace.module_declarations -> Resolve.module_resolution -> Tracker.module_front_end

val read_definition : Tracker.t -> Resolve.Names.key -> Syntax.definition

val read_spans :
  Tracker.t -> ?allow_stale:bool -> Resolve.Names.key -> Source.Definition_span.t array

val list_broken_parts : Tracker.t -> Resolve.Names.key -> Resolve.Parts.part list

val read_resolved :
  Tracker.t -> Resolve.section -> Resolve.Names.key -> Resolve.resolved Tracker.outcome

val find_trait_header :
  Tracker.t -> Resolve.Names.key -> Resolve.trait_header Tracker.outcome option

val find_resolved_merged : Tracker.t -> Resolve.Names.key -> Resolve.resolved option

val list_module_imports :
  Tracker.t -> Path.module_ -> (Path.file * Resolve.Namespace.import list) list
