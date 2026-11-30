type lambda_cost_record = {
  captures : Core.local list;
  assumes_recursive_costs : bool;
  bounds : (Language.Metric.t * Logic.term) list;
}

type lambda_costs = lambda_cost_record Tables.Term_table.t

val create_lambda_costs : unit -> lambda_costs

val note_lambda_cost :
  lambda_costs ->
  Logic.term ->
  captures:Core.local list ->
  assumes_recursive_costs:bool ->
  bounds:(Language.Metric.t * Logic.term) list ->
  unit

val find_lambda_cost : lambda_costs -> Logic.term -> Language.Metric.t -> Logic.term option

type call_amount = {
  call : Catalog.Prover.quoted;
  callee : Path.t;
  states_cost : bool;
  counts_potential : bool;
  counter : Costs.counter;
  amount : Logic.term;
}

type cost_tracker = {
  blocked_holders : string list;
  call_targets : (Logic.term * Core.local) list;
  bounded_counters : Costs.counter list;
  mutable call_amounts : call_amount list;
  recursive_costs_assumed : int ref;
}

type access_region = Single of Logic.term | Slice of { start : Logic.term; stop : Logic.term }

type callback_context = {
  cb_source : Env.source;
  cb_substitution : Types.substitution;
  cb_locals : Logic.term Locals.t;
  cb_types : Types.ty Locals.t;
}

type callable_knowledge =
  | Lambda_body of {
      body : int;
      captures : (Core.local * Types.ty * Logic.term * bool) list;
      type_ : Types.ty;
    }
  | Named_function of { path : Path.t; instantiation : Types.instantiation; type_ : Types.ty }
  | Callback_parameter of {
      name : string;
      type_ : Types.ty;
      contract : Mir.callback;
      inherited : callback_context option;
    }
  | Unknown_callable

type passed_arg = {
  position : int;
  mode : Language.Mode.t;
  place : Mir.place option;
  type_ : Types.ty;
  declared_type : Types.ty;
  term : Logic.term;
}

type lend_target =
  | Storage_element of {
      storage_place : Mir.place;
      storage_type : Types.ty;
      element_type : Types.ty;
      index : Logic.term;
      origin : Core.origin;
      location : Obligation.location;
    }
  | Contract_call of {
      origin : Core.origin;
      location : Obligation.location;
      callee : Callee.t;
      definition : Callee.definition;
      contract : Contracts.contract;
      passed_args : passed_arg list;
      lent_term : Logic.term;
      part_type : Types.ty;
      declared_part_type : Types.ty;
      is_recursive : bool;
    }

and active_lend = { part_key : Locals.local; part_type : Types.ty; target : lend_target }

and element_access = {
  node : Core.id;
  region : access_region;
  guard : Logic.term;
  origin : Core.origin;
}

and cost_state = {
  spent : (Costs.counter * Logic.term) list;
  conditional_counters : Costs.counter list;
}

and spec_mode = {
  in_axiom : bool;
  result : Logic.term option;
  final_result : Logic.term option;
  binders : (Logic.symbol * Logic.sort * Logic.term) list;
  holds_when : Types.condition;
  evaluating_requires : Path.t list;
  limiting : Logic.symbol list;
  expected_sort : Logic.sort;
}

and termination_hooks = {
  check_call :
    t ->
    origin:Core.origin ->
    ?fallback_origin:Core.origin ->
    Callee.t ->
    (int * Logic.term) list ->
    unit;
}

and return_exit = { state : t; value : Logic.term option; origin : Core.origin }

and yield_exit = {
  state : t;
  mode : Language.Mode.t;
  value : Logic.term;
  yielded : Mir.yielded;
  origin : Core.origin;
}

and cancel_exit = {
  state : t;
  winner : Mir.local;
  number : int;
  returned_key : Locals.local option;
}

and exits = {
  returns : return_exit list;
  yields : yield_exit list;
  breaks : t list;
  continues : t list;
  cancels : cancel_exit list;
}

and outcome = { fallthrough : t option; exits : exits }
and block_outcome = { value : (t * Logic.term) option; exits : exits }

and lower_hooks = {
  statements : t -> Mir.statement list -> outcome;
  block : t -> Mir.block -> block_outcome;
  eval_formula : t -> emit_checks:bool -> ?in_axiom:bool -> Mir.formula -> Logic.term;
  check_escaping_callback : t -> Logic.term -> unit;
}

and t = {
  sink : Obligations.sink;
  env : Env.t;
  hooks : lower_hooks;
  lambda_costs : lambda_costs;
  source : Env.source;
  substitution : Types.substitution;
  infos : Mir.local_info array;
  lambdas : Mir.body array;
  is_ghost : bool;
  spec : spec_mode option;
  bound_vars : Logic.symbol list;
  charges : cost_tracker option;
  termination : termination_hooks option;
  provided_mut : Mir.place list;
  condition : Logic.term;
  locals : Logic.term Locals.t;
  types : Types.ty Locals.t;
  old_locals : Logic.term Locals.t;
  aliases : (Logic.term * Mir.place) list Locals.t;
  changed_in_place : Mir.local list;
  valid_terms : (Types.ty * Logic.term) list;
  visited : Logic.term option;
  active_lends : active_lend list;
  element_accesses : element_access list;
  callables : (Logic.term * callable_knowledge) list;
  local_callables : callable_knowledge Locals.t;
  costs : cost_state;
  provided_blocks : Mir.provided list list;
}

