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

and t = {
  vc : Vc.builder;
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
  costs : cost_state;
  provided_blocks : Mir.provided list list;
}

val create : Vc.builder -> t
val empty : unit -> t
val assume : t -> Logic.term -> unit
val assumes : t -> Logic.term list -> unit
val assume_raw : t -> Logic.term -> unit
val assert_ : t -> Vc.check -> unit
val asserts : t -> Vc.check list -> unit
val note : t -> Vc.note -> unit
val notes : t -> Vc.note list -> unit
val emit_evaluated : t -> Vc.evaluated -> unit
val emit_block : t -> Vc.block -> unit
val mark : t -> Vc.mark
val facts_since : t -> Vc.mark -> Logic.term list
val capture : t -> (t -> 'a) -> Vc.block * 'a
val scoped : t -> (t -> 'a) -> 'a
val restrict : ?symbols:Symbols.t -> t -> Logic.term -> t
val join_stores : ?symbols:Symbols.t -> t list -> t option
val init_costs : t -> (Costs.counter * Types.condition) list -> t
val spend : t -> (Costs.counter -> Logic.term) -> t
val lookup_spent : t -> Costs.counter -> Logic.term
val set_spent : t -> (Costs.counter * Logic.term) list -> t
val is_conditional_counter : t -> Costs.counter -> bool
val push_provided : t -> Mir.provided list -> t
val bind : t -> Locals.local -> Types.ty -> Logic.term -> t
val with_visited : t -> Logic.term option -> t
val add_lend : t -> active_lend -> t
val pop_lends_for_locals : t -> Locals.local list -> active_lend list * t
val pop_all_lends : t -> active_lend list * t
val record_element_access : t -> element_access -> t
val record_callable : t -> Logic.term -> callable_knowledge -> t
val find_callable : t -> Logic.term -> callable_knowledge option
val snapshot_old : t -> t
val mark_changed : t -> Mir.local -> t
val is_changed : t -> Mir.local -> bool
val note_valid : t -> Types.ty -> Logic.term -> t
val is_known_valid : t -> Types.ty -> Logic.term -> bool
val remove_locals : t -> Locals.local list -> t

val merge :
  ?symbols:Symbols.t -> ?merged_condition:Logic.term -> condition:Logic.term -> t -> t -> t

val havoc_parts : Env.t -> Symbols.t -> t -> (Locals.local * string list) list -> t
val strip_mir_locals : t -> t

val to_spec_context :
  Spec.runner ->
  source:Env.source ->
  substitution:Types.substitution ->
  ?result:Logic.term ->
  ?final_result:Logic.term ->
  ?holds_when:Types.condition ->
  t ->
  Spec.context
