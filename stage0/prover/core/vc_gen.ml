type generated = {
  obligations : Obligation.t list;
  holes : (Resolve.Names.key * Obligation.location) list;
  evaluated_constants : Path.t list;
  undecided : Types.condition list;
}

let is_written_quantifier = function
  | Logic.Forall ((Logic.Symbol.Variable { label = "written.quant"; _ }, _) :: _, _, _) -> true
  | _ -> false

let find_guarded_capability (obligation : Catalog.Prover.obligation) code =
  match (obligation, code) with
  | (Precondition_may_use { capability; _ } | Uses_where_ruled_out { capability; _ }), _ ->
      Some capability
  | _, (Diagnostic.Code.Overflow | Division | Shift) -> Some (Types.Built_in Panic)
  | _, Termination -> Some (Types.Built_in Run_forever)
  | _ -> None

let rec sanitize_definition_triggers ~drop_untriggered symbols (term : Logic.term) : Logic.term =
  let has_defined =
    Logic.exists_subterm (function
      | Logic.Apply (sym, _) -> Symbols.is_defined symbols sym
      | _ -> false)
  in
  let has_non_defined_apply =
    Logic.exists_subterm (function
      | Logic.Apply (sym, _) -> not (Symbols.is_defined symbols sym)
      | _ -> false)
  in
  let rewrite_trigger body trigger =
    if not (has_defined trigger) then Some trigger
    else
      match trigger with
      | Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args) ->
          let can_call = Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) in
          if Logic.exists_subterm (fun sub -> sub = can_call) body then Some can_call else None
      | _ -> None
  in
  match term with
  | Logic.Forall (vars, triggers, body) ->
      let body = sanitize_definition_triggers ~drop_untriggered:false symbols body in
      if triggers <> [] && List.exists has_defined triggers then
        match List.filter_map (rewrite_trigger body) triggers with
        | [] when drop_untriggered -> Logic.Boolean true
        | sanitized -> Logic.Forall (vars, sanitized, body)
      else if
        drop_untriggered && triggers = [] && has_defined body && not (has_non_defined_apply body)
      then Logic.Boolean true
      else Logic.Forall (vars, triggers, body)
  | Logic.Exists (vars, body) ->
      Logic.Exists (vars, sanitize_definition_triggers ~drop_untriggered:false symbols body)
  | Logic.Operation (op, args) ->
      Logic.Operation
        (op, List.map (sanitize_definition_triggers ~drop_untriggered:false symbols) args)
  | Logic.Apply (sym, args) ->
      Logic.Apply (sym, List.map (sanitize_definition_triggers ~drop_untriggered:false symbols) args)
  | Logic.Is (sym, arg) ->
      Logic.Is (sym, sanitize_definition_triggers ~drop_untriggered:false symbols arg)
  | (Logic.Integer _ | Boolean _ | Bits _ | Symbol _) as atom -> atom

let is_trivially_valid = function
  | Logic.Boolean true -> true
  | Logic.Operation (Implies, [ Logic.Boolean false; _ ])
  | Logic.Operation (Implies, [ _; Logic.Boolean true ]) ->
      true
  | _ -> false

