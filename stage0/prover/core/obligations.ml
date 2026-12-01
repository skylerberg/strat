let is_available (state : State.symbolic_state) capability =
  Types.may_use capability state.available

let find_ruled_out (state : State.symbolic_state) =
  match state.environment.policy.ruled_out with
  | Some ruled_out when not (is_available state ruled_out.capability) -> Some ruled_out
  | Some _ | None -> None

let make_obligation ?condition (state : State.symbolic_state) location obligation goal =
  Query.make_obligation state.query ~find_signature:Signatures.find_signature
    ~list_axioms:(Signatures.list_axioms state.environment)
    ~list_constructors:(Encoding.list_constructors state.environment)
    ~condition:(Option.value condition ~default:state.condition)
    location obligation goal

let is_failing_operation : Diagnostic.Code.prover -> bool = function
  | Overflow | Division | Shift -> true
  | _ -> false

let find_guarded_capability (obligation : Catalog.Prover.obligation) code =
  match (obligation, code) with
  | (Precondition_may_use { capability; _ } | Uses_where_ruled_out { capability; _ }), _ ->
      Some capability
  | _, (Diagnostic.Code.Overflow | Division | Shift) -> Some (Types.Built_in Panic)
  | _, Termination -> Some (Types.Built_in Run_forever)
  | _ -> None

let is_skipped_by_policy ?holds_when (state : State.symbolic_state) obligation =
  let code = Catalog.Prover_description.find_code obligation in
  let holds_when = Option.value holds_when ~default:state.obligation_condition in
  let guarded = find_guarded_capability obligation code in
  let policy = state.environment.policy in
  let is_kept =
    match (policy.keeps, guarded) with
    | Every_capability, Some _ -> true
    | Capabilities kept, Some capability -> List.mem capability kept
    | _, None -> false
  in
  (is_failing_operation code && is_available state (Built_in Panic))
  || (match policy.ruled_out with
    | Some ruled_out -> guarded <> Some ruled_out.capability
    | None -> false)
  || not (holds_when = state.environment.condition || is_kept)

type deferred = Obligation.t

let make_deferred_under ~condition ?holds_when (state : State.symbolic_state) location obligation
    goal =
  if (not state.makes_obligations) || is_skipped_by_policy ?holds_when state obligation then None
  else if not (Logic.mentions state.bound goal || Logic.mentions state.bound condition) then
    Some (make_obligation ~condition state location obligation goal)
  else
    let names = List.map (fun (name, _, _) -> name) state.binders in
    let goal =
      match Query.list_scope_facts state.query names with
      | [] -> goal
      | facts -> Logic.( ==> ) (Logic.conjunction facts) goal
    in
    match Facts.close_over_binders state (Logic.( ==> ) condition goal) with
    | Some closed ->
        Some (make_obligation ~condition:(Logic.Boolean true) state location obligation closed)
    | None -> None

let make_deferred ?holds_when (state : State.symbolic_state) location obligation goal =
  make_deferred_under ~condition:state.condition ?holds_when state location obligation goal

let emit_deferred query obligation = Query.add_obligation query obligation

let oblige_isolated ?cited ?(transform = Fun.id) (state : State.symbolic_state) location obligation
    ~read =
  let checks_in_law_proof =
    Option.is_some state.environment.proven_laws && not (Facts.is_home state)
  in
  if (state.makes_obligations || checks_in_law_proof) && not (is_skipped_by_policy state obligation)
  then begin
    let isolated_query = Query.create () in
    let isolated_base =
      State.without_obligations
        (State.make_empty_state ~substitution:state.substitution ~is_ghost:true state.environment
           isolated_query state.source)
    in
    let isolated, goal = read isolated_base in
    let built = make_obligation isolated location obligation goal in
    Conditions.merge_undecided ~from:isolated_query ~into:state.query;
    List.iter (Query.add_hole state.query) (Query.list_holes isolated_query);
    Query.add_obligation state.query { built with query = transform built.query; cited }
  end

let oblige ?cited ?(is_proven_by_evaluation = false) ?holds_when ?under
    (state : State.symbolic_state) location obligation goal =
  let condition = Option.value under ~default:state.condition in
  if is_skipped_by_policy ?holds_when state obligation then Facts.assume ~under:condition state goal
  else
    let is_held =
      match goal with
      | Logic.Boolean _ -> false
      | _ ->
          (not is_proven_by_evaluation) && state.makes_obligations
          && (not (Logic.mentions state.bound goal || Logic.mentions state.bound condition))
          && Query.holds state.query ~under:condition goal
    in
    if is_held then Facts.assume ~under:condition state goal
    else
      match
        make_deferred_under ~condition ?holds_when state location obligation
          (Query.add_quantifier_facts state.query
             ~binders:(List.map (fun (name, _, _) -> name) state.binders)
             goal)
      with
      | Some obligation ->
          Query.add_obligation state.query { obligation with cited };
          Facts.assume ~under:condition state goal
      | None -> ()

let check_ruled_out_uses (state : State.symbolic_state) origin uses =
  match find_ruled_out state with
  | Some { capability; condition }
    when Conditions.may_use_for_every_value state.environment.lookups
           ~current:state.environment.current ~condition:state.environment.condition capability uses
    ->
      let location = Facts.locate state origin in
      oblige state location
        (Uses_where_ruled_out { capability; call = { at = location; callee = None }; condition })
        (Logic.Boolean false)
  | Some _ | None -> ()
