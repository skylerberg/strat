type measure_kind =
  | Explicit of Mir.formula list * Logic.term list
  | Compared of Mir.compared * Logic.term
  | Terminating
  | Unmeasured

type leave_mode =
  | Uncounted
  | Counted of { total_count : Logic.term; head_count : Logic.term; loop_facts : Logic.term list }

type 'extra started_loop = {
  loop_costs_opt : (Charges.tracker * Loop_costs.t) option;
  preserved : (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list;
  head_store : Store.t;
  head_clause_store : Store.t;
  iterations : Logic.term option;
  loop_mark : Vc.mark;
  extra : 'extra;
}

val allows_run_forever : Places.context -> bool

val extract_clauses :
  Places.context -> Store.t -> Mir.loop -> Mir.formula list * Mir.formula list option

val assert_invariants :
  Places.context -> Store.t -> Catalog.Prover.moment -> Mir.formula list -> unit

val eval_measures : Places.context -> Store.t -> Mir.formula list -> Logic.term list

val compute_measure_bounds :
  lower_statements:(Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  Places.context ->
  head_store:Store.t ->
  entry_store:Store.t ->
  iterations:Logic.term option ->
  measure_kind ->
  Logic.term list

val check_termination_step :
  lower_statements:(Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  Places.context ->
  loop_location:Obligation.location ->
  allows_forever:bool ->
  advance_for_decreases:(Store.t -> Logic.term * Store.t) ->
  measure_kind ->
  Store.t ->
  unit

val make_prefix_equal_axiom :
  string ->
  ?guard:Logic.term ->
  trigger:Logic.term ->
  Types.ty ->
  Logic.term ->
  Logic.term ->
  (Logic.term -> Logic.term) ->
  Logic.term

val lift_bound_assumptions :
  Logic.symbol -> in_bounds:Logic.term -> nonempty:Logic.term -> Logic.term list -> Logic.term list

val start_loop :
  ?holds_parts:(Locals.local * string list) list ->
  Places.context ->
  cost_store:Store.t ->
  entry_store:Store.t ->
  loop:Mir.loop ->
  invariants:Mir.formula list ->
  modified_parts:(Locals.local * string list) list ->
  prepare_head:
    (Store.t ->
    (Charges.tracker * Loop_costs.t) option ->
    Store.t * Store.t * Logic.term option * 'extra) ->
  'extra started_loop

val run_iteration_body :
  lower_statements:(Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  Places.context ->
  Store.t ->
  ?bindings:Mir.statement list ->
  prepare:(Store.t -> 'prepared * (Store.t -> unit)) ->
  Mir.statement list ->
  Places.outcome * 'prepared option

val finish_loop :
  ?failed_exits:Places.exits ->
  Places.context ->
  loop:Mir.loop ->
  'extra started_loop ->
  iteration_bounds:Logic.term list ->
  leave_mode:leave_mode ->
  iter_condition:Logic.term ->
  body_out:Places.outcome ->
  normal_exit:Store.t option ->
  advance_for_cost:(Store.t -> Store.t) ->
  restore_visited:(Store.t -> Store.t) ->
  Places.outcome

val lower_while :
  lower_statements:(Places.context -> Store.t -> Mir.statement list -> Places.outcome) ->
  lower_block:(Places.context -> Store.t -> Mir.block -> Places.block_outcome) ->
  Places.context ->
  Store.t ->
  loop:Mir.loop ->
  condition:Mir.block ->
  body:Mir.block ->
  failed:Mir.statement list ->
  compared:Mir.compared option ->
  Places.outcome
