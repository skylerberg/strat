type t = {
  theory : Theory.t;
  source : Env.source;
  path : Path.t;
  substitution : Types.substitution;
  recursion_group : Path.t list;
  allows_run_forever : bool;
  ruled_out_run_forever : (Logic.term * Catalog.Prover.quoted list) list;
  entry_measures : (Logic.term list * Catalog.Prover.quoted list) option;
  verdict : Mir.Size_change.verdict Lazy.t;
}

let has_unconditional_run_forever (capabilities : Types.capability_set) =
  List.exists
    (function Types.Built_in Language.Builtin_capability.Run_forever -> true | _ -> false)
    (Types.list_capabilities capabilities)

let create theory ~source ~path ~substitution ~entry_store ~decreases ~conditional_uses =
  let env = Theory.env theory in
  let recursion_group = env.lookups.list_recursion_group path in
  let spec_ctx = Store.to_spec_context theory ~source ~substitution entry_store in
  let ruled_out_vc, ruled_out_run_forever =
    List.fold_left
      (fun (vc, acc) (conditional : Mir.conditional_use) ->
        match conditional.capability with
        | Types.Built_in Language.Builtin_capability.Run_forever ->
            let evals =
              List.map
                (fun (req : Mir.requirement) -> (req, Spec.eval spec_ctx req.clause))
                conditional.unless
            in
            let cond_vc =
              List.concat_map
                (fun (_, (ev : Spec.evaluated)) ->
                  Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions)
                evals
            in
            let term =
              Logic.conjunction (List.map (fun (_, (ev : Spec.evaluated)) -> ev.term) evals)
            in
            let quotes =
              List.map
                (fun ((req : Mir.requirement), _) -> Env.quote source req.clause.origin)
                evals
            in
            (vc @ cond_vc, acc @ [ (term, quotes) ])
        | _ -> (vc, acc))
      ([], []) conditional_uses
  in
  let allows_run_forever =
    has_unconditional_run_forever env.available && ruled_out_run_forever = []
  in
  let measure_vc, entry_measures =
    match decreases with
    | [] -> ([], None)
    | formulas ->
        let evals =
          List.map
            (fun (formula : Mir.formula) ->
              let ev = Spec.eval spec_ctx formula in
              let ty = Encoding.substitute_type env substitution formula.type_ in
              let ranked = Theory.make_rank theory ty ev.term in
              (ev, ranked, Env.quote source formula.origin))
            formulas
        in
        let vc =
          List.concat_map
            (fun ((ev : Spec.evaluated), _, _) ->
              Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions)
            evals
        in
        let terms = List.map (fun (_, ranked, _) -> ranked) evals in
        let quotes = List.map (fun (_, _, quote) -> quote) evals in
        (vc, Some (terms, quotes))
  in
  let verdict = lazy (env.lookups.find_termination path) in
  ( ruled_out_vc @ measure_vc,
    {
      theory;
      source;
      path;
      substitution;
      recursion_group;
      allows_run_forever;
      ruled_out_run_forever;
      entry_measures;
      verdict;
    } )

let allows_run_forever termination = termination.allows_run_forever
let ruled_out_run_forever termination = termination.ruled_out_run_forever

let bind_callee_context theory (clauses : Contracts.clauses) ~substitution
    (values : Calls.passed list) =
  let env = Theory.env theory in
  let entries = List.map (fun (passed : Calls.passed) -> (passed.position, passed.term)) values in
  let self = ref None in
  let self_type = ref None in
  let locals, types =
    List.fold_left
      (fun (locals, types) (position, (parameter : Mir.parameter)) ->
        let ty = Encoding.substitute_type env substitution parameter.type_ in
        let value = List.assoc_opt position entries in
        match parameter.local with
        | Self ->
            self := value;
            self_type := Some ty;
            (locals, types)
        | local ->
            let key = Locals.Core_local local in
            let locals = Option.fold ~none:locals ~some:(fun t -> Locals.add key t locals) value in
            (locals, Locals.add key ty types))
      (Locals.empty, Locals.empty)
      (List.mapi (fun index parameter -> (index, parameter)) clauses.parameters)
  in
  {
    Spec.theory;
    source = clauses.callee;
    substitution;
    locals;
    types;
    old_locals = locals;
    self = !self;
    old_self = !self;
    self_type = !self_type;
    result = None;
    final_result = None;
    visited = None;
    lambdas = [||];
    binders = [];
    holds_when = [];
  }

