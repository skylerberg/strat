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
}

type arm = { guard : Logic.term; body : block }

and stmt =
  | Assume of Logic.term
  | Guard of Logic.term
  | Assert of check
  | Branch of arm list
  | Scope of block

and block = stmt list

let make_check ?cited ?(fixes = []) ?(holds_when = []) ?(is_proven_by_evaluation = false)
    ?(is_bit_vector = false) ?(is_panic_gated = false) ?(can_be_required = false) location
    obligation goal =
  {
    obligation;
    location;
    cited;
    fixes;
    holds_when;
    goal;
    is_proven_by_evaluation;
    is_bit_vector;
    is_panic_gated;
    can_be_required;
  }

let assume = function Logic.Boolean true -> [] | fact -> [ Assume fact ]

let assume_all facts =
  List.filter_map (function Logic.Boolean true -> None | fact -> Some (Assume fact)) facts

let guard = function Logic.Boolean true -> [] | condition -> [ Guard condition ]
let assert_check check = [ Assert check ]
let assert_all checks = List.map (fun check -> Assert check) checks
let scope = function [] -> [] | body -> [ Scope body ]
let branch = function [] -> [] | arms -> [ Branch arms ]
