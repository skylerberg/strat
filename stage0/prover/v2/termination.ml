type ranked_value = { position : int; type_ : Types.ty; value : Logic.term }

type t = {
  theory : Theory.t;
  source : Env.source;
  substitution : Types.substitution;
  allows_run_forever : bool;
  ruled_out_run_forever : (Logic.term * Catalog.Prover.quoted list) list;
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

let bind_callee_context theory (clauses : Contracts.clauses) ~substitution
    (entries : (int * Logic.term) list) =
  let env = Theory.env theory in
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
            let locals =
              Option.fold ~none:locals ~some:(fun term -> Locals.add key term locals) value
            in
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
    evaluating_requires = [];
  }

let find_decreases_clauses (env : Env.t) (definition : Callee.definition)
    (contract : Contracts.contract) =
  let keep_decreases (clauses : Contracts.clauses) =
    let sub = definition.substitution_of clauses in
    let kept =
      List.filter_map
        (fun (formula : Mir.formula) ->
          match Conditions.decide env ~substitution:sub formula.holds_when with
          | Always | In_run _ -> Some formula
          | Elsewhere _ -> None)
        clauses.decreases
    in
    if kept = [] then None else Some ({ clauses with decreases = kept }, sub)
  in
  match keep_decreases contract.callee_clauses with
  | Some result -> Some result
  | None -> Option.bind contract.trait_clauses keep_decreases

let compute_rank theory (ranks : ranked_value list) (component : Mir.Size_change.component) =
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
              Theory.make_rank theory (Types.erase_views rank.type_) rank.value)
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
  let env = Theory.env termination.theory in
  let compute path ranks ranking =
    Option.bind
      (Option.map snd (List.find_opt (fun (member, _) -> Path.equal member path) ranking))
      (fun components ->
        let computed = List.map (compute_rank termination.theory ranks) components in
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
  let env = Theory.env termination.theory in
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
      let ctx = bind_callee_context termination.theory clauses ~substitution entries in
      try
        let after_terms =
          List.map
            (fun (formula : Mir.formula) ->
              let ev = Spec.eval ctx formula in
              let ty = Encoding.substitute_type env substitution formula.type_ in
              Theory.make_rank termination.theory ty ev.term)
            after_formulas
        in
        let before, after = pair_measures before_terms after_terms in
        Some (Logic.decreases_lexicographically before after)
      with Env.Unsupported _ -> None)
  | None, _ | Some _, [] -> None

let oblige_call_without_decrease location (termination : t) (unproved : Mir.Size_change.call) =
  let callee =
    match unproved.passage with
    | Direct_call | Function_value _ -> Some unproved.callee
    | Dictionary _ -> None
  in
  Vc.assert_check
    (Vc.make_check location
       (Recursion_without_smaller_part
          {
            call = { at = location; callee };
            passage = unproved.passage;
            is_self_call = Path.equal unproved.callee (Theory.env termination.theory).node;
          })
       (Logic.Boolean false))

let check_size_change termination location ~origin ~callee =
  let env = Theory.env termination.theory in
  if
    env.terminates
    && Option.is_none termination.entry_measures
    && not (List.mem (origin, callee) !(termination.reached_calls))
  then
    let verdict = Lazy.force termination.verdict in
    match
      List.find_opt
        (fun (unproved : Mir.Size_change.call) ->
          Path.equal unproved.caller env.node
          && unproved.origin = origin && Path.equal unproved.callee callee)
        verdict.calls_without_decrease
    with
    | Some unproved ->
        termination.reached_calls := (origin, callee) :: !(termination.reached_calls);
        oblige_call_without_decrease location termination unproved
    | None -> []
  else []

let is_rejected_at_its_call (env : Env.t) (call : Mir.Size_change.call) =
  match env.lookups.mir.find_form_origin call.callee with
  | Some ((Derived _ | Inherited _), _) -> true
  | Some (Written _, _) | None -> false

