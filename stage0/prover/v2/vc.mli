type check = {
  obligation : Catalog.Prover.obligation;
  location : Obligation.location;
  cited : (Resolve.Names.key * Core.origin) option;
  holds_when : Types.condition;
  goal : Logic.term;
  is_proven_by_evaluation : bool;
  is_bit_vector : bool;
}

type arm = { guard : Logic.term; body : block }

and stmt =
  | Assume of Logic.term
  | Guard of Logic.term
  | Assert of check
  | Branch of arm list
  | Scope of block
  | Hole of Resolve.Names.key * Obligation.location

and block = stmt list

type evaluated = { term : Logic.term; assumptions : Logic.term list; checks : check list }

val pure : Logic.term -> evaluated
val of_evaluated : evaluated -> block
val flatten_to_evaluated : block -> Logic.term -> evaluated

val make_check :
  ?cited:Resolve.Names.key * Core.origin ->
  ?holds_when:Types.condition ->
  ?is_proven_by_evaluation:bool ->
  ?is_bit_vector:bool ->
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
val hole : Resolve.Names.key -> Obligation.location -> block
val has_hole : block -> bool
val has_unreachable : block -> bool
val keep_only_bit_vector_checks : cited_key:Resolve.Names.key -> block -> block
val collect_assumptions : block -> Logic.term list
