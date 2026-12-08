type t

val create :
  ?is_specification:bool -> entry_locals:Core.local list -> ?takes_free_locals:bool -> unit -> t

val make_lambda_builder : t -> t
val is_specification : t -> bool
val entry_locals : t -> Core.local list
val allocate_local : t -> Mir.local_kind -> Types.ty -> Core.origin -> Mir.local
val lookup_local_info : t -> Mir.local -> Mir.local_info
val allocate_temporary : t -> Types.ty -> Core.origin -> Mir.local
val add_temporary : t -> Mir.local -> unit
val add_lent_part : t -> Mir.local -> unit
val note_may_alias : t -> Mir.local -> unit
val note_bound_from_a_local : t -> Mir.local -> unit
val make_local_place : Mir.local -> Mir.place
val find_source : t -> Core.local -> Mir.local option
val add_source : t -> Core.local -> Mir.local -> unit
val remove_source : t -> Core.local -> unit
val obtain_free_source : t -> Core.local -> type_:Types.ty -> origin:Core.origin -> Mir.local

val bind_source :
  ?is_var:bool -> t -> Core.local -> Language.Mode.t -> Types.ty -> Core.origin -> Mir.local

val bind_guard_view : t -> Core.local -> Types.ty -> Core.origin -> Mir.local
val register_binding : t -> Mir.local -> unit
val note_bound_to_place : t -> Mir.local -> unit
val allocate_place_temporary : t -> node:Core.id -> Types.ty -> Core.origin -> Mir.local
val extend_operand : t -> node:Core.id -> Mir.operand -> Types.ty -> Core.origin -> Mir.operand
val free_locals : t -> Mir.local list
val emit : t -> Mir.statement_kind -> Core.origin -> unit
val assign : t -> Mir.place -> Mir.rvalue -> Core.origin -> unit
val hold_in_temporary : t -> Types.ty -> Core.origin -> (Mir.place -> unit) -> Mir.operand option
val hold : t -> Types.ty -> Core.origin -> Mir.rvalue -> Mir.operand option
val hold_choice : t -> Types.ty -> Core.origin -> Mir.choice -> Mir.operand option
val hold_operand : t -> Mir.operand -> Types.ty -> Core.origin -> Mir.operand
val borrow_place : t -> Mir.place -> Mir.place
val jump : t -> Mir.jump -> Core.origin -> unit
val reaches : t -> bool
val mark_unreachable : t -> unit
val build_block : t -> (unit -> Mir.operand option) -> Mir.block

type suspended

val suspend_block : t -> suspended
val resume_block : t -> suspended -> Mir.statement list
val emitted : t -> Mir.statement list
val start_loan : t -> Mir.operand -> Language.Mode.t -> Mir.loan_duration -> Core.origin -> int
val end_loans : t -> int list -> Core.origin -> unit

type scope

val make_block_scope : unit -> scope
val run_in_scope : t -> Core.origin -> (unit -> 'a) -> 'a
val run_in_statement : t -> Core.origin -> (unit -> 'a) -> 'a
val run_in_value_scope : t -> Core.origin -> (unit -> Mir.operand option) -> Mir.operand option
val run_in_condition : t -> scope -> (unit -> 'a) -> 'a
val run_in_scrutinee_frame : t -> (unit -> 'a) -> 'a * scope
val make_arm_scope : scrutinee:scope -> scope
val remove_binding : scope -> Mir.local -> unit
val run_in_guarded_block : t -> scope -> Core.origin -> (unit -> 'a) -> 'a
val end_scope : t -> scope -> Core.origin -> unit
val list_scope_ends : scope -> Core.origin -> Mir.statement list
val list_unmatched_ends : scope -> scrutinee:scope -> Core.origin -> Mir.statement list
val run_in_old : t -> (unit -> 'a) -> 'a
val reads_entry : t -> Core.local -> bool
val run_binding_to_statement : t -> (unit -> 'a) -> 'a
val run_extending_to_binding_scope : t -> Core.id list -> (unit -> 'a) -> 'a
val run_extending_to_current_scope : t -> Core.id list -> (unit -> 'a) -> 'a
val run_deferring : t -> (unit -> 'a) -> 'a * Mir.local list
val with_compound_target : t -> Mir.place -> (unit -> 'a) -> 'a
val compound_target : t -> Mir.place option
val run_in_loop : t -> (unit -> unit) -> bool
val run_in_task : t -> Mir.task -> (unit -> 'a) -> 'a
val start_group : t -> Core.id -> Core.origin -> unit
val resume_group : t -> Core.id -> Core.origin -> unit
val return_ : t -> Mir.operand option -> Core.origin -> unit
val break_ : t -> Core.origin -> unit
val continue_ : t -> Core.origin -> unit
val add_lambda : t -> Mir.body -> int
val lambdas : t -> Mir.body array

val finish :
  ?captures:Mir.local list ->
  ?is_functional:bool ->
  ?value_type:Types.ty ->
  ?modifies:Types.modified list ->
  ?views:Types.viewed list ->
  t ->
  parameters:Mir.local list ->
  Mir.body

val build_formula :
  t ->
  origin:Core.origin ->
  type_:Types.ty ->
  (unit -> Mir.local list * Mir.operand option) ->
  Mir.formula

val unit_value : Mir.operand
