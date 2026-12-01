type t

val gather : Workspace.snapshot -> Database.t -> Path.file list -> t list
val to_json : t -> Json.t
val render : t -> string
