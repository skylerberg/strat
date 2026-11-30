type kind =
  | In_context of Catalog.Prover.obligation
  | By_evaluation of Catalog.Prover.obligation
  | By_bit_vector of { clause : Catalog.Prover.quoted; isolated_facts : Logic.term list }
  | Cost_promise of { promise : Catalog.Prover.promise; spent : Logic.term; amount : Logic.term }

type t = {
  kind : kind;
  location : Obligation.location;
  cited : (Resolve.Names.key * Core.origin) option;
  holds_when : Types.condition;
  guarded_by : Types.capability option;
  goal : Logic.term;
  assumed : Logic.term list;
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

val make_of_kind :
  ?cited:Resolve.Names.key * Core.origin ->
  ?holds_when:Types.condition ->
  ?guarded_by:Types.capability ->
  ?assumed:Logic.term list ->
  Obligation.location ->
  kind ->
  Logic.term ->
  t

val make :
  ?cited:Resolve.Names.key * Core.origin ->
  ?holds_when:Types.condition ->
  ?guarded_by:Types.capability ->
  ?assumed:Logic.term list ->
  Obligation.location ->
  Catalog.Prover.obligation ->
  Logic.term ->
  t

val obligation : t -> Catalog.Prover.obligation
val is_by_bit_vector : t -> bool
val conjoin : Logic.term -> Logic.term -> Logic.term
val imply : Logic.term -> Logic.term -> Logic.term
