type check = {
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

type stmt =
  | Assume of Logic.term
  | Assert of { condition : Logic.term; check : check }
  | Note of note
  | Enter_scope
  | Leave_scope

type block = stmt list

type evaluated = {
  term : Logic.term;
  assumptions : Logic.term list;
  checks : check list;
  notes : note list;
}

let pure term = { term; assumptions = []; checks = []; notes = [] }

let make_evaluated ?(assumptions = []) ?(checks = []) ?(notes = []) term =
  { term; assumptions; checks; notes }

let make_check ?cited ?(holds_when = []) ?guarded_by ?(assumed = [])
    ?(is_proven_by_evaluation = false) ?(is_bit_vector = false) ?isolated ?cost_comparison location
    obligation goal =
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

let assume = function Logic.Boolean true -> [] | fact -> [ Assume fact ]

let assume_all facts =
  List.filter_map (function Logic.Boolean true -> None | fact -> Some (Assume fact)) facts

let assert_check check = [ Assert { condition = Logic.Boolean true; check } ]

let assert_all checks =
  List.map (fun check -> Assert { condition = Logic.Boolean true; check }) checks

let guard_block under (block : block) =
  if under = Logic.Boolean true then block
  else
    List.filter_map
      (function
        | Assume fact -> (
            match imply under fact with
            | Logic.Boolean true -> None
            | guarded -> Some (Assume guarded))
        | Assert { condition; check } ->
            Some (Assert { condition = conjoin under condition; check })
        | (Note _ | Enter_scope | Leave_scope) as stmt -> Some stmt)
      block

let has_hole (block : block) =
  List.exists
    (function
      | Note (Hole _) -> true | Assume _ | Assert _ | Note _ | Enter_scope | Leave_scope -> false)
    block

let cite_checks ~cited_key (block : block) : block =
  List.filter_map
    (function
      | Assert { check = { obligation = Assertion_may_fail _; is_bit_vector = false; _ }; _ } ->
          None
      | Assert { condition; check } ->
          let cited =
            match (check.cited, check.location) with
            | Some _, _ -> check.cited
            | None, Obligation.Node origin -> Some (cited_key, origin)
            | None, Whole_definition -> None
          in
          Some (Assert { condition; check = { check with cited; location = Whole_definition } })
      | (Assume _ | Note _ | Enter_scope | Leave_scope) as stmt -> Some stmt)
    block

let export_assumptions ~include_asserts (block : block) =
  let rec scan depth acc = function
    | [] -> List.rev acc
    | Enter_scope :: rest -> scan (depth + 1) acc rest
    | Leave_scope :: rest -> scan (max 0 (depth - 1)) acc rest
    | _ :: rest when depth > 0 -> scan depth acc rest
    | (Assume (Logic.Boolean true) | Note _) :: rest -> scan depth acc rest
    | Assume fact :: rest -> scan depth (fact :: acc) rest
    | Assert { condition; check } :: rest ->
        if (not include_asserts) || check.holds_when <> [] then scan depth acc rest
        else
          let goal_part =
            if Option.is_none check.isolated && check.goal <> Logic.Boolean false then
              [ check.goal ]
            else []
          in
          let acc =
            List.fold_left
              (fun acc fact ->
                match imply condition fact with
                | Logic.Boolean true -> acc
                | guarded -> guarded :: acc)
              acc (goal_part @ check.assumed)
          in
          scan depth acc rest
  in
  scan 0 [] block

let flatten_to_evaluated (block : block) (term : Logic.term) : evaluated =
  let facts, _, checks, notes =
    List.fold_left
      (fun (facts, stack, checks, notes) -> function
        | Enter_scope -> (facts, facts :: stack, checks, notes)
        | Leave_scope -> (
            match stack with
            | prev :: rest -> (prev, rest, checks, notes)
            | [] -> (facts, [], checks, notes))
        | Note item -> (facts, stack, checks, item :: notes)
        | Assume (Logic.Boolean true) -> (facts, stack, checks, notes)
        | Assume fact -> (fact :: facts, stack, checks, notes)
        | Assert { condition; check } ->
            let closed =
              if Option.is_some check.isolated then check
              else
                let premise =
                  Logic.conjunction
                    (List.rev
                       (if condition = Logic.Boolean true then facts else condition :: facts))
                in
                { check with goal = imply premise check.goal }
            in
            (facts, stack, closed :: checks, notes))
      ([], [], [], []) block
  in
  { term; assumptions = List.rev facts; checks = List.rev checks; notes = List.rev notes }

type builder = stmt list ref
type mark = int

let create () : builder = ref []
let contents (builder : builder) : block = List.rev !builder

let build fn =
  let acc = create () in
  let value = fn acc in
  (contents acc, value)

let build_block fn = fst (build fn)
let mark builder = List.length !builder

let facts_since builder start =
  let count = List.length !builder - start in
  let rec take acc remaining = function
    | _ when remaining <= 0 -> acc
    | [] -> acc
    | stmt :: rest -> take (stmt :: acc) (remaining - 1) rest
  in
  export_assumptions ~include_asserts:true (take [] count !builder)

let emit_stmt builder stmt = builder := stmt :: !builder

let assume_raw builder = function
  | Logic.Boolean true -> ()
  | fact -> emit_stmt builder (Assume fact)

let emit_assume builder ~under fact = assume_raw builder (imply under fact)
let emit_assumes builder ~under facts = List.iter (emit_assume builder ~under) facts
let emit_assert builder ~under check = emit_stmt builder (Assert { condition = under; check })
let emit_asserts builder ~under checks = List.iter (emit_assert builder ~under) checks
let emit_note builder item = emit_stmt builder (Note item)
let emit_notes builder items = List.iter (emit_note builder) items
let emit_enter_scope builder = emit_stmt builder Enter_scope
let emit_leave_scope builder = emit_stmt builder Leave_scope
let emit_block builder ~under block = List.iter (emit_stmt builder) (guard_block under block)

let emit_evaluated builder ~under (ev : evaluated) =
  emit_notes builder ev.notes;
  emit_asserts builder ~under ev.checks;
  emit_assumes builder ~under ev.assumptions
