type t

val create :
  print_out:(string -> unit) ->
  print_err:(string -> unit) ->
  is_terminal:bool ->
  is_colored:bool ->
  columns:int option ->
  t

val with_ : t -> (unit -> 'a) -> 'a
val print : string -> unit
val print_line : string -> unit
val printf : ('a, unit, string, unit) format4 -> 'a
val eprint : string -> unit
val eprint_line : string -> unit
val eprintf : ('a, unit, string, unit) format4 -> 'a
val show_activity : ?items:int -> string -> unit
val show_progress : ?details:string list -> string -> completed:int -> total:int -> unit
val end_stage : unit -> unit
val end_table : unit -> unit
val begin_section : string option -> unit
val read_microseconds : unit -> int
val show_duration : int -> string
val is_terminal : unit -> bool
val is_colored : unit -> bool
val columns : unit -> int option
val json : unit -> bool
val set_json : bool -> unit
val set_timed : bool -> unit
val show_list : string list -> string

module For_testing : sig
  val cut : string -> int -> string
  val step_width : int
  val make_timed_row : is_colored:bool -> step:string -> items:string -> int -> string
end