let build_obligation (runner : Spec.runner) (axioms : Axioms.t) ~substitution ~only_conditional
    ~path ~facts (check : Vc.check) : Obligation.t option =
  let env = runner.env in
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
      let condition, local_facts =
        match check.isolated with
        | Some iso_facts -> (Logic.Boolean true, iso_facts)
        | None -> (Logic.conjunction (List.rev path), List.rev facts)
      in
      let has_evaluated_assertion =
        List.exists
          (function Logic.Constant (Logic.Symbol.Evaluated (Assertion _), _) -> true | _ -> false)
          (Symbols.list_declarations runner.symbols)
      in
      let enriched_goal = Axioms.add_quantifier_facts axioms check.goal in
      let initial_goal = Logic.( ==> ) condition enriched_goal in
      if
        code <> Diagnostic.Code.Ensures
        && (not check.is_proven_by_evaluation)
        && (not has_evaluated_assertion)
        && Option.is_none check.cost_comparison
        && is_trivially_valid initial_goal
      then None
      else
        let closed_axioms = Axioms.close axioms ~facts:local_facts ~goal:initial_goal in
        let obligation, effective_check_goal =
          match check.cost_comparison with
          | Some (spent, amount) ->
              let unstated =
                List.filter
                  (fun unbounded ->
                    not (List.mem unbounded (Axioms.list_unbounded_method_costs axioms amount)))
                  (Axioms.list_unbounded_method_costs axioms spent)
              in
              if unstated = [] then (check.obligation, enriched_goal)
              else
                let updated_obligation : Catalog.Prover.obligation =
                  match check.obligation with
                  | Cost_promise { promise; _ } -> Cost_promise { unstated; promise }
                  | other -> other
                in
                (updated_obligation, Logic.Boolean false)
          | None -> (check.obligation, enriched_goal)
        in
        let goal = Logic.( ==> ) condition effective_check_goal in
        if
          code <> Diagnostic.Code.Ensures
          && (not check.is_proven_by_evaluation)
          && (not has_evaluated_assertion) && is_trivially_valid goal
        then None
        else
          let raw_query : Logic.query =
            {
              declarations = Symbols.list_declarations runner.symbols;
              facts =
                List.filter
                  (function Logic.Boolean true -> false | _ -> true)
                  (List.map
                     (sanitize_definition_triggers ~drop_untriggered:true runner.symbols)
                     closed_axioms)
                @ List.map
                    (sanitize_definition_triggers ~drop_untriggered:false runner.symbols)
                    local_facts;
              goal = sanitize_definition_triggers ~drop_untriggered:false runner.symbols goal;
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
              obligation;
              instance = { builtins = []; condition = instance_condition };
              location = check.location;
              cited = check.cited;
              query = pruned;
              has_untriggered_written_fact =
                Logic.has_untriggered_fact pruned ~is_counted:is_written_quantifier;
              withheld =
                List.sort_uniq Path.compare
                  (List.filter_map
                     (function
                       | Logic.Function (symbol, _, _) -> Axioms.find_withheld axioms symbol
                       | Constant _ | Definition _ | Datatype _ -> None)
                     pruned.declarations);
              refutation =
                (match effective_check_goal with
                | Logic.Boolean false -> None
                | _ ->
                    let refuted = Logic.( ==> ) condition (Logic.not_ effective_check_goal) in
                    Some (if check.is_bit_vector then Bit_vector.expand_term refuted else refuted));
            }

let rec walk (runner : Spec.runner) (axioms : Axioms.t) ~substitution ~only_conditional ~path ~facts
    ~obligations (block : Vc.block) : Logic.term list * Obligation.t list =
  let qualify_local local_path fact =
    match local_path with
    | [] -> fact
    | conditions -> Logic.( ==> ) (Logic.conjunction (List.rev conditions)) fact
  in
  let rec step path local_path facts exported obligations = function
    | [] -> (List.rev exported, obligations)
    | Vc.Note note :: rest ->
        Axioms.register_note axioms note;
        step path local_path facts exported obligations rest
    | Vc.Assume (Logic.Boolean true) :: rest -> step path local_path facts exported obligations rest
    | Vc.Assume fact :: rest ->
        step path local_path (fact :: facts)
          (qualify_local local_path fact :: exported)
          obligations rest
    | Vc.Guard (Logic.Boolean true) :: rest -> step path local_path facts exported obligations rest
    | Vc.Guard condition :: rest ->
        step (condition :: path) (condition :: local_path) facts exported obligations rest
    | Vc.Assert check :: rest ->
        let emitted =
          build_obligation runner axioms ~substitution ~only_conditional ~path ~facts check
        in
        let obligations =
          match emitted with Some obligation -> obligation :: obligations | None -> obligations
        in
        let facts, exported =
          if Option.is_some check.isolated then (facts, exported)
          else
            match (emitted, check.goal) with
            | _, Logic.Boolean true -> (facts, exported)
            | Some _, goal -> (goal :: facts, qualify_local local_path goal :: exported)
            | None, goal when goal <> Logic.Boolean false ->
                (goal :: facts, qualify_local local_path goal :: exported)
            | None, _ -> (facts, exported)
        in
        step path local_path facts exported obligations rest
    | Vc.Scope inner :: rest ->
        let _, obligations =
          walk runner axioms ~substitution ~only_conditional ~path ~facts ~obligations inner
        in
        step path local_path facts exported obligations rest
    | Vc.Branch arms :: rest ->
        let incoming_facts = facts in
        let facts, exported, obligations =
          List.fold_left
            (fun (facts, exported, obligations) ({ guard; body } : Vc.arm) ->
              let arm_assumes, obligations =
                walk runner axioms ~substitution ~only_conditional ~path:(guard :: path)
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

let generate ?(substitution = Types.no_substitution) ?(only_conditional = false)
    (runner : Spec.runner) ~lambda_costs (block : Vc.block) =
  let axioms = Axioms.create runner ~lambda_costs in
  let _, obligations =
    walk runner axioms ~substitution ~only_conditional ~path:[] ~facts:[] ~obligations:[] block
  in
  {
    obligations = List.rev obligations;
    holes = Axioms.list_holes axioms;
    evaluated_constants = Axioms.list_evaluated_constants axioms;
    undecided = Axioms.list_undecided axioms;
  }
