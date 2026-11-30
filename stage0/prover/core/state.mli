type source = { key : Names.key; definition : Path.t }

type clauses = {
  callee : source;
  parameters : Mir.parameter list;
  conditional_uses : Mir.conditional_use list;
  requires : Mir.requirement list;
  ensures : Mir.formula list;
  decreases : Mir.formula list;
  costs : Mir.cost list;
  callbacks : (int * Mir.callback) list;
  inherited : bool;
  bindings : Types.substitution;
}

type contract = {
  callee_clauses : clauses;
  trait_clauses : clauses option;
  restated_clauses : clauses list;
  is_logic_function : bool;
  result_kind : [ `Returns | `Lends ];
}

type ruled_out = { capability : Types.capability; condition : Catalog.Prover.quoted list }
type kept = Every_capability | Capabilities of Types.capability list
type obligation_policy = { keeps : kept; ruled_out : ruled_out option }

type environment = {
  lookups : Lookups.t;
  current : Path.t;
  node : Path.t;
  home : Names.key;
  condition : Types.condition;
  bounds : Interface.Impls.bounds;
  disjoint : (Mir.node list * Mir.node list) list;
  inherits_precondition : bool;
  ranking : bool;
  terminates : bool;
  measures : Mir.formula list;
  termination : Size_change.verdict Lazy.t;
  blocked_holders : string list;
  proven_laws : (Types.trait_reference * Types.ty) option;
  inductive_heads : Path.t list;
  policy : obligation_policy;
  memos : Private_state.t;
  read_formula : frame -> Mir.formula -> arguments:Logic.term list -> frame * Logic.term;
  run_body : frame -> lambdas:Mir.body array -> Mir.body -> body_exits;
}

and known_function =
  | Named of {
      path : Path.t;
      contract : contract;
      substitution_of : clauses -> Types.substitution;
      type_arguments : Types.argument list;
      group_member : Path.t option;
      may_abort : bool;
    }
  | Own of { name : string; callback : Mir.callback; inherited : frame option }

and frame = private {
  environment : environment;
  query : Query.t;
  source : source;
  locals : Logic.term Locals.t;
  types : Types.ty Locals.t;
  old_locals : Logic.term Locals.t;
  result : Logic.term option;
  condition : Logic.term;
  makes_obligations : bool;
  is_ghost : bool;
  bound : Logic.symbol list;
  binders : (Logic.symbol * Logic.sort * Logic.term) list;
  substitution : Types.substitution;
  visited : Logic.term option;
  final_result : Logic.term option;
  spent : (Costs.counter * Logic.term) list;
  conditional_counters : Costs.counter list;
  aliases : (Logic.term * Mir.place) list Locals.t;
  lends : (Logic.term * (frame -> Logic.term -> frame)) list Locals.t;
  callbacks : (Logic.term * (Types.function_type * known_function)) list;
  available : Types.capability_set;
  provided : Mir.provided list list;
  validating : Types.ty list;
  instantiating : (Path.t * int) list;
  callees_whose_requires_are_read : Path.t list;
  obligation_condition : Types.condition;
  is_reading_callback : bool;
  terminates : bool;
  lent_part_type : Types.ty option;
  definition_entry : definition_entry option;
}

and definition_entry = {
  entry_measures : Logic.term list;
  entry_ranks : ranked_value list;
  induction_bound : Logic.term option;
}

and ranked_value = { position : int; type_ : Types.ty; value : Logic.term }
and function_exit = { frame : frame; returned : Logic.term option; return_origin : Source.origin }
and lent_part = { lent_frame : frame; lent_origin : Source.origin }
and body_exits = { returns : function_exit list; lends : lent_part list }

type changed_part = {
  root : Locals.local;
  root_description : Catalog.Prover.value;
  declared_root_type : Types.ty;
  fields : string list;
}

type passed_place = {
  read : frame -> Logic.term;
  write : frame -> Logic.term -> frame * (frame -> unit);
}

