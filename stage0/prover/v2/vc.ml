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

let make_check ?cited ?(fixes = []) ?(holds_when = []) ?(is_proven_by_evaluation = false)
    ?(is_bit_vector = false) ?(is_panic_gated = false) ?(can_be_required = true) location obligation
    goal =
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
    allow_fixes = true;
  }

let assume = function Logic.Boolean true -> [] | fact -> [ Assume fact ]

let assume_all facts =
  List.filter_map (function Logic.Boolean true -> None | fact -> Some (Assume fact)) facts

let guard = function Logic.Boolean true -> [] | condition -> [ Guard condition ]
let assert_check check = [ Assert check ]
let assert_all checks = List.map (fun check -> Assert check) checks
let scope = function [] -> [] | body -> [ Scope body ]
let branch = function [] -> [] | arms -> [ Branch arms ]

let rec suppress_fixes (block : block) : block =
  List.map
    (function
      | Assert check ->
          Assert { check with fixes = []; can_be_required = false; allow_fixes = false }
      | Scope inner -> Scope (suppress_fixes inner)
      | Branch arms ->
          Branch (List.map (fun (arm : arm) -> { arm with body = suppress_fixes arm.body }) arms)
      | (Assume _ | Guard _) as stmt -> stmt)
    block

let rec keep_only_bit_vector_checks ~cited_key (block : block) : block =
  List.concat_map
    (function
      | Assert check when check.is_bit_vector ->
          let cited =
            match (check.cited, check.location) with
            | Some _, _ -> check.cited
            | None, Obligation.Node origin -> Some (cited_key, origin)
            | None, Whole_definition -> None
          in
          [
            Assert
              { check with cited; location = Whole_definition; fixes = []; allow_fixes = false };
          ]
      | Assert _ -> []
      | Scope inner -> scope (keep_only_bit_vector_checks ~cited_key inner)
      | Branch arms ->
          branch
            (List.map
               (fun (arm : arm) ->
                 { arm with body = keep_only_bit_vector_checks ~cited_key arm.body })
               arms)
      | (Assume _ | Guard _) as stmt -> [ stmt ])
    block

let rec collect_assumptions (block : block) =
  List.concat_map
    (function
      | Assume fact | Guard fact -> [ fact ]
      | Assert _ | Scope _ -> []
      | Branch arms ->
          List.concat_map
            (fun (arm : arm) ->
              List.map (fun fact -> Logic.( ==> ) arm.guard fact) (collect_assumptions arm.body))
            arms)
    block
