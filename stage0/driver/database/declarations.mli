val encode_entry :
  source:int ->
  module_:Path.module_ ->
  file_name:string ->
  int ->
  Resolve.Names.entry ->
  Store.entry

type impl_entry = { declared_in : Path.module_; entry : (Path.t * Path.t) * Path.t }

val make_lookups :
  Store.t ->
  note:(Kind.lookup -> int -> string -> unit) ->
  list_dependency_names:(Path.package -> Path.package list) ->
  read_definition:(Resolve.Names.key -> Syntax.definition) ->
  read_spans:(Resolve.Names.key -> Source.Definition_span.t array) ->
  list_broken_parts:(Resolve.Names.key -> Resolve.Parts.part list) ->
  Resolve.Names.lookups

val make_source :
  Store.t ->
  note:(Kind.lookup -> int -> string -> unit) ->
  read_spans:(Resolve.Names.key -> Source.Definition_span.t array) ->
  Resolve.Names.source

type change = { target : Kind.target; scope : int; name : string; is_spans_only : bool }

val list_replaced_targets :
  Store.t ->
  before:Store.schema option ->
  after:Store.schema option ->
  (Kind.target * int * string) list

type written = {
  changes : change list;
  added : Store.definition list;
  removed : Store.definition list;
}

val written_origin : int
val derived_impl_origin : int
val inherited_method_origin : int
val derived_method_origin : int

val encode_synthesized :
  origin:int ->
  kind:Resolve.Names.kind ->
  Resolve.Names.key ->
  synthesized_from:int ->
  container:int option ->
  Store.definition

val decode_key : string -> Resolve.Names.key
val decode_entry : Store.entry -> Resolve.Names.entry
val decode_declaration : Store.definition -> Resolve.Names.declaration
val list_tests : Store.t -> Path.package -> string -> Resolve.Names.key list
val decode_file : string -> Path.file
val decode_kind : int -> Resolve.Names.kind
val rank_kind : Resolve.Names.kind -> int

val write_modules :
  Store.t ->
  (int
  * Path.module_
  * (Path.file * string) list
  * Resolve.Namespace.module_declarations
  * Resolve.module_resolution)
  list ->
  (int * written) list