let find_decreases_clauses (contract : Contracts.contract) =
  if contract.callee_clauses.decreases <> [] then Some contract.callee_clauses
  else
    match contract.trait_clauses with
    | Some trait_clauses when trait_clauses.decreases <> [] -> Some trait_clauses
    | _ -> None

let check_call termination ~origin (callee : Callee.t) (values : Calls.passed list) =
  let env = Theory.env termination.theory in
  let location = Env.locate env termination.source origin in
  let callee_path =
    match callee.target with Callee.Definition definition -> Some definition.path | _ -> None
  in
  let call_info : Catalog.Prover.call = { at = location; callee = callee_path } in
  let ruled_out_vc =
    if has_unconditional_run_forever callee.uses && termination.ruled_out_run_forever <> [] then
      List.concat_map
        (fun (cond_term, condition) ->
          Vc.assert_check
            (Vc.make_check location
               (Uses_where_ruled_out
                  {
                    capability = Types.Built_in Language.Builtin_capability.Run_forever;
                    call = call_info;
                    condition;
                  })
               (Logic.not_ cond_term)))
        termination.ruled_out_run_forever
    else []
  in
  let recursion_vc =
    if termination.allows_run_forever then []
    else
      match callee.target with
      | Callee.Definition definition
        when List.exists (Path.equal definition.path) termination.recursion_group -> (
          let callee_decreases = Option.bind definition.contract find_decreases_clauses in
          let is_self_call = Path.equal termination.path definition.path in
          match (termination.entry_measures, callee_decreases) with
          | Some (before_terms, before_quotes), Some callee_clauses
            when List.length before_terms = List.length callee_clauses.decreases ->
              let callee_sub = definition.substitution_of callee_clauses in
              let ctx =
                bind_callee_context termination.theory callee_clauses ~substitution:callee_sub
                  values
              in
              let evals =
                List.map
                  (fun (formula : Mir.formula) ->
                    let ev = Spec.eval ctx formula in
                    let ty = Encoding.substitute_type env callee_sub formula.type_ in
                    (ev, Theory.make_rank termination.theory ty ev.term))
                  callee_clauses.decreases
              in
              let prep_vc =
                List.concat_map
                  (fun ((ev : Spec.evaluated), _) ->
                    Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions)
                  evals
              in
              let after_terms = List.map snd evals in
              let goal = Logic.decreases_lexicographically before_terms after_terms in
              prep_vc
              @ Vc.assert_check
                  (Vc.make_check location
                     (Measure_may_not_decrease { call = call_info; measures = before_quotes })
                     goal)
          | Some _, _ | None, Some _ ->
              Vc.assert_check
                (Vc.make_check location
                   (Uncompared_recursion { call = call_info })
                   (Logic.Boolean false))
          | None, None -> (
              let verdict = Lazy.force termination.verdict in
              match
                List.find_opt
                  (fun (unproved : Mir.Size_change.call) ->
                    Path.equal unproved.caller termination.path
                    && unproved.origin = origin
                    && Path.equal unproved.callee definition.path)
                  verdict.calls_without_decrease
              with
              | None -> []
              | Some unproved ->
                  let obligation : Catalog.Prover.obligation =
                    match unproved.passage with
                    | Direct_call when Option.is_none verdict.ranking ->
                        Recursion_may_not_end { call = call_info; is_self_call }
                    | passage ->
                        Recursion_without_smaller_part { call = call_info; passage; is_self_call }
                  in
                  Vc.assert_check (Vc.make_check location obligation (Logic.Boolean false))))
      | _ -> []
  in
  ruled_out_vc @ recursion_vc

