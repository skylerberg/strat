type check_outcome = Emitted of Obligation.t | Skipped | Inapplicable

type collector = {
  assume_asserts : bool;
  mutable checks : Check.t list;
  mutable assumptions : Logic.term list;
}

type mode =
  | Emit of {
      substitution : Types.substitution;
      only_conditional : bool;
      mutable obligations : Obligation.t list;
    }
  | Collect of collector

type sink = {
  env : Env.t;
  symbols : Symbols.t;
  axioms : Axioms.t;
  mutable facts : Logic.term list;
  mutable guard : Logic.term;
  mutable mode : mode;
  mutable cited_key : Resolve.Names.key option;
  mutable saw_hole : bool;
}

type mark = int

let create ?(substitution = Types.no_substitution) ?(only_conditional = false) (env : Env.t)
    (symbols : Symbols.t) (axioms : Axioms.t) : sink =
  {
    env;
    symbols;
    axioms;
    facts = [];
    guard = Logic.Boolean true;
    mode = Emit { substitution; only_conditional; obligations = [] };
    cited_key = None;
    saw_hole = false;
  }

let create_collector ?(assume_asserts = false) (env : Env.t) (symbols : Symbols.t)
    (axioms : Axioms.t) : sink =
  {
    env;
    symbols;
    axioms;
    facts = [];
    guard = Logic.Boolean true;
    mode = Collect { assume_asserts; checks = []; assumptions = [] };
    cited_key = None;
    saw_hole = false;
  }

let env sink = sink.env
let symbols sink = sink.symbols
let axioms sink = sink.axioms

let is_written_quantifier = function
  | Logic.Forall ((Logic.Symbol.Variable { label = "written.quant"; _ }, _) :: _, _, _) -> true
  | _ -> false

let find_guarded_capability (check : Check.t) code =
  match check.guarded_by with
  | Some _ as capability -> capability
  | None -> (
      match (Check.obligation check, code) with
      | (Precondition_may_use { capability; _ } | Uses_where_ruled_out { capability; _ }), _ ->
          Some capability
      | _, (Diagnostic.Code.Overflow | Division | Shift) -> Some (Types.Built_in Panic)
      | _, Termination -> Some (Types.Built_in Run_forever)
      | _ -> None)

let sanitize_definition_triggers ~drop_untriggered symbols (term : Logic.term) : Logic.term =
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
  let covers_all vars triggers =
    triggers <> []
    && List.for_all (fun (var, _) -> List.exists (Logic.mentions [ var ]) triggers) vars
  in
  let rec walk ~drop_untriggered = function
    | Logic.Forall (vars, triggers, body) ->
        let body = walk ~drop_untriggered:false body in
        if triggers <> [] && List.exists has_defined triggers then
          let sanitized = List.filter_map (rewrite_trigger body) triggers in
          if covers_all vars sanitized then Logic.Forall (vars, sanitized, body)
          else if drop_untriggered then Logic.Boolean true
          else Logic.Forall (vars, [], body)
        else if
          drop_untriggered && triggers = [] && has_defined body && not (has_non_defined_apply body)
        then Logic.Boolean true
        else Logic.Forall (vars, triggers, body)
    | term -> Logic.map_children (walk ~drop_untriggered:false) term
  in
  walk ~drop_untriggered term

let is_trivially_valid = function
  | Logic.Boolean true
  | Logic.Operation (Implies, [ Logic.Boolean false; _ ])
  | Logic.Operation (Implies, [ _; Logic.Boolean true ]) ->
      true
  | _ -> false

