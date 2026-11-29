type t
type location = Catalog.Codegen.location = { file : Path.file; line : int; column : int }

val create :
  find_key:(Path.t -> Resolve.Names.key option) ->
  source:Resolve.Names.source ->
  read_source:(Path.file -> Source.t) ->
  t

val locate : t -> Path.t -> int -> location
val locate_site : t -> Lowered.site -> location
