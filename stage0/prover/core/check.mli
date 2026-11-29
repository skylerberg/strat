type t = {
  obligation : Catalog.Prover.obligation;
  location : Obligation.location;
  cited : (Resolve.Names.key * Core.origin) option;
  holds_when : Types.condition;
  guarded_by : Types.capability option;
  goal : Logic.term;
  assumed : Logic.term list;
  is_proven_by_evaluation : bool;
  is_bit_vector : bool;
  isolated : Logic.term list option;
  cost_comparison : (Logic.term * Logic.term) option;
}

type note =
  | Hole of Resolve.Names.key * Obligation.location
  | Undecided of Types.condition
  | Withheld of Logic.symbol * Path.t
  | Register_contract of {
      definition : Callee.definition;
      contract : Contracts.contract;
      function_symbol : Logic.symbol;
      can_call_symbol : Logic.symbol;
    }
  | Register_laws of { trait : Types.trait_reference; for_type : Types.ty }
  | Register_constant of {
      symbol : Logic.symbol;
      path : Path.t;
      substitution : Types.substitution;
      try_inline : bool;
    }
  | Register_sequence_elements of Types.ty
  | Quantifier_facts of Logic.term * Logic.term list

type evaluated = {
  term : Logic.term;
  assumptions : Logic.term list;
  checks : t list;
  notes : note list;
}

val pure : Logic.term -> evaluated

val make_evaluated :
  ?assumptions:Logic.term list -> ?checks:t list -> ?notes:note list -> Logic.term -> evaluated

val make :
  ?cited:Resolve.Names.key * Core.origin ->
  ?holds_when:Types.condition ->
  ?guarded_by:Types.capability ->
  ?assumed:Logic.term list ->
  ?is_proven_by_evaluation:bool ->
  ?is_bit_vector:bool ->
  ?isolated:Logic.term list ->
  ?cost_comparison:Logic.term * Logic.term ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  Logic.term ->
  t

val conjoin : Logic.term -> Logic.term -> Logic.term
val imply : Logic.term -> Logic.term -> Logic.term
