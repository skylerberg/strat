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

let build_obligation (theory : Theory.t) ~substitution ~only_conditional ~path ~facts
    (check : Vc.check) : Obligation.t option =
  let env = Theory.env theory in
  let code = Catalog.Prover_description.find_code check.obligation in
  let guarded = find_guarded_capability check.obligation code in
  let is_skipped_by_ruled_out =
    match env.ruled_out with
    | Some ruled_out -> guarded <> Some ruled_out.capability
    | None -> false
  in
  let is_new_in_conditional =
    match (guarded, env.declared_uses) with
    | Some cap, Some declared -> Types.may_use cap declared && not (Types.may_use cap env.available)
    | _ -> false
  in
  let obligation_condition =
    if is_skipped_by_ruled_out then None
    else if check.holds_when <> [] then
      match Conditions.decide env ~substitution check.holds_when with
      | Always -> if only_conditional then None else Some []
      | In_run condition -> Some condition
      | Elsewhere _ -> None
    else if only_conditional && not is_new_in_conditional then None
    else Some env.condition
  in
  match obligation_condition with
  | None -> None
  | Some instance_condition ->
      let condition = Logic.conjunction (List.rev path) in
      let goal = Logic.( ==> ) condition check.goal in
      if (not check.is_proven_by_evaluation) && Logic.is_valid goal then None
      else
        let fixes =
          if (not check.allow_fixes) || env.in_lambda then []
          else
            let base_fixes =
              match check.fixes with
              | [] when check.can_be_required && not (Logic.is_refuted check.goal) -> (
                  match Fixes.find_goal_code theory check.goal with
                  | Some required ->
                      Fixes.add_requires ~premise:condition theory [ Clause required ]
                  | None -> [])
              | existing -> Fixes.attach_premise theory ~premise:condition existing
            in
            match (guarded, env.declared_uses) with
            | Some capability, Some declared
              when check.is_panic_gated
                   && (is_failing_operation code || code = Capability_condition)
                   && not (Types.may_use capability declared) ->
                base_fixes @ Fixes.make_uses_fix env capability
            | _ -> base_fixes
        in
        let raw_query : Logic.query =
          {
            declarations = Symbols.list_declarations (Theory.symbols theory);
            facts = Theory.list_axioms theory @ List.rev facts;
            goal;
          }
        in
        let prepared =
          if check.is_bit_vector then Bit_vector.expand_query raw_query else raw_query
        in
        let pruned =
          Logic.declare_derived ~find_signature:Signatures.find_signature
            ~list_constructors:(Encoding.list_constructors env)
            (Logic.prune ~find_signature:Signatures.find_signature
               ~list_axioms:Signatures.list_axioms prepared)
        in
        Some
          {
            obligation = check.obligation;
            instance = { builtins = []; condition = instance_condition };
            location = check.location;
            cited = check.cited;
            fixes;
            query = pruned;
            has_untriggered_written_fact =
              Logic.has_untriggered_fact pruned ~is_counted:(Theory.is_written_quantifier theory);
            withheld =
              List.sort_uniq Path.compare
                (List.filter_map
                   (function
                     | Logic.Function (symbol, _, _) -> Theory.find_withheld theory symbol
                     | Constant _ | Definition _ | Datatype _ -> None)
                   pruned.declarations);
            refutation =
              (match check.goal with
              | Logic.Boolean false -> None
              | _ ->
                  let refuted = Logic.( ==> ) condition (Logic.not_ check.goal) in
                  Some (if check.is_bit_vector then Bit_vector.expand_term refuted else refuted));
          }

let rec walk (theory : Theory.t) ~substitution ~only_conditional ~path ~facts ~obligations
    (block : Vc.block) : Logic.term list * Obligation.t list =
  let qualify_local local_path fact =
    match local_path with
    | [] -> fact
    | conditions -> Logic.( ==> ) (Logic.conjunction (List.rev conditions)) fact
  in
  let rec step path local_path facts exported obligations = function
    | [] -> (List.rev exported, obligations)
    | Vc.Assume (Logic.Boolean true) :: rest -> step path local_path facts exported obligations rest
    | Vc.Assume fact :: rest ->
        step path local_path (fact :: facts)
          (qualify_local local_path fact :: exported)
          obligations rest
    | Vc.Guard (Logic.Boolean true) :: rest -> step path local_path facts exported obligations rest
    | Vc.Guard condition :: rest ->
        step (condition :: path) (condition :: local_path) facts exported obligations rest
    | Vc.Assert check :: rest ->
        let emitted = build_obligation theory ~substitution ~only_conditional ~path ~facts check in
        let obligations =
          match emitted with Some obligation -> obligation :: obligations | None -> obligations
        in
        let facts, exported =
          match (emitted, check.goal) with
          | _, Logic.Boolean true -> (facts, exported)
          | Some _, goal -> (goal :: facts, qualify_local local_path goal :: exported)
          | None, goal when not (Logic.is_refuted goal) ->
              (goal :: facts, qualify_local local_path goal :: exported)
          | None, _ -> (facts, exported)
        in
        step path local_path facts exported obligations rest
    | Vc.Scope inner :: rest ->
        let _, obligations =
          walk theory ~substitution ~only_conditional ~path ~facts ~obligations inner
        in
        step path local_path facts exported obligations rest
    | Vc.Branch arms :: rest ->
        let incoming_facts = facts in
        let facts, exported, obligations =
          List.fold_left
            (fun (facts, exported, obligations) ({ guard; body } : Vc.arm) ->
              let arm_assumes, obligations =
                walk theory ~substitution ~only_conditional ~path:(guard :: path)
                  ~facts:incoming_facts ~obligations body
              in
              let guarded = List.map (fun fact -> Logic.( ==> ) guard fact) arm_assumes in
              let exported_guarded = List.map (qualify_local local_path) guarded in
              (List.rev_append guarded facts, List.rev_append exported_guarded exported, obligations))
            (facts, exported, obligations) arms
        in
        step path local_path facts exported obligations rest
  in
  step path [] facts [] obligations block

let generate ?(substitution = Types.no_substitution) ?(only_conditional = false) (theory : Theory.t)
    (block : Vc.block) =
  let _, obligations =
    walk theory ~substitution ~only_conditional ~path:[] ~facts:[] ~obligations:[] block
  in
  List.rev obligations
