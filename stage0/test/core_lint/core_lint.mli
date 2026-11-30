val check :
  Interface.Lookups.t -> names:Names.lookups -> Names.source -> Names.key -> Core.t -> unit

val check_file : Database.t -> Path.file -> int
val show_target : Core.operand Shared_types.target -> string