let build_obligation (sink : sink) ~substitution ~only_conditional ~path_condition (check : Check.t)
    : check_outcome =
  let env = sink.env and symbols = sink.symbols and axioms = sink.axioms in
  let code = Catalog.Prover_description.find_code (Check.obligation check) in
  let guarded = find_guarded_capability check code in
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
    if check.holds_when <> [] then
      match Conditions.decide env ~substitution check.holds_when with
      | Elsewhere _ -> `Inapplicable
      | Always when is_skipped_by_ruled_out || only_conditional -> `Skipped
      | Always -> `Active []
      | In_run _ when is_skipped_by_ruled_out -> `Skipped
      | In_run condition -> `Active condition
    else if is_skipped_by_ruled_out || (only_conditional && not is_new_in_conditional) then `Skipped
    else `Active env.condition
  in
  match obligation_condition with
  | `Inapplicable -> Inapplicable
  | `Skipped -> Skipped
  | `Active instance_condition ->
      let condition, local_facts =
        match check.kind with
        | By_bit_vector { isolated_facts; _ } -> (Logic.Boolean true, isolated_facts)
        | In_context _ | By_evaluation _ | Cost_promise _ -> (path_condition, List.rev sink.facts)
      in
      let has_evaluated_assertion =
        List.exists
          (function Logic.Constant (Logic.Symbol.Evaluated (Assertion _), _) -> true | _ -> false)
          (Symbols.list_declarations symbols)
      in
      let can_skip_trivial =
        code <> Diagnostic.Code.Ensures
        && (match check.kind with
          | In_context _ | By_bit_vector _ | Cost_promise _ -> true
          | By_evaluation _ -> false)
        && not has_evaluated_assertion
      in
      let enriched_goal = Axioms.add_quantifier_facts axioms check.goal in
      let initial_goal = Logic.( ==> ) condition enriched_goal in
      let may_report_unstated_costs =
        match check.kind with
        | Cost_promise _ -> true
        | In_context _ | By_evaluation _ | By_bit_vector _ -> false
      in
      if can_skip_trivial && (not may_report_unstated_costs) && is_trivially_valid initial_goal then
        Skipped
      else
        let closed_axioms = Axioms.close axioms ~facts:local_facts ~goal:initial_goal in
        let obligation, effective_check_goal =
          match check.kind with
          | In_context _ | By_evaluation _ | By_bit_vector _ ->
              (Check.obligation check, enriched_goal)
          | Cost_promise { promise; spent; amount } -> (
              let amount_unbounded = Axioms.list_unbounded_method_costs axioms amount in
              match
                List.filter
                  (fun unbounded -> not (List.mem unbounded amount_unbounded))
                  (Axioms.list_unbounded_method_costs axioms spent)
              with
              | [] -> (Check.obligation check, enriched_goal)
              | unstated -> (Cost_promise { promise; unstated }, Logic.Boolean false))
        in
        let goal = Logic.( ==> ) condition effective_check_goal in
        if can_skip_trivial && is_trivially_valid goal then Skipped
        else
          let sanitize ~drop_untriggered = sanitize_definition_triggers ~drop_untriggered symbols in
          let raw_query : Logic.query =
            {
              declarations = Symbols.list_declarations symbols;
              facts =
                List.filter_map
                  (fun axiom ->
                    match sanitize ~drop_untriggered:true axiom with
                    | Logic.Boolean true -> None
                    | sanitized -> Some sanitized)
                  closed_axioms
                @ List.map (sanitize ~drop_untriggered:false) local_facts;
              goal = sanitize ~drop_untriggered:false goal;
            }
          in
          let prepared =
            if Check.is_by_bit_vector check then Bit_vector.expand_query raw_query else raw_query
          in
          let pruned =
            Logic.declare_derived ~find_signature:Signatures.find_signature
              ~list_constructors:(Encoding.list_constructors env)
              (Logic.prune ~find_signature:Signatures.find_signature prepared)
          in
          Emitted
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
                    let refuted =
                      sanitize ~drop_untriggered:false
                        (Logic.( ==> ) condition (Logic.not_ effective_check_goal))
                    in
                    Some
                      (if Check.is_by_bit_vector check then Bit_vector.expand_term refuted
                       else refuted));
            }

let assume_raw sink = function
  | Logic.Boolean true -> ()
  | fact -> (
      sink.facts <- fact :: sink.facts;
      match sink.mode with
      | Collect collector -> collector.assumptions <- fact :: collector.assumptions
      | Emit _ -> ())

let assume sink ~under fact = assume_raw sink (Check.imply under fact)
let assumes sink ~under facts = List.iter (assume sink ~under) facts

let note sink (item : Check.note) =
  (match item with Check.Hole _ -> sink.saw_hole <- true | _ -> ());
  Axioms.register_note sink.axioms item

let notes sink items = List.iter (note sink) items

let rewrite_cited sink (check : Check.t) =
  match sink.cited_key with
  | None -> Some check
  | Some cited_key -> (
      match Check.obligation check with
      | Assertion_may_fail _ -> None
      | _ ->
          let cited =
            match (check.cited, check.location) with
            | Some _, _ -> check.cited
            | None, Obligation.Node origin -> Some (cited_key, origin)
            | None, Whole_definition -> None
          in
          Some { check with cited; location = Whole_definition })

