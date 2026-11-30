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

let pure term = { term; assumptions = []; checks = []; notes = [] }

let make_evaluated ?(assumptions = []) ?(checks = []) ?(notes = []) term =
  { term; assumptions; checks; notes }

let make_of_kind ?cited ?(holds_when = []) ?guarded_by ?(assumed = []) location kind goal =
  { kind; location; cited; holds_when; guarded_by; goal; assumed }

let make ?cited ?holds_when ?guarded_by ?assumed location obligation goal =
  make_of_kind ?cited ?holds_when ?guarded_by ?assumed location (In_context obligation) goal

let obligation check : Catalog.Prover.obligation =
  match check.kind with
  | In_context obligation | By_evaluation obligation -> obligation
  | By_bit_vector { clause; _ } -> Bit_vector_assertion_may_fail { clause }
  | Cost_promise { promise; _ } -> Cost_promise { promise; unstated = [] }

let is_by_bit_vector check =
  match check.kind with
  | By_bit_vector _ -> true
  | In_context _ | By_evaluation _ | Cost_promise _ -> false

let conjoin left right =
  if left = right then left
  else if left = Logic.Boolean true then right
  else if right = Logic.Boolean true then left
  else Logic.( &&& ) left right

let imply under fact =
  match (under, fact) with
  | Logic.Boolean true, _ -> fact
  | Logic.Boolean false, _ | _, Logic.Boolean true -> Logic.Boolean true
  | _, Logic.Operation (Implies, [ inner; _ ]) when inner = under -> fact
  | _ -> Logic.( ==> ) under fact
