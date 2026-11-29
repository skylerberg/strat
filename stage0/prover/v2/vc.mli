type check = {
  obligation : Catalog.Prover.obligation;
  location : Obligation.location;
  cited : (Resolve.Names.key * Core.origin) option;
  fixes : Catalog.Prover.fix list;
  holds_when : Types.condition;
  goal : Logic.term;
  is_proven_by_evaluation : bool;
  is_bit_vector : bool;
  is_panic_gated : bool;
  can_be_required : bool;
  allow_fixes : bool;
}

type arm = { guard : Logic.term; body : block }

and stmt =
  | Assume of Logic.term
  | Guard of Logic.term
  | Assert of check
  | Branch of arm list
  | Scope of block

and block = stmt list

val make_check :
  ?cited:Resolve.Names.key * Core.origin ->
  ?fixes:Catalog.Prover.fix list ->
  ?holds_when:Types.condition ->
  ?is_proven_by_evaluation:bool ->
  ?is_bit_vector:bool ->
  ?is_panic_gated:bool ->
  ?can_be_required:bool ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  Logic.term ->
  check

val assume : Logic.term -> block
val assume_all : Logic.term list -> block
val guard : Logic.term -> block
val assert_check : check -> block
val assert_all : check list -> block
val scope : block -> block
val branch : arm list -> block
val suppress_fixes : block -> block
val keep_only_bit_vector_checks : cited_key:Resolve.Names.key -> block -> block
val collect_assumptions : block -> Logic.term list
