let is_available (frame : State.frame) capability = Types.may_use capability frame.available

let find_ruled_out (frame : State.frame) =
  match frame.environment.policy.ruled_out with
  | Some ruled_out when not (is_available frame ruled_out.capability) -> Some ruled_out
  | Some _ | None -> None

let make_obligation ?condition (frame : State.frame) location obligation goal =
  Query.make_obligation frame.query ~find_signature:Signatures.find_signature
    ~list_axioms:(Signatures.list_axioms frame.environment)
    ~list_constructors:(Encoding.list_constructors frame.environment)
    ~condition:(Option.value condition ~default:frame.condition)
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

let is_skipped_by_policy ?holds_when (frame : State.frame) obligation =
  let code = Catalog.Prover_description.find_code obligation in
  let holds_when = Option.value holds_when ~default:frame.obligation_condition in
  let guarded = find_guarded_capability obligation code in
  let policy = frame.environment.policy in
  let is_kept =
    match (policy.keeps, guarded) with
    | Every_capability, Some _ -> true
    | Capabilities kept, Some capability -> List.mem capability kept
    | _, None -> false
  in
  (is_failing_operation code && is_available frame (Built_in Panic))
  || (match policy.ruled_out with
    | Some ruled_out -> guarded <> Some ruled_out.capability
    | None -> false)
  || not (holds_when = frame.environment.condition || is_kept)

type deferred = Obligation.t

let make_deferred_under ~condition ?holds_when (frame : State.frame) location obligation goal =
  if (not frame.makes_obligations) || is_skipped_by_policy ?holds_when frame obligation then None
  else if not (Logic.mentions frame.bound goal || Logic.mentions frame.bound condition) then
    Some (make_obligation ~condition frame location obligation goal)
  else
    let names = List.map (fun (name, _, _) -> name) frame.binders in
    let goal =
      match Query.list_scope_facts frame.query names with
      | [] -> goal
      | facts -> Logic.( ==> ) (Logic.conjunction facts) goal
    in
    match Facts.close_over_binders frame (Logic.( ==> ) condition goal) with
    | Some closed ->
        Some (make_obligation ~condition:(Logic.Boolean true) frame location obligation closed)
    | None -> None

let make_deferred ?holds_when (frame : State.frame) location obligation goal =
  make_deferred_under ~condition:frame.condition ?holds_when frame location obligation goal

let emit_deferred query obligation = Query.add_obligation query obligation

let is_in_law_proof (frame : State.frame) =
  Option.is_some frame.environment.proven_laws && not (Facts.is_home frame)

let oblige_isolated ?cited ?(transform = Fun.id) (frame : State.frame) location obligation ~read =
  if
    (frame.makes_obligations || is_in_law_proof frame)
    && not (is_skipped_by_policy frame obligation)
  then begin
    let isolated_query = Query.create () in
    let isolated_base =
      State.without_obligations
        (State.make_empty_frame ~substitution:frame.substitution ~is_ghost:true frame.environment
           isolated_query frame.source)
    in
    let isolated, goal = read isolated_base in
    let built = make_obligation isolated location obligation goal in
    Conditions.merge_undecided ~from:isolated_query ~into:frame.query;
    List.iter (Query.add_hole frame.query) (Query.list_holes isolated_query);
    Query.add_obligation frame.query { built with query = transform built.query; cited }
  end

let oblige ?cited ?(is_proven_by_evaluation = false) ?holds_when ?under (frame : State.frame)
    location obligation goal =
  let condition = Option.value under ~default:frame.condition in
  if is_skipped_by_policy ?holds_when frame obligation then Facts.assume ~under:condition frame goal
  else
    let is_held =
      match goal with
      | Logic.Boolean _ -> false
      | _ ->
          (not is_proven_by_evaluation) && frame.makes_obligations
          && (not (Logic.mentions frame.bound goal || Logic.mentions frame.bound condition))
          && Query.holds frame.query ~under:condition goal
    in
    if is_held then Facts.assume ~under:condition frame goal
    else
      match
        make_deferred_under ~condition ?holds_when frame location obligation
          (Query.add_quantifier_facts frame.query
             ~binders:(List.map (fun (name, _, _) -> name) frame.binders)
             goal)
      with
      | Some obligation ->
          Query.add_obligation frame.query { obligation with cited };
          Facts.assume ~under:condition frame goal
      | None -> ()

let check_ruled_out_uses (frame : State.frame) origin uses =
  match find_ruled_out frame with
  | Some { capability; condition }
    when Conditions.may_use_for_every_value frame.environment.lookups
           ~current:frame.environment.current ~condition:frame.environment.condition capability uses
    ->
      let location = Facts.locate frame origin in
      oblige frame location
        (Uses_where_ruled_out { capability; call = { at = location; callee = None }; condition })
        (Logic.Boolean false)
  | Some _ | None -> ()