val create :
  sink:Obligations.sink ->
  hooks:lower_hooks ->
  lambda_costs:lambda_costs ->
  source:Env.source ->
  substitution:Types.substitution ->
  ?infos:Mir.local_info array ->
  ?lambdas:Mir.body array ->
  ?is_ghost:bool ->
  ?spec:spec_mode ->
  ?charges:cost_tracker ->
  ?termination:termination_hooks ->
  unit ->
  t

val symbols : t -> Symbols.t
val is_spec : t -> bool
val is_in_axiom : t -> bool
val assume : t -> Logic.term -> unit
val assumes : t -> Logic.term list -> unit
val assume_raw : t -> Logic.term -> unit
val assert_ : t -> Check.t -> unit
val asserts : t -> Check.t list -> unit
val note : t -> Check.note -> unit
val notes : t -> Check.note list -> unit
val emit_evaluated : t -> Check.evaluated -> unit
val scoped : t -> (t -> 'a) -> 'a
val scoped_under : t -> (t -> 'a) -> 'a
val collect : t -> ?assume_asserts:bool -> (t -> 'a) -> Logic.term list * Check.t list * 'a
val evaluate_silently : t -> (t -> 'a) -> 'a

val decide_clause_condition :
  t -> substitution:Types.substitution -> Types.condition -> Types.condition option

val mark : t -> Obligations.mark
val facts_since : t -> Obligations.mark -> Logic.term list
val restrict : t -> Logic.term -> t
val merge : ?merged_condition:Logic.term -> condition:Logic.term -> t -> t -> t
val join : t list -> t option
val havoc_parts : t -> (Locals.local * string list) list -> t
val lower_statements : t -> Mir.statement list -> outcome
val lower_block : t -> Mir.block -> block_outcome
val eval_formula : t -> emit_checks:bool -> ?in_axiom:bool -> Mir.formula -> Logic.term

val in_spec :
  ?source:Env.source ->
  ?substitution:Types.substitution ->
  ?result:Logic.term ->
  ?final_result:Logic.term ->
  ?holds_when:Types.condition ->
  t ->
  t

val eval_theory_formula :
  t ->
  source:Env.source ->
  substitution:Types.substitution ->
  self:(Types.ty * Logic.term) option ->
  locals:(Locals.local * Types.ty * Logic.term) list ->
  result:Logic.term option ->
  binders:(Logic.symbol * Logic.sort * Logic.term) list ->
  Mir.formula ->
  Logic.term * Logic.term list

val enter_isolated_body :
  ?env:Env.t ->
  ?source:Env.source ->
  ?substitution:Types.substitution ->
  ?lambdas:Mir.body array ->
  ?bound_vars:Logic.symbol list ->
  ?spec:spec_mode ->
  ?charges:cost_tracker ->
  ?termination:termination_hooks ->
  ?callables:(Logic.term * callable_knowledge) list ->
  infos:Mir.local_info array ->
  is_ghost:bool ->
  t ->
  t

val enter_ghost_block :
  ?termination:termination_hooks -> infos:Mir.local_info array -> lambdas:Mir.body array -> t -> t

val enter_pure : t -> t
val enter_capabilities : t -> Types.capability_set -> t
val with_spec_sort : t -> Logic.sort -> t
val with_visited : t -> Logic.term option -> t
val init_costs : t -> (Costs.counter * Types.condition) list -> t
val spend : t -> (Costs.counter -> Logic.term) -> t
val lookup_spent : t -> Costs.counter -> Logic.term
val set_spent : t -> (Costs.counter * Logic.term) list -> t
val is_conditional_counter : t -> Costs.counter -> bool
val push_provided : t -> Mir.provided list -> t
val bind : t -> Locals.local -> Types.ty -> Logic.term -> t
val add_lend : t -> active_lend -> t
val pop_lends_for_locals : t -> Locals.local list -> active_lend list * t
val pop_all_lends : t -> active_lend list * t
val record_callable : t -> Logic.term -> callable_knowledge -> t
val find_callable : t -> Logic.term -> callable_knowledge option
val record_local_callable : t -> Locals.local -> callable_knowledge -> t
val find_local_callable : t -> Locals.local -> callable_knowledge option
val find_callable_for_place : t -> Mir.place option -> Logic.term -> callable_knowledge option
val snapshot_old : t -> t
val mark_changed : t -> Mir.local -> t
val is_changed : t -> Mir.local -> bool
val note_valid : t -> Types.ty -> Logic.term -> t
val is_known_valid : t -> Types.ty -> Logic.term -> bool
val remove_locals : t -> Locals.local list -> t
val strip_mir_locals : t -> t

val note_element_access :
  t -> node:Core.id -> origin:Core.origin -> ?guard:Logic.term -> access_region -> t

val bind_clauses :
  t ->
  Contracts.clauses ->
  substitution:Types.substitution ->
  entries:(int * Logic.term) list ->
  exits:(int * Logic.term) list ->
  result:Logic.term option ->
  ?final_result:Logic.term ->
  ?binders:(Logic.symbol * Logic.sort * Logic.term) list ->
  ?evaluating_requires:Path.t list ->
  ?limiting:Logic.symbol list ->
  unit ->
  t

val empty_spec_mode : Logic.sort -> spec_mode
val holds_where_lent : Mir.formula -> bool
val holds_at_lend_end : Mir.formula -> bool
val empty_exits : exits
val terminated : outcome
val empty_block_outcome : block_outcome
val continue_with : t -> outcome
val has_exits : exits -> bool
val append_exits : exits -> exits -> exits
val map_exit_states : (t -> t) -> exits -> exits
val merge_return_values : return_exit list -> Logic.term option