let check_body termination (body : Mir.body) =
  if termination.allows_run_forever then []
  else
    let env = Theory.env termination.theory in
    match termination.entry_measures with
    | Some _ ->
        let checks = ref [] in
        let rec scan_statements statements = List.iter scan_statement statements
        and scan_statement (statement : Mir.statement) =
          let edges =
            Mir.Call_edges.list_statement_edges env.lookups.interface termination.substitution
              statement
          in
          List.iter
            (function
              | Mir.Call_edges.Calls _ -> ()
              | Mir.Call_edges.Passes { argument; code } ->
                  if
                    List.exists
                      (fun callee -> List.exists (Path.equal callee) termination.recursion_group)
                      code
                  then
                    let location = Env.locate env termination.source statement.origin in
                    let reason : Catalog.Prover.higher_order_recursion =
                      match argument with
                      | Function_value path -> Function_value path
                      | Handler -> Handler termination.path
                      | Dictionary ->
                          Dictionary_through_call
                            { call = { at = location; callee = None }; owner = List.hd code }
                    in
                    checks :=
                      Vc.assert_check
                        (Vc.make_check location (Recursion_through_argument reason)
                           (Logic.Boolean false))
                      @ !checks)
            edges;
          match statement.kind with
          | Basic _ | Jump _ -> ()
          | Choose { choice = Conditional { condition; then_; else_ }; _ } ->
              scan_statements condition.statements;
              scan_statements then_.statements;
              scan_statements else_.statements
          | Choose { choice = Connective { left; right; _ }; _ } ->
              scan_statements left.statements;
              scan_statements right.statements
          | Choose { choice = Cases cases; _ } ->
              List.iter
                (fun (case : Mir.case) ->
                  scan_statements case.tests.statements;
                  Option.iter
                    (fun (guard : Mir.block) -> scan_statements guard.statements)
                    case.guard;
                  scan_statements case.value.statements)
                cases
          | Assert_by_bit_vector { code; _ } -> scan_statements code.statements
          | While { condition; body; failed; _ } ->
              scan_statements condition.statements;
              scan_statements body.statements;
              scan_statements failed
          | For { bindings; body; _ } ->
              scan_statements bindings.statements;
              scan_statements body.statements
          | Fork { branches; _ } ->
              List.iter (fun (branch : Mir.block) -> scan_statements branch.statements) branches
          | Provide { body; _ } -> scan_statements body.statements
          | Resume { exits; _ } ->
              List.iter
                (fun (exit : Mir.early_exit) -> scan_statements exit.resumed.statements)
                exits
          | Yield _ -> ()
        in
        scan_statements body.code.statements;
        !checks
    | None ->
        let verdict = Lazy.force termination.verdict in
        List.concat_map
          (fun (unproved : Mir.Size_change.call) ->
            if not (Path.equal unproved.caller termination.path) then []
            else
              match unproved.passage with
              | Direct_call -> []
              | Dictionary _ | Function_value _ ->
                  let location = Env.locate env termination.source unproved.origin in
                  let call_info : Catalog.Prover.call =
                    { at = location; callee = Some unproved.callee }
                  in
                  Vc.assert_check
                    (Vc.make_check location
                       (Recursion_without_smaller_part
                          {
                            call = call_info;
                            passage = unproved.passage;
                            is_self_call = Path.equal termination.path unproved.callee;
                          })
                       (Logic.Boolean false)))
          verdict.calls_without_decrease

let make_compared_measure (comparison : Language.Comparison.t) left right =
  match comparison with
  | Less -> Some (Logic.subtract right left)
  | Less_equal -> Some (Logic.add (Logic.subtract right left) (Logic.int 1))
  | Greater -> Some (Logic.subtract left right)
  | Greater_equal -> Some (Logic.add (Logic.subtract left right) (Logic.int 1))
  | Not_equal ->
      Some
        (Logic.ite (Logic.less_equal left right) (Logic.subtract right left)
           (Logic.subtract left right))
  | Equal -> None