let check_call termination ~origin (callee : Callee.t) (values : Calls.passed list) =
  let env = Theory.env termination.theory in
  let location = Env.locate env termination.source origin in
  let callee_path =
    match callee.target with Callee.Definition definition -> Some definition.path | _ -> None
  in
  let call_info : Catalog.Prover.call = { at = location; callee = callee_path } in
  let ruled_out_vc =
    if Types.may_use (Built_in Run_forever) callee.uses && termination.ruled_out_run_forever <> []
    then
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
    match callee.target with
    | Callee.Definition definition when Env.is_in_recursion_group env definition.path -> (
        let impl_rejection =
          if not env.terminates then None
          else
            match env.lookups.mir.find_form_origin definition.path with
            | Some (Derived _, _) -> Some Catalog.Prover.Derives
            | Some (Inherited _, _) -> Some Catalog.Prover.Inherits
            | Some (Written _, _) | None -> None
        in
        match impl_rejection with
        | Some impl ->
            Vc.assert_check
              (Vc.make_check location
                 (Recursion_through_impl
                    { call = { at = location; callee = Some definition.path }; impl })
                 (Logic.Boolean false))
        | None -> (
            let callee_decreases =
              Option.bind definition.contract (find_decreases_clauses env definition)
            in
            let is_self_call = Path.equal env.node definition.path in
            let entries =
              List.map (fun (passed : Calls.passed) -> (passed.position, passed.term)) values
            in
            match (termination.entry_measures, callee_decreases) with
            | Some (before_terms, before_quotes), Some (callee_clauses, callee_sub) ->
                let ctx =
                  bind_callee_context termination.theory callee_clauses ~substitution:callee_sub
                    entries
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
                let before, after = pair_measures before_terms after_terms in
                let goal = Logic.decreases_lexicographically before after in
                prep_vc
                @ Vc.assert_check
                    (Vc.make_check location
                       (Measure_may_not_decrease
                          { call = { at = location; callee = None }; measures = before_quotes })
                       goal)
            | Some _, None ->
                if env.terminates || not (Types.may_use (Built_in Run_forever) callee.uses) then
                  Vc.assert_check
                    (Vc.make_check location
                       (Recursion_may_not_end { call = call_info; is_self_call })
                       (Logic.Boolean false))
                else []
            | None, Some _ ->
                if env.terminates then
                  Vc.assert_check
                    (Vc.make_check location
                       (Recursion_may_not_end { call = call_info; is_self_call })
                       (Logic.Boolean false))
                else []
            | None, None ->
                if termination.allows_run_forever then []
                else check_size_change termination location ~origin ~callee:definition.path))
    | _ -> []
  in
  ruled_out_vc @ recursion_vc

let collect_vc_checks block =
  let rec walk acc = function
    | [] -> List.rev acc
    | Vc.Assert check :: rest -> walk (check :: acc) rest
    | Vc.Scope inner :: rest -> walk (List.rev_append (walk [] inner) acc) rest
    | Vc.Branch arms :: rest ->
        let acc =
          List.fold_left (fun acc (arm : Vc.arm) -> List.rev_append (walk [] arm.body) acc) acc arms
        in
        walk acc rest
    | (Vc.Assume _ | Vc.Guard _ | Vc.Hole _) :: rest -> walk acc rest
  in
  walk [] block

