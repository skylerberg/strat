type ranked_value = { position : int; type_ : Types.ty; value : Logic.term }

type t = {
  env : Env.t;
  symbols : Symbols.t;
  axioms : Axioms.t;
  hooks : State.lower_hooks;
  lambda_costs : State.lambda_costs;
  source : Env.source;
  substitution : Types.substitution;
  allows_run_forever : bool;
  entry_measures : (Logic.term list * Catalog.Prover.quoted list) option;
  entry_ranks : ranked_value list;
  verdict : Mir.Size_change.verdict Lazy.t;
  reached_calls : (Core.origin * Path.t) list ref;
}

let is_datatype (ty : Types.ty) =
  match Types.strip_view ty with
  | Types.Named _ as named -> Types.find_builtin named = None
  | _ -> false

let rec pair_measures before after =
  match (before, after) with
  | entry :: before_rest, called :: after_rest ->
      let rest_before, rest_after = pair_measures before_rest after_rest in
      (entry :: rest_before, called :: rest_after)
  | _ -> ([], [])

let find_decreases_clauses (env : Env.t) (definition : Callee.definition)
    (contract : Contracts.contract) =
  let filter_active (clauses : Contracts.clauses) =
    let sub = definition.substitution_of clauses in
    let active =
      List.filter_map
        (fun (formula : Mir.formula) ->
          match Conditions.decide env ~substitution:sub formula.holds_when with
          | Always | In_run _ -> Some formula
          | Elsewhere _ -> None)
        clauses.decreases
    in
    if active = [] then None else Some ({ clauses with decreases = active }, sub)
  in
  match filter_active contract.callee_clauses with
  | Some result -> Some result
  | None -> Option.bind contract.trait_clauses filter_active

let compute_rank (ranks : ranked_value list) (component : Mir.Size_change.component) =
  match component with
  | Level level -> Some (Logic.int level)
  | Largest_rank positions -> (
      let matched =
        List.map
          (fun position ->
            List.find_opt (fun (rank : ranked_value) -> rank.position = position) ranks)
          positions
      in
      if List.exists Option.is_none matched then None
      else
        match
          List.map
            (fun (rank : ranked_value) ->
              Encoding.make_rank_term (Types.erase_views rank.type_) rank.value)
            (List.filter_map Fun.id matched)
        with
        | [] -> Some (Logic.int 0)
        | first :: rest -> Some (Logic.add (Logic.int 1) (List.fold_left Logic.larger first rest)))

let rec compare_ranks before after =
  match (before, after) with
  | Logic.Integer earlier :: before_rest, Logic.Integer later :: after_rest ->
      if Z.lt later earlier then Some (Logic.Boolean true)
      else if Z.gt later earlier then None
      else compare_ranks before_rest after_rest
  | [], [] -> None
  | before, after -> Some (Logic.decreases_lexicographically before after)

let find_ranked_premise termination (clauses : Contracts.clauses) ~callee ~substitution ~inputs =
  let env = termination.env in
  let compute path ranks ranking =
    Option.bind
      (Option.map snd (List.find_opt (fun (member, _) -> Path.equal member path) ranking))
      (fun components ->
        let computed = List.map (compute_rank ranks) components in
        if List.exists Option.is_none computed then None else Some (List.filter_map Fun.id computed))
  in
  let callee_ranks =
    List.concat
      (List.mapi
         (fun position (parameter : Mir.parameter) ->
           let ty = Encoding.substitute_type env substitution parameter.type_ in
           match List.nth_opt inputs position with
           | Some value when is_datatype ty -> [ { position; type_ = ty; value } ]
           | _ -> [])
         clauses.parameters)
  in
  Option.bind (Lazy.force termination.verdict).ranking (fun ranking ->
      match
        (compute env.node termination.entry_ranks ranking, compute callee callee_ranks ranking)
      with
      | Some before, Some after -> compare_ranks before after
      | _ -> None)

let find_induction_premise_for termination ~callee (clauses : Contracts.clauses) ~substitution
    ~inputs =
  let env = termination.env in
  let callee_decreases =
    List.filter
      (fun (formula : Mir.formula) ->
        match Conditions.decide env ~substitution formula.holds_when with
        | Always | In_run _ -> true
        | Elsewhere _ -> false)
      clauses.decreases
  in
  match (termination.entry_measures, callee_decreases) with
  | None, [] when env.terminates ->
      find_ranked_premise termination clauses ~callee ~substitution ~inputs
  | Some (before_terms, _), (_ :: _ as after_formulas) -> (
      let entries = List.mapi (fun position term -> (position, term)) inputs in
      let sink = Obligations.create_collector env termination.symbols termination.axioms in
      let base_state =
        State.create ~sink ~hooks:termination.hooks ~lambda_costs:termination.lambda_costs
          ~source:termination.source ~substitution:termination.substitution ()
      in
      let clause_state =
        State.bind_clauses base_state clauses ~substitution ~entries ~exits:[] ~result:None ()
      in
      try
        let after_terms =
          List.map
            (fun (formula : Mir.formula) ->
              let term =
                State.eval_formula clause_state ~emit_checks:false ~in_axiom:true formula
              in
              let ty = Encoding.substitute_type env substitution formula.type_ in
              Encoding.make_rank_term ty term)
            after_formulas
        in
        let before, after = pair_measures before_terms after_terms in
        Some (Logic.decreases_lexicographically before after)
      with Env.Unsupported _ -> None)
  | None, _ | Some _, [] -> None