type passed = {
  position : int;
  mode : Language.Mode.t;
  origin : Source.origin option;
  passed_place : passed_place option;
  type_ : Types.ty;
  declared_type : Types.ty;
  term : Logic.term;
}

type lambda_code = { code : Mir.body; lambdas : Mir.body array }

type call_argument =
  | Value_argument of passed
  | Lambda_argument of {
      position : int;
      mode : Language.Mode.t;
      site : Invocation.site;
      lambda : lambda_code;
    }

val make_empty_frame :
  ?substitution:Types.substitution ->
  ?is_ghost:bool ->
  ?available:Types.capability_set ->
  environment ->
  Query.t ->
  source ->
  frame

val enter_top_level : ?bound:Logic.symbol list -> frame -> frame

val make_clause_frame :
  ?locals:Logic.term Locals.t ->
  ?types:Types.ty Locals.t ->
  ?old_locals:Logic.term Locals.t ->
  ?result:Logic.term option ->
  ?substitution:Types.substitution ->
  ?callbacks:(Logic.term * (Types.function_type * known_function)) list ->
  frame ->
  source ->
  frame

val in_caller_context : from:frame -> frame -> frame

val enter_body :
  ?remove_temporaries:bool ->
  ?is_ghost:bool ->
  ?available:Types.capability_set ->
  ?terminates:bool ->
  frame ->
  frame

val restrict : frame -> Logic.term -> frame
val restrict_unless_proven : frame -> Logic.term -> frame
val collapse_unchanged_condition : outer:frame -> entered:frame -> frame -> frame
val without_obligations : frame -> frame
val run_without_obligations : frame -> (frame -> frame option) -> frame option
val with_bound : frame -> Logic.symbol list -> frame
val under_binder : frame -> Logic.symbol -> Logic.sort -> Logic.term -> frame
val filter_binders : frame -> (Logic.symbol * Logic.sort * Logic.term -> bool) -> frame
val outside_binders : ?clear_binders:bool -> frame -> frame
val bind : frame -> Locals.key -> Types.ty -> Logic.term -> frame
val update_local : frame -> Locals.key -> Logic.term -> frame
val snapshot_entry : frame -> frame
val at_entry : frame -> frame
val with_result : frame -> Logic.term option -> frame
val with_final_result : frame -> Logic.term -> frame
val with_visited : frame -> Logic.term option -> frame
val leave_loop_scope : outer:frame -> frame list -> (frame list -> frame option) -> frame option
val bind_alias : frame -> Locals.key -> Types.ty -> Mir.place -> frame
val bind_lend : frame -> Locals.key -> (frame -> Logic.term -> frame) -> frame
val drop_locals : frame -> Locals.key list -> frame
val bind_callback : frame -> Logic.term -> Types.function_type -> known_function -> frame

val set_costs :
  ?conditional_counters:Costs.counter list -> frame -> (Costs.counter * Logic.term) list -> frame

val stop_counting : frame -> frame
val copy_costs : from:frame -> frame -> frame
val run_providing : frame -> Mir.provided list -> (pop:(frame -> frame) -> frame -> 'a) -> 'a

val run_as_specification :
  ?is_ghost:bool -> ?holds_when:Types.condition -> frame -> (frame -> frame * 'a) -> frame * 'a

val reading_callback : frame -> (frame -> 'a) -> 'a
val run_reading_callback : frame -> (frame -> frame * 'a) -> frame * 'a
val guard_validating : frame -> Types.ty -> frame
val guard_instantiation : frame -> Path.t -> int -> frame
val guard_requires : frame -> Path.t -> frame
val with_definition_entry : frame -> definition_entry -> frame
val with_lent_part_type : frame -> Types.ty -> frame

val join_frame :
  frame ->
  condition:Logic.term ->
  locals:Logic.term Locals.t ->
  types:Types.ty Locals.t ->
  aliases:(Logic.term * Mir.place) list Locals.t ->
  lends:(Logic.term * (frame -> Logic.term -> frame)) list Locals.t ->
  spent:(Costs.counter * Logic.term) list ->
  result:Logic.term option ->
  final_result:Logic.term option ->
  frame
