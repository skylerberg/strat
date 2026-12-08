type t

val create : is_hidden:(Types.ty -> bool) -> t
val is_hidden : t -> Types.ty -> bool
val mentions_hidden_field : t -> Logic.term -> bool
val read_private_state : t -> 'state Private_state.key -> 'state
val make_variable : ?numbers:int list -> string -> 'a Logic.Symbol.t
val declare : t -> Logic.declaration -> unit
val find_argument_sorts : t -> Logic.symbol -> Logic.sort list option
val is_defined : t -> Logic.symbol -> bool
val assume : t -> under:Logic.term -> Logic.term -> unit

type reason =
  | Defines of Logic.term
  | Specifies of Logic.term
  | Lemma
  | Proven_by of Path.t
  | Hypothesis
  | Generalizes_an_execution

val add_theorem : t -> because:reason -> Logic.term -> unit
val define : t -> Logic.term -> Logic.term -> unit
val find_definition : t -> Logic.term -> Logic.term option

type mark

val mark : t -> mark
val list_facts_since : t -> mark -> Logic.term list
val list_declarations_since : t -> mark -> Logic.declaration list
val is_made_between : t -> mark -> mark -> Logic.symbol -> bool option
val mentions_fresh_since : t -> mark -> Logic.term -> bool
val note_path_parent : t -> child:Logic.term -> parent:Logic.term -> unit
val encloses : t -> Logic.term -> inner:Logic.term -> bool
val find_common_parent : t -> Logic.term list -> Logic.term
val holds : t -> under:Logic.term -> Logic.term -> bool
val run_once : t -> Tables.stated -> (unit -> unit) -> unit
val run_in_scope : t -> Logic.symbol list -> (unit -> 'a) -> 'a * Logic.term list
val add_scoped_fact : t -> bound:Logic.symbol list -> Logic.term -> unit
val list_scope_facts : t -> Logic.symbol list -> Logic.term list
val run_under_binder : t -> Logic.symbol -> (unit -> 'a) -> 'a * (Logic.term -> Logic.term)
val note_written_quantifier : t -> Logic.term -> unit
val add_quantifier_facts : t -> binders:Logic.symbol list -> Logic.term -> Logic.term
val take_fresh_number : t -> int
val make_fresh_name : t -> string -> 'a Logic.Symbol.t
val make_ordered_fresh_name : t -> string -> 'a Logic.Symbol.t

val make_obligation :
  t ->
  find_signature:(Logic.symbol -> (Logic.sort list * Logic.sort) option) ->
  list_axioms:(Logic.symbol -> Logic.term list) ->
  list_constructors:(Types.ty -> (Logic.symbol * (Logic.symbol * Logic.sort) list) list option) ->
  condition:Logic.term ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  Logic.term ->
  Obligation.t

val note_run : t -> Logic.symbol -> Catalog.Codegen.evaluated -> Obligation.run -> unit
val add_obligation : t -> Obligation.t -> unit
val note_withheld : t -> Logic.symbol -> Path.t -> unit
val list_obligations : t -> Obligation.t list
val add_hole : t -> Names.key * Obligation.location -> unit
val list_holes : t -> (Names.key * Obligation.location) list
