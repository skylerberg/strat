let is_available (frame : State.frame) capability =
  Types.may_use capability frame.capabilities.available

let find_ruled_out (frame : State.frame) =
  match frame.environment.policy.ruled_out with
  | Some ruled_out when not (is_available frame ruled_out.capability) -> Some ruled_out
  | Some _ | None -> None

let set_available (frame : State.frame) available =
  { frame with capabilities = { frame.capabilities with available; declared_uses = None } }

let make_obligation (frame : State.frame) location obligation goal =
  Query.make_obligation frame.query ~find_signature:Signatures.find_signature
    ~list_axioms:Signatures.list_axioms
    ~list_constructors:(Encoding.list_constructors frame.environment)
    ~condition:frame.condition location obligation goal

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
  let holds_when = Option.value holds_when ~default:frame.reading.obligation_condition in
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

let make_deferred ?holds_when (frame : State.frame) location obligation goal =
  if (not frame.makes_obligations) || is_skipped_by_policy ?holds_when frame obligation then None
  else if not (Logic.mentions frame.bound goal || Logic.mentions frame.bound frame.condition) then
    Some (make_obligation frame location obligation goal)
  else
    let names = List.map (fun (name, _, _) -> name) frame.binders in
    let goal =
      match Query.list_scope_facts frame.query names with
      | [] -> goal
      | facts -> Logic.( ==> ) (Logic.conjunction facts) goal
    in
    match Facts.close_over_binders frame (Logic.( ==> ) frame.condition goal) with
    | Some closed ->
        Some
          (make_obligation { frame with condition = Logic.Boolean true } location obligation closed)
    | None -> None

let emit_deferred query obligation = Query.add_obligation query obligation

let oblige_isolated ?cited ?(transform = Fun.id) (frame : State.frame) location obligation ~read =
  let checks_in_law_proof =
    Option.is_some frame.environment.proven_laws && not (Facts.is_home frame)
  in
  if (frame.makes_obligations || checks_in_law_proof) && not (is_skipped_by_policy frame obligation)
  then begin
    let isolated_query = Query.create () in
    let isolated_base =
      {
        (Facts.make_empty_frame frame.environment isolated_query frame.source) with
        substitution = frame.substitution;
        makes_obligations = false;
        is_ghost = true;
      }
    in
    let isolated, goal = read isolated_base in
    let built = make_obligation isolated location obligation goal in
    Conditions.merge_undecided ~from:isolated_query ~into:frame.query;
    List.iter (Query.add_hole frame.query) (Query.list_holes isolated_query);
    Query.add_obligation frame.query { built with query = transform built.query; cited }
  end

let oblige ?cited ?(fixes = []) ?(can_be_required = true) ?(is_proven_by_evaluation = false)
    ?holds_when (frame : State.frame) location obligation goal =
  if is_skipped_by_policy ?holds_when frame obligation then Facts.assume frame goal
  else
    let code = Catalog.Prover_description.find_code obligation in
    let guarded = find_guarded_capability obligation code in
    let is_held =
      match goal with
      | Logic.Boolean _ -> false
      | _ ->
          (not is_proven_by_evaluation) && frame.makes_obligations
          && (not (Logic.mentions frame.bound goal || Logic.mentions frame.bound frame.condition))
          && Query.holds frame.query ~under:frame.condition goal
    in
    if is_held then Facts.assume frame goal
    else
      match
        make_deferred ?holds_when frame location obligation
          (Query.add_quantifier_facts frame.query
             ~binders:(List.map (fun (name, _, _) -> name) frame.binders)
             goal)
      with
      | Some obligation ->
          let is_home_body = Facts.is_home frame && frame.makes_obligations in
          let fixes =
            match fixes with
            | [] when is_home_body && can_be_required -> (
                match Fixes.find_goal_code frame goal with
                | Some _ when Logic.is_refuted goal -> []
                | Some required -> Fixes.add_requires frame [ Clause required ]
                | None -> [])
            | fixes -> fixes
          in
          let fixes =
            match (guarded, frame.capabilities.declared_uses) with
            | Some capability, Some declared
              when (is_failing_operation code || code = Capability_condition)
                   && is_home_body
                   && not (Types.may_use capability declared) ->
                fixes @ Fixes.make_uses_fix frame.environment capability
            | _ -> fixes
          in
          Query.add_obligation frame.query { obligation with cited; fixes };
          Facts.assume frame goal
      | None -> ()