let emit_call_without_decrease (state : State.t) location (termination : t)
    (unproved : Mir.Size_change.call) =
  let callee =
    match unproved.passage with
    | Direct_call | Function_value _ -> Some unproved.callee
    | Dictionary _ -> None
  in
  State.assert_ state
    (Check.make location
       (Recursion_without_smaller_part
          {
            call = { at = location; callee };
            passage = unproved.passage;
            is_self_call = Path.equal unproved.callee termination.env.node;
          })
       (Logic.Boolean false))

let is_rejected_at_its_call (env : Env.t) (call : Mir.Size_change.call) =
  match env.lookups.mir.find_form_origin call.callee with
  | Some (Inherited _, _) -> true
  | Some (Written _, _) | None -> false

let check_size_change ?fallback_origin termination (state : State.t) location ~origin ~callee =
  let env = termination.env in
  let matches_origin unproved_origin =
    unproved_origin = origin
    || match fallback_origin with Some fallback -> unproved_origin = fallback | None -> false
  in
  if env.terminates && Option.is_none termination.entry_measures then
    let verdict = Lazy.force termination.verdict in
    let reached = !(termination.reached_calls) in
    match
      List.find_opt
        (fun (unproved : Mir.Size_change.call) ->
          Path.equal unproved.caller env.node
          && matches_origin unproved.origin && Path.equal unproved.callee callee
          && (not (List.mem (unproved.origin, callee) reached))
          && not (is_rejected_at_its_call env unproved))
        verdict.calls_without_decrease
    with
    | Some unproved ->
        termination.reached_calls := (unproved.origin, callee) :: reached;
        emit_call_without_decrease state location termination unproved
    | None -> ()

let check_call termination (state : State.t) ~origin ?fallback_origin (callee : Callee.t)
    (entries : (int * Logic.term) list) =
  let env = termination.env in
  let location = Env.locate env state.source origin in
  let callee_path =
    match callee.target with Callee.Definition definition -> Some definition.path | _ -> None
  in
  let call_info : Catalog.Prover.call = { at = location; callee = callee_path } in
  match callee.target with
  | Callee.Definition definition when Env.is_in_recursion_group env definition.path -> (
      let impl_rejection =
        if not env.terminates then None
        else
          match env.lookups.mir.find_form_origin definition.path with
          | Some (Inherited _, _) -> Some Catalog.Prover.Inherits
          | Some (Written _, _) | None -> None
      in
      match impl_rejection with
      | Some impl ->
          State.assert_ state
            (Check.make location
               (Recursion_through_impl
                  { call = { at = location; callee = Some definition.path }; impl })
               (Logic.Boolean false))
      | None -> (
          let callee_decreases =
            Option.bind definition.contract (find_decreases_clauses env definition)
          in
          let is_self_call = Path.equal env.node definition.path in
          match (termination.entry_measures, callee_decreases) with
          | Some (before_terms, before_quotes), Some (callee_clauses, callee_sub) ->
              let clause_state =
                State.bind_clauses { state with termination = None } callee_clauses
                  ~substitution:callee_sub ~entries ~exits:[] ~result:None ()
              in
              let after_terms =
                List.map
                  (fun (formula : Mir.formula) ->
                    let term = State.eval_formula clause_state ~emit_checks:true formula in
                    let ty = Encoding.substitute_type env callee_sub formula.type_ in
                    Encoding.make_rank_term ty term)
                  callee_clauses.decreases
              in
              let before, after = pair_measures before_terms after_terms in
              let goal = Logic.decreases_lexicographically before after in
              State.assert_ state
                (Check.make location
                   (Measure_may_not_decrease
                      { call = { at = location; callee = None }; measures = before_quotes })
                   goal)
          | Some _, None ->
              if env.terminates || not (Types.may_use (Built_in Run_forever) callee.uses) then
                State.assert_ state
                  (Check.make location
                     (Recursion_may_not_end { call = call_info; is_self_call })
                     (Logic.Boolean false))
          | None, Some _ ->
              if env.terminates then
                State.assert_ state
                  (Check.make location
                     (Recursion_may_not_end { call = call_info; is_self_call })
                     (Logic.Boolean false))
          | None, None ->
              if not termination.allows_run_forever then
                check_size_change ?fallback_origin termination state location ~origin
                  ~callee:definition.path))
  | _ -> ()

