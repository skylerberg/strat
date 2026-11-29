type t = {
  locals : Logic.term Locals.t;
  types : Types.ty Locals.t;
  old_locals : Logic.term Locals.t;
  self : Logic.term option;
  old_self : Logic.term option;
  self_type : Types.ty option;
  aliases : (Logic.term * Mir.place) list Locals.t;
  changed_in_place : Mir.local list;
  valid_terms : (Types.ty * Logic.term) list;
  visited : Logic.term option;
}

val empty : t
val bind : t -> Locals.local -> Types.ty -> Logic.term -> t
val bind_self : t -> Types.ty -> Logic.term -> t
val with_visited : t -> Logic.term option -> t
val snapshot_old : t -> t
val mark_changed : t -> Mir.local -> t
val is_changed : t -> Mir.local -> bool
val note_valid : t -> Types.ty -> Logic.term -> t
val is_known_valid : t -> Types.ty -> Logic.term -> bool
val remove_locals : t -> Locals.local list -> t
val merge : condition:Logic.term -> t -> t -> t
val havoc_locals : Theory.t -> is_update_step:bool -> t -> Locals.local list -> Vc.block * t

val to_spec_context :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  ?result:Logic.term ->
  ?holds_when:Types.condition ->
  t ->
  Spec.context