let create theory ~source ~substitution ~parameters ~entry_store ~decreases ~conditional_uses =
  let env = Theory.env theory in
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
  let allows_run_forever = not env.terminates in
  let active_decreases =
    List.filter
      (fun (formula : Mir.formula) ->
        match Conditions.decide env ~substitution formula.holds_when with
        | Always | In_run _ -> true
        | Elsewhere (Some undecided) ->
            Theory.note_undecided_condition theory undecided;
            false
        | Elsewhere None -> false)
      decreases
  in
  let measure_vc, entry_measures =
    match active_decreases with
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
  let entry_ranks =
    List.concat
      (List.mapi
         (fun position (parameter : Mir.parameter) ->
           let ty = Encoding.substitute_type env substitution parameter.type_ in
           if not (is_datatype ty) then []
           else
             let value_opt =
               match parameter.local with
               | Self -> entry_store.old_self
               | local -> Locals.find_opt (Locals.Core_local local) entry_store.old_locals
             in
             match value_opt with Some value -> [ { position; type_ = ty; value } ] | None -> [])
         parameters)
  in
  let verdict = lazy (env.lookups.find_termination env.node) in
  let termination =
    {
      theory;
      source;
      substitution;
      allows_run_forever;
      ruled_out_run_forever;
      entry_measures;
      entry_ranks;
      verdict;
      reached_calls = ref [];
    }
  in
  Theory.set_induction_premise theory (find_induction_premise_for termination);
  Theory.set_check_spec_call theory (fun ~origin callee args ->
      let passed =
        List.map
          (fun (position, ty, term) : Calls.passed ->
            {
              position;
              mode = Language.Mode.Read;
              passed_place = None;
              type_ = ty;
              declared_type = ty;
              term;
            })
          args
      in
      collect_vc_checks (check_call termination ~origin callee passed));
  (ruled_out_vc @ measure_vc, termination)

let allows_run_forever termination = termination.allows_run_forever
let ruled_out_run_forever termination = termination.ruled_out_run_forever

let check_body termination (body : Mir.body) =
  let env = Theory.env termination.theory in
  if not env.terminates then []
  else
    let checks = ref [] in
    let add_vc vc = if vc <> [] then checks := vc @ !checks in
    let rec scan_statements statements = List.iter scan_statement statements
    and scan_statement (statement : Mir.statement) =
      let location = Env.locate env termination.source statement.origin in
      let edges =
        Mir.Call_edges.list_statement_edges env.lookups.interface termination.substitution statement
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
                      add_vc (check_size_change termination location ~origin:call_origin ~callee))
                    code
              | Handler -> ());
              (match argument with
              | Function_value path when List.exists (Path.equal path) recursive ->
                  add_vc
                    (Vc.assert_check
                       (Vc.make_check location (Recursion_through_argument (Function_value path))
                          (Logic.Boolean false)))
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
                  add_vc
                    (Vc.assert_check
                       (Vc.make_check location (Recursion_through_argument reason)
                          (Logic.Boolean false))))
                (List.sort_uniq Path.compare
                   (List.filter_map
                      (fun (node : Path.t) ->
                        match node with Path.Method { owner; _ } -> Some owner | _ -> None)
                      recursive)))
        edges;
      List.iter
        (fun (block : Mir.block) -> scan_statements block.statements)
        (Mir.list_nested_blocks statement)
    in
    scan_statements body.code.statements;
    let unreached_vc =
      if Option.is_some termination.entry_measures then []
      else
        let verdict = Lazy.force termination.verdict in
        let reached = !(termination.reached_calls) in
        List.concat_map
          (fun (unproved : Mir.Size_change.call) ->
            if
              (not (Path.equal unproved.caller env.node))
              || List.mem (unproved.origin, unproved.callee) reached
              || is_rejected_at_its_call env unproved
            then []
            else
              let location = Env.locate env termination.source unproved.origin in
              Vc.scope (oblige_call_without_decrease location termination unproved))
          verdict.calls_without_decrease
    in
    !checks @ unreached_vc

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

let find_induction_bound theory (values : (Types.ty * Logic.term) list) =
  let env = Theory.env theory in
  if env.inductive_heads = [] then None
  else
    let ranks =
      List.filter_map
        (fun (ty, term) ->
          match
            Mir.Size_change.classify_holding env.lookups.interface ~heads:env.inductive_heads ty
          with
          | Whole | Within -> Some (Theory.make_rank theory (Types.erase_views ty) term)
          | Absent | Consumed | Out_of_reach _ -> None)
        values
    in
    match ranks with [] -> None | first :: rest -> Some (List.fold_left Logic.larger first rest)
