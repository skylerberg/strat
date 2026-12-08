val check :
  Interface.Lookups.t -> names:Names.lookups -> Names.source -> Names.key -> Core.t -> unit

val check_file : Database.t -> Path.file -> unit
val show_target : Core.operand Core.target -> string
