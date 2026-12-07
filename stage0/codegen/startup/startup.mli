val render_runtime : tests:bool -> string
val render_sqlite_runtime : string

val render_tests_start :
  time_limit_ms:int ->
  cpu_time_limit_ms:int ->
  is_evaluation:bool ->
  runner:string ->
  string list ->
  initializers:string list ->
  string

val render_program_start : string -> initializers:string list -> string

module For_testing : sig
  val render_main_start : string -> string
end