let assumed_after_check (check : Check.t) =
  let goal_part =
    if
      (not (Check.is_by_bit_vector check))
      && check.goal <> Logic.Boolean true && check.goal <> Logic.Boolean false
    then [ check.goal ]
    else []
  in
  goal_part @ check.assumed

let assert_ sink ~under check =
  match rewrite_cited sink check with
  | None -> ()
  | Some check -> (
      let effective_under = Check.conjoin sink.guard under in
      match sink.mode with
      | Emit state -> (
          let outcome =
            build_obligation sink ~substitution:state.substitution
              ~only_conditional:state.only_conditional ~path_condition:effective_under check
          in
          (match outcome with
          | Emitted obligation -> state.obligations <- obligation :: state.obligations
          | Skipped | Inapplicable -> ());
          match outcome with
          | Emitted _ -> assumes sink ~under (assumed_after_check check)
          | Skipped when check.goal <> Logic.Boolean false ->
              assumes sink ~under (assumed_after_check check)
          | Skipped | Inapplicable -> ())
      | Collect collector ->
          let closed =
            if Check.is_by_bit_vector check then check
            else
              let premise =
                Logic.conjunction
                  (List.rev
                     (if effective_under = Logic.Boolean true then sink.facts
                      else effective_under :: sink.facts))
              in
              { check with goal = Check.imply premise check.goal }
          in
          collector.checks <- closed :: collector.checks;
          if collector.assume_asserts && check.holds_when = [] then
            assumes sink ~under (assumed_after_check check))

let asserts sink ~under checks = List.iter (assert_ sink ~under) checks

let emit_evaluated sink ~under (ev : Check.evaluated) =
  notes sink ev.notes;
  asserts sink ~under ev.checks;
  assumes sink ~under ev.assumptions

let scoped_under sink guard fn =
  let saved_facts = sink.facts and saved_guard = sink.guard in
  let saved_assumptions =
    match sink.mode with Collect collector -> Some collector.assumptions | Emit _ -> None
  in
  sink.guard <- Check.conjoin sink.guard guard;
  Fun.protect
    ~finally:(fun () ->
      sink.facts <- saved_facts;
      sink.guard <- saved_guard;
      match (sink.mode, saved_assumptions) with
      | Collect collector, Some saved -> collector.assumptions <- saved
      | _ -> ())
    fn

let scoped sink fn = scoped_under sink (Logic.Boolean true) fn

let collect sink ?(assume_asserts = false) fn =
  let saved_mode = sink.mode and saved_facts = sink.facts and saved_guard = sink.guard in
  let collector = { assume_asserts; checks = []; assumptions = [] } in
  sink.mode <- Collect collector;
  sink.facts <- [];
  sink.guard <- Logic.Boolean true;
  let result =
    Fun.protect
      ~finally:(fun () ->
        sink.mode <- saved_mode;
        sink.facts <- saved_facts;
        sink.guard <- saved_guard)
      fn
  in
  (List.rev collector.assumptions, List.rev collector.checks, result)

let with_cited_key sink key fn =
  let saved = sink.cited_key in
  sink.cited_key <- Some key;
  Fun.protect ~finally:(fun () -> sink.cited_key <- saved) fn

let with_hole_check sink fn =
  let saved = sink.saw_hole in
  sink.saw_hole <- false;
  let result =
    Fun.protect
      ~finally:(fun () -> sink.saw_hole <- saved || sink.saw_hole)
      (fun () ->
        let value = fn () in
        (sink.saw_hole, value))
  in
  result

let mark sink = List.length sink.facts

let facts_since sink start =
  let count = List.length sink.facts - start in
  let rec take acc remaining = function
    | _ when remaining <= 0 -> acc
    | [] -> acc
    | fact :: rest -> take (fact :: acc) (remaining - 1) rest
  in
  take [] count sink.facts

let collected_assumptions sink =
  match sink.mode with Collect collector -> List.rev collector.assumptions | Emit _ -> []

let finish sink =
  let obligations =
    match sink.mode with Emit state -> List.rev state.obligations | Collect _ -> []
  in
  ( {
      Obligation.obligations;
      holes = Axioms.list_holes sink.axioms;
      evaluated_constants = Axioms.list_evaluated_constants sink.axioms;
    },
    Axioms.list_undecided sink.axioms )
