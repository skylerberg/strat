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

let pure term = { term; assumptions = []; checks = []; notes = [] }

let make_evaluated ?(assumptions = []) ?(checks = []) ?(notes = []) term =
  { term; assumptions; checks; notes }

let make ?cited ?(holds_when = []) ?guarded_by ?(assumed = []) ?(is_proven_by_evaluation = false)
    ?(is_bit_vector = false) ?isolated ?cost_comparison location obligation goal =
  {
    obligation;
    location;
    cited;
    holds_when;
    guarded_by;
    goal;
    assumed;
    is_proven_by_evaluation;
    is_bit_vector;
    isolated;
    cost_comparison;
  }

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
