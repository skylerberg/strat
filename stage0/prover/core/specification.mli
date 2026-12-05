type clause = Catalog.Prover.quoted * Logic.term

type t = {
  list_requires : Logic.term list -> clause list;
  list_ensures :
    entries:Logic.term list -> exits:Logic.term list -> result:Logic.term -> clause list;
  has_ensures : bool;
}

val assume_requires : State.symbolic_state -> t -> Logic.term list -> State.symbolic_state

val oblige_requires :
  State.symbolic_state ->
  Obligation.location ->
  t ->
  Logic.term list ->
  describe:(Catalog.Prover.quoted -> Catalog.Prover.obligation) ->
  Logic.term

val assume_ensures :
  State.symbolic_state ->
  t ->
  entries:Logic.term list ->
  exits:Logic.term list ->
  result:Logic.term ->
  unit

val refine :
  State.symbolic_state ->
  Obligation.location ->
  by:((State.symbolic_state -> t) * (Catalog.Prover.quoted -> Catalog.Prover.obligation)) option ->
  t ->
  Logic.term list ->
  havoc:(unit -> Logic.term list * Logic.term) ->
  describe_ensures:(Catalog.Prover.quoted -> Catalog.Prover.obligation) ->
  unit
