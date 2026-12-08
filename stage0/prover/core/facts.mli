type unsupported = {
  location : Obligation.location;
  construct : Catalog.Prover.construct;
  foreign_definition : Path.t option;
}

exception Unsupported of unsupported

val raise_unsupported : Obligation.location -> Catalog.Prover.construct -> 'a
val run_in_source : State.symbolic_state -> (unit -> 'a) -> 'a
val raise_bug : ('a, unit, string, 'b) format4 -> 'a

val list_method_type_arguments :
  Types.trait_reference -> self_type:Types.ty -> Types.argument list -> Types.argument list

val read_parameter_name : Prover_tree.parameter -> string
val list_clauses : Prover_tree.requirement list -> Prover_tree.formula list
val declare_value_symbol : State.symbolic_state -> Logic.symbol -> Logic.sort -> Logic.term
val declare_fresh : State.symbolic_state -> string -> Logic.sort -> Logic.term
val close_over_binders : State.symbolic_state -> Logic.term -> Logic.term option
val add_theorem : State.symbolic_state -> because:Query.reason -> Logic.term -> unit
val define : State.symbolic_state -> Logic.term -> Logic.term -> unit
val assume : ?under:Logic.term -> State.symbolic_state -> Logic.term -> unit
val remove_panic : Types.capability_set -> Types.capability_set
val locate : State.symbolic_state -> Source.origin -> Obligation.location
val locate_source : State.environment -> State.source -> Source.origin -> Obligation.location
val quote : State.source -> Source.origin -> Catalog.Prover.quoted
val is_home : State.symbolic_state -> bool
val is_in_home_package : State.symbolic_state -> bool

val run_once_at_top_level :
  State.symbolic_state -> Tables.stated -> (State.symbolic_state -> unit) -> unit

val run_in_axiom_scope :
  State.symbolic_state ->
  Logic.symbol list ->
  (State.symbolic_state -> 'value) ->
  'value * Logic.term list

val suppose : State.symbolic_state -> string -> Logic.term * State.symbolic_state
