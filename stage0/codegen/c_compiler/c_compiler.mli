type t

val variables : string list

val find :
  ?debug_prefix_maps:(string * string) list ->
  x86_64_level:X86_64_level.t ->
  objects:string ->
  unit ->
  (t, string) result

val make_fingerprint : t -> Profile.t -> string

type contents = Code | Data

type source = {
  name : string;
  contents : contents;
  uses_header : bool;
  text_hash : string;
  read_text : unit -> string;
}

val hash_text : string -> string
val make_source : ?uses_header:bool -> name:string -> contents -> string -> source

type progress = Compiling of { compiled : int; total : int } | Linking of { objects : int }

val build_executable :
  ?report_progress:(progress -> unit) ->
  ?dsym_bundle:string ->
  ?shared_header:(unit -> string) ->
  ?libraries:string list ->
  t ->
  Profile.t ->
  sources:source list ->
  output:string ->
  (unit, string) result

module For_testing : sig
  val reject_warnings : t -> t
  val has_sanitizer : t -> bool
  val split_flags : string -> (string list, string) result
  val compile : t -> Profile.t -> text:string -> output:string -> (unit, string) result

  val compile_objects :
    ?shared_header:(unit -> string) -> t -> Profile.t -> source list -> (string list, string) result
end