let create (entry_state : State.t) ~parameters ~decreases =
  let env = entry_state.env in
  let allows_run_forever = not env.terminates in
  let active_decreases =
    List.filter_map
      (fun (formula : Mir.formula) ->
        match Conditions.decide env ~substitution:entry_state.substitution formula.holds_when with
        | Always | In_run _ -> Some formula
        | Elsewhere (Some undecided) ->
            State.note entry_state (Check.Undecided undecided);
            None
        | Elsewhere None -> None)
      decreases
  in
  let entry_assumes, entry_checks, entry_measures =
    match active_decreases with
    | [] -> ([], [], None)
    | formulas ->
        let assumes, checks, pairs =
          State.collect entry_state ~assume_asserts:false (fun collected ->
              List.map
                (fun (formula : Mir.formula) ->
                  let term = State.eval_formula collected ~emit_checks:true formula in
                  let ty = Encoding.substitute_type env entry_state.substitution formula.type_ in
                  let ranked = Encoding.make_rank_term ty term in
                  (ranked, Env.quote entry_state.source formula.origin))
                formulas)
        in
        (assumes, checks, Some (List.map fst pairs, List.map snd pairs))
  in
  let emit_entry_checks (target_state : State.t) =
    State.assumes target_state entry_assumes;
    State.asserts target_state entry_checks
  in
  let entry_ranks =
    List.concat
      (List.mapi
         (fun position (parameter : Mir.parameter) ->
           let ty = Encoding.substitute_type env entry_state.substitution parameter.type_ in
           if not (is_datatype ty) then []
           else
             match Locals.find_opt (Locals.Core_local parameter.local) entry_state.old_locals with
             | Some value -> [ { position; type_ = ty; value } ]
             | None -> [])
         parameters)
  in
  let verdict = lazy (env.lookups.find_termination env.node) in
  let termination =
    {
      env;
      symbols = Obligations.symbols entry_state.sink;
      axioms = Obligations.axioms entry_state.sink;
      hooks = entry_state.hooks;
      lambda_costs = entry_state.lambda_costs;
      source = entry_state.source;
      substitution = entry_state.substitution;
      allows_run_forever;
      entry_measures;
      entry_ranks;
      verdict;
      reached_calls = ref [];
    }
  in
  let termination_hooks : State.termination_hooks =
    { allows_run_forever; check_call = check_call termination }
  in
  let find_induction_premise = find_induction_premise_for termination in
  (termination, termination_hooks, find_induction_premise, emit_entry_checks)

let check_body termination (state : State.t) (code : Mir.t) =
  let env = termination.env in
  if env.terminates then (
    Mir.iter_code
      (fun (statement : Mir.statement) ->
        let location = Env.locate env termination.source statement.origin in
        let edges =
          Mir.Call_edges.list_statement_edges env.lookups.interface termination.substitution
            statement
        in
        List.iter
          (function
            | Mir.Call_edges.Calls _ -> ()
            | Mir.Call_edges.Passes { argument; code } ->
                let recursive =
                  List.filter
                    (fun target ->
                      Env.is_in_recursion_group env target
                      &&
                      match argument with
                      | Handler -> true
                      | Dictionary | Function_value _ -> Option.is_some termination.entry_measures)
                    code
                in
                (match argument with
                | Dictionary | Function_value _ ->
                    let call_origin = Mir.Call_edges.locate_call statement in
                    List.iter
                      (fun callee ->
                        check_size_change termination state location ~origin:call_origin ~callee)
                      code
                | Handler -> ());
                (match argument with
                | Function_value path when List.exists (Path.equal path) recursive ->
                    State.assert_ state
                      (Check.make location (Recursion_through_argument (Function_value path))
                         (Logic.Boolean false))
                | Function_value _ | Dictionary | Handler -> ());
                List.iter
                  (fun owner ->
                    let reason : Catalog.Prover.higher_order_recursion =
                      match argument with
                      | Dictionary ->
                          Dictionary_through_call { call = { at = location; callee = None }; owner }
                      | Function_value path -> Dictionary_through_name { path; owner }
                      | Handler -> Handler owner
                    in
                    State.assert_ state
                      (Check.make location (Recursion_through_argument reason) (Logic.Boolean false)))
                  (List.sort_uniq Path.compare
                     (List.filter_map
                        (fun (node : Path.t) ->
                          match node with Path.Method { owner; _ } -> Some owner | _ -> None)
                        recursive)))
          edges)
      code;
    if Option.is_none termination.entry_measures then
      let verdict = Lazy.force termination.verdict in
      let reached = !(termination.reached_calls) in
      List.iter
        (fun (unproved : Mir.Size_change.call) ->
          if
            Path.equal unproved.caller env.node
            && (not (List.mem (unproved.origin, unproved.callee) reached))
            && not (is_rejected_at_its_call env unproved)
          then
            let location = Env.locate env termination.source unproved.origin in
            emit_call_without_decrease state location termination unproved)
        verdict.calls_without_decrease)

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

let find_induction_bound (env : Env.t) (values : (Types.ty * Logic.term) list) =
  if env.inductive_heads = [] then None
  else
    let ranks =
      List.filter_map
        (fun (ty, term) ->
          match
            Mir.Size_change.classify_holding env.lookups.interface ~heads:env.inductive_heads ty
          with
          | Whole | Within -> Some (Encoding.make_rank_term (Types.erase_views ty) term)
          | Absent | Consumed | Out_of_reach _ -> None)
        values
    in
    match ranks with [] -> None | first :: rest -> Some (List.fold_left Logic.larger first rest)
