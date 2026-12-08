val find_induction_bound : State.symbolic_state -> State.ranked_value list -> Logic.term option

val enter_definition :
  State.symbolic_state -> parameters:Prover_tree.parameter list -> State.symbolic_state

val read_induction_bound : State.symbolic_state -> Logic.term option

val makes_inductive_values :
  State.environment ->
  generics:Types.generic list ->
  substitution:Types.substitution ->
  Call_edges.assumption list ->
  bool

val find_law_induction_premise :
  State.symbolic_state ->
  State.clauses ->
  substitution:Types.substitution ->
  inputs:Logic.term list ->
  Logic.term option

val reject_unreached_calls_without_decrease : State.symbolic_state -> unit

val check_measured_recursion :
  State.symbolic_state ->
  Obligation.location ->
  edge:Catalog.Prover.recursive_edge ->
  State.clauses ->
  callee_entry:State.symbolic_state ->
  unit

val check_recursive_call :
  State.symbolic_state ->
  Obligation.location ->
  origin:Source.origin ->
  path:Path.t ->
  State.clauses ->
  callee_entry:State.symbolic_state ->
  unit

val find_induction_premise :
  State.symbolic_state ->
  State.clauses ->
  callee:Path.t ->
  callee_entry:State.symbolic_state ->
  argument_at:(int -> Logic.term) ->
  Logic.term option

val find_recursive_callee :
  State.symbolic_state -> Obligation.location -> Path.t option -> Path.t option

val reject_uncompared_recursion :
  State.symbolic_state -> Obligation.location -> Path.t option -> unit

val reject_recursion_through_higher_order_argument :
  State.symbolic_state -> Obligation.location -> Prover_tree.statement -> unit

type loop_measure = { read : State.symbolic_state -> Logic.term list; at_head : Logic.term list }

val find_written_measures : Prover_tree.loop_clause list -> Prover_tree.formula list option
val read_measures : State.symbolic_state -> Prover_tree.formula list -> Logic.term list

val make_comparison_measure :
  State.symbolic_state ->
  (Language.Comparison.t * (State.symbolic_state -> Logic.term * Logic.term)) option ->
  (State.symbolic_state -> Logic.term list) option

val read_loop_measure :
  ?implicit:(State.symbolic_state -> Logic.term list) ->
  Prover_tree.loop_clause list ->
  head:State.symbolic_state ->
  loop_measure option

val require_measure :
  State.symbolic_state -> Obligation.location -> loop:string -> is_measured:bool -> unit

val check_loop_measure : State.symbolic_state -> Obligation.location -> loop_measure option -> unit
