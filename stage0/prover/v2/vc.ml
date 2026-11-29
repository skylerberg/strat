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

let pure term = { term; assumptions = []; checks = [] }

let make_check ?cited ?(holds_when = []) ?(is_proven_by_evaluation = false) ?(is_bit_vector = false)
    location obligation goal =
  { obligation; location; cited; holds_when; goal; is_proven_by_evaluation; is_bit_vector }

let assume = function Logic.Boolean true -> [] | fact -> [ Assume fact ]

let assume_all facts =
  List.filter_map (function Logic.Boolean true -> None | fact -> Some (Assume fact)) facts

let guard = function Logic.Boolean true -> [] | condition -> [ Guard condition ]
let assert_check check = [ Assert check ]
let assert_all checks = List.map (fun check -> Assert check) checks
let of_evaluated (ev : evaluated) = assert_all ev.checks @ assume_all ev.assumptions
let scope = function [] -> [] | body -> [ Scope body ]
let branch = function [] -> [] | arms -> [ Branch arms ]
let hole key location = [ Hole (key, location) ]

let rec has_hole (block : block) =
  List.exists
    (function
      | Hole _ -> true
      | Scope inner -> has_hole inner
      | Branch arms -> List.exists (fun (arm : arm) -> has_hole arm.body) arms
      | Assume _ | Guard _ | Assert _ -> false)
    block

let rec has_unreachable (block : block) =
  List.exists
    (function
      | Assume (Logic.Boolean false) -> true
      | Scope inner -> has_unreachable inner
      | Branch arms -> List.exists (fun (arm : arm) -> has_unreachable arm.body) arms
      | Assume _ | Guard _ | Assert _ | Hole _ -> false)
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
          [ Assert { check with cited; location = Whole_definition } ]
      | Assert _ -> []
      | Scope inner -> scope (keep_only_bit_vector_checks ~cited_key inner)
      | Branch arms ->
          branch
            (List.map
               (fun (arm : arm) ->
                 { arm with body = keep_only_bit_vector_checks ~cited_key arm.body })
               arms)
      | (Assume _ | Guard _ | Hole _) as stmt -> [ stmt ])
    block

let rec collect_assumptions (block : block) =
  List.concat_map
    (function
      | Assume fact | Guard fact -> [ fact ]
      | Assert check when not (Logic.is_refuted check.goal) -> [ check.goal ]
      | Assert _ | Scope _ | Hole _ -> []
      | Branch arms ->
          List.concat_map
            (fun (arm : arm) ->
              List.map (fun fact -> Logic.( ==> ) arm.guard fact) (collect_assumptions arm.body))
            arms)
    block

let flatten_to_evaluated (block : block) (term : Logic.term) : evaluated =
  let qualify_local local_path fact =
    match local_path with
    | [] -> fact
    | conditions -> Logic.( ==> ) (Logic.conjunction (List.rev conditions)) fact
  in
  let rec walk ~path ~facts (stmts : block) =
    let rec step path local_path facts exported checks = function
      | [] -> (List.rev exported, List.rev checks)
      | Hole _ :: rest -> step path local_path facts exported checks rest
      | Assume (Logic.Boolean true) :: rest -> step path local_path facts exported checks rest
      | Assume fact :: rest ->
          step path local_path (fact :: facts)
            (qualify_local local_path fact :: exported)
            checks rest
      | Guard (Logic.Boolean true) :: rest -> step path local_path facts exported checks rest
      | Guard cond :: rest -> step (cond :: path) (cond :: local_path) facts exported checks rest
      | Assert check :: rest ->
          let premise = Logic.conjunction (List.rev path @ List.rev facts) in
          let closed = { check with goal = Logic.( ==> ) premise check.goal } in
          step path local_path facts exported (closed :: checks) rest
      | Scope inner :: rest ->
          let _, inner_checks = walk ~path ~facts inner in
          step path local_path facts exported (List.rev_append inner_checks checks) rest
      | Branch arms :: rest ->
          let incoming_facts = facts in
          let facts, exported, checks =
            List.fold_left
              (fun (facts, exported, checks) ({ guard; body } : arm) ->
                let arm_assumes, arm_checks =
                  walk ~path:(guard :: path) ~facts:incoming_facts body
                in
                let guarded = List.map (fun fact -> Logic.( ==> ) guard fact) arm_assumes in
                let exported_guarded = List.map (qualify_local local_path) guarded in
                ( List.rev_append guarded facts,
                  List.rev_append exported_guarded exported,
                  List.rev_append arm_checks checks ))
              (facts, exported, checks) arms
          in
          step path local_path facts exported checks rest
    in
    step path [] facts [] [] stmts
  in
  let assumptions, checks = walk ~path:[] ~facts:[] block in
  { term; assumptions; checks }
