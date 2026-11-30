type unsupported = {
  location : Obligation.location;
  construct : Catalog.Prover.construct;
  foreign_definition : Path.t option;
}

exception Unsupported of unsupported

val raise_unsupported : Obligation.location -> Catalog.Prover.construct -> 'a
val run_in_source : State.frame -> (unit -> 'a) -> 'a
val raise_bug : ('a, unit, string, 'b) format4 -> 'a

val list_method_type_arguments :
  Types.trait_reference -> self_type:Types.ty -> Types.argument list -> Types.argument list

val read_parameter_name : Mir.parameter -> string
val list_clauses : Mir.requirement list -> Mir.formula list
val declare_value_symbol : State.frame -> Logic.symbol -> Logic.sort -> Logic.term
val declare_fresh : State.frame -> string -> Logic.sort -> Logic.term
val close_over_binders : State.frame -> Logic.term -> Logic.term option
val add_theorem : State.frame -> because:Query.reason -> Logic.term -> unit
val define : State.frame -> Logic.term -> Logic.term -> unit
val assume : ?under:Logic.term -> State.frame -> Logic.term -> unit
val remove_panic : Types.capability_set -> Types.capability_set
val locate : State.frame -> Source.origin -> Obligation.location
val locate_source : State.environment -> State.source -> Source.origin -> Obligation.location
val quote : State.source -> Source.origin -> Catalog.Prover.quoted
val is_home : State.frame -> bool
val is_in_home_package : State.frame -> bool
val run_once_at_top_level : State.frame -> Tables.stated -> (State.frame -> unit) -> unit

val run_in_axiom_scope :
  State.frame -> Logic.symbol list -> (State.frame -> 'value) -> 'value * Logic.term list

val suppose : State.frame -> string -> Logic.term * State.frame
