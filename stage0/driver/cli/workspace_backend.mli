val require_lowered_lookups : Database.t -> Path.package list -> Backend.lowered_lookups
val show_progress : Backend.progress -> unit

val create :
  ?report_progress:(Backend.progress -> unit) ->
  Workspace.snapshot ->
  Backend.lowered_lookups ->
  Backend.profile ->
  Backend.t
