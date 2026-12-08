let is_datatype ty =
  match Types.strip_view ty with
  | Named _ as ty -> Types.find_builtin ty = None
  | Tuple _ -> true
  | _ -> false

let list_entry_values (entry : State.symbolic_state) (parameters : Prover_tree.parameter list) =
  List.concat
    (List.mapi
       (fun position (parameter : Prover_tree.parameter) ->
         let key = Locals.Core_local parameter.local in
         match (Locals.find_opt key entry.old_locals, Encoding.find_local_type entry key) with
         | Some value, Some type_ -> [ { State.position; type_; value } ]
         | _ -> [])
       parameters)

let holds_inductive_type (environment : State.environment) ty =
  environment.inductive_heads <> []
  &&
  match
    Size_change.classify_holding environment.lookups.interface ~heads:environment.inductive_heads ty
  with
  | Whole | Within -> true
  | Absent | Consumed | Out_of_reach _ -> false

let find_induction_bound (symbolic_state : State.symbolic_state) (values : State.ranked_value list)
    =
  match
    List.filter_map
      (fun (value : State.ranked_value) ->
        if holds_inductive_type symbolic_state.environment value.type_ then
          Some
            (Models.rank symbolic_state.environment symbolic_state.query
               (Types.erase_views value.type_) value.value)
        else None)
      values
  with
  | [] -> None
  | first :: rest -> Some (List.fold_left Logic.larger first rest)

let read_induction_bound (symbolic_state : State.symbolic_state) =
  Option.bind symbolic_state.definition_entry (fun (entry : State.definition_entry) ->
      entry.induction_bound)

let is_in_proof_group (environment : State.environment) path =
  List.exists (Path.equal path) (environment.lookups.list_proof_group environment.node)

let makes_inductive_values (environment : State.environment) ~generics ~substitution
    (assumptions : Call_edges.assumption list) =
  let lookups : Call_edges.lookups =
    { interface = environment.lookups.interface; mir = environment.lookups.mir }
  in
  let holds = holds_inductive_type environment in
  List.exists
    (fun (generic : Types.generic) ->
      match Types.find_argument generic.generic substitution with
      | Some (Type argument) when holds argument ->
          Option.is_some (Size_change.find_value_maker lookups generics generic.generic)
      | Some _ | None -> false)
    generics
  || List.exists
       (fun (assumption : Call_edges.assumption) ->
         holds (fst assumption.assumed)
         &&
         match
           ( assumption.parameter,
             Interface.Definition.find_impl_interface environment.lookups.interface
               assumption.assumer )
         with
         | Some parameter, Some impl ->
             Option.is_some (Size_change.find_value_maker lookups impl.impl_generics parameter)
         | None, _ | _, None -> true)
       assumptions

let rank_against_bound (symbolic_state : State.symbolic_state) ty value ~is_strict ~bound =
  let rank =
    Models.rank symbolic_state.environment symbolic_state.query (Types.erase_views ty) value
  in
  if is_strict then Logic.less rank bound else Logic.less_equal rank bound

let find_law_induction_premise (symbolic_state : State.symbolic_state) (clauses : State.clauses)
    ~substitution ~inputs =
  let environment = symbolic_state.environment in
  if environment.inductive_heads = [] then Some (Logic.Boolean true)
  else
    let interface = environment.lookups.interface in
    let generics =
      match Interface.Impls.read_signature interface clauses.callee.definition with
      | Some signature -> signature.generics
      | None -> []
    in
    let impls, assumptions =
      Call_edges.list_impls_of_bounds interface
        (Interface.Impls.list_required_bounds generics substitution)
    in
    let assumes_group_laws = List.exists (Cycles.is_in_proof_cycle environment) impls in
    if not (assumes_group_laws || is_in_proof_group environment clauses.callee.definition) then
      Some (Logic.Boolean true)
    else if
      assumes_group_laws && makes_inductive_values environment ~generics ~substitution assumptions
    then None
    else
      Option.bind (read_induction_bound symbolic_state) (fun bound ->
          let compared =
            List.map2
              (fun (parameter : Prover_tree.parameter) input ->
                let ty = Types.substitute_erased substitution parameter.type_ in
                match
                  ( Size_change.classify_holding interface ~heads:environment.inductive_heads ty,
                    assumes_group_laws )
                with
                | Whole, true ->
                    Some (rank_against_bound symbolic_state ty input ~is_strict:true ~bound)
                | (Whole | Within), _ ->
                    Some (rank_against_bound symbolic_state ty input ~is_strict:false ~bound)
                | Out_of_reach _, true -> None
                | (Absent | Consumed), _ | Out_of_reach _, false -> Some (Logic.Boolean true))
              clauses.parameters inputs
          in
          if List.mem None compared then None
          else Some (Logic.conjunction (List.filter_map Fun.id compared)))

let enter_definition (start : State.symbolic_state) ~parameters =
  let at_entry = State.without_obligations start in
  let values = list_entry_values start parameters in
  State.with_definition_entry start
    {
      entry_measures =
        List.map
          (fun measure -> snd (Validity.read_specification at_entry measure))
          start.environment.measures;
      entry_ranks = List.filter (fun (value : State.ranked_value) -> is_datatype value.type_) values;
      induction_bound = find_induction_bound start values;
    }

let read_entry (symbolic_state : State.symbolic_state) =
  match symbolic_state.definition_entry with
  | Some entry -> entry
  | None -> Facts.raise_bug "a recursive call is compared before the definition is entered"

let reached_calls : (Source.origin * Path.t) list ref Private_state.key =
  Private_state.make_key (fun () -> ref [])

let makes_size_change_obligations (symbolic_state : State.symbolic_state) =
  symbolic_state.terminates && symbolic_state.makes_obligations
  && symbolic_state.environment.measures = []

let oblige_call_without_decrease (symbolic_state : State.symbolic_state) location
    (call : Size_change.call) =
  Obligations.reject symbolic_state location
    (Recursion_without_smaller_part
       {
         call =
           {
             at = location;
             callee =
               (match call.passage with
               | Direct_call | Function_value _ -> Some call.callee
               | Dictionary _ -> None);
           };
         passage = call.passage;
         is_self_call = Path.equal call.callee symbolic_state.environment.node;
       })

let is_rejected_at_its_call (environment : State.environment) (call : Size_change.call) =
  let has_decreases () =
    match Contracts.find_callee_clauses environment call.callee with
    | Some { decreases = _ :: _; _ } -> true
    | Some { decreases = []; _ } | None -> false
  in
  match call.passage with
  | Direct_call ->
      (match Interface.find_form_origin environment.lookups.interface call.callee with
        | Some (Inherited _, _) -> true
        | Some (Written _, _) | None -> false)
      || has_decreases ()
  | Function_value _ -> has_decreases ()
  | Dictionary _ -> false

let reached_key (call : Size_change.call) =
  match call.passage with
  | Dictionary { owner; _ } -> (call.origin, owner)
  | Direct_call | Function_value _ -> (call.origin, call.callee)

let check_size_change (symbolic_state : State.symbolic_state) location ~origin ~callee =
  if makes_size_change_obligations symbolic_state then
    match
      List.find_opt
        (fun (call : Size_change.call) -> call.origin = origin && Path.equal call.callee callee)
        (Lazy.force symbolic_state.environment.termination).calls_without_decrease
    with
    | Some call ->
        let reached = Query.read_private_state symbolic_state.query reached_calls in
        let key = reached_key call in
        let already_reported =
          match call.passage with
          | Dictionary _ -> List.mem key !reached
          | Direct_call | Function_value _ -> false
        in
        if not already_reported then begin
          reached := key :: !reached;
          if not (is_rejected_at_its_call symbolic_state.environment call) then
            oblige_call_without_decrease symbolic_state location call
        end
    | None -> ()

let reject_unreached_calls_without_decrease (symbolic_state : State.symbolic_state) =
  let environment = symbolic_state.environment in
  if makes_size_change_obligations symbolic_state then begin
    let reached = Query.read_private_state symbolic_state.query reached_calls in
    List.iter
      (fun (call : Size_change.call) ->
        let key = reached_key call in
        if (not (List.mem key !reached)) && not (is_rejected_at_its_call environment call) then begin
          reached := key :: !reached;
          oblige_call_without_decrease symbolic_state (Facts.locate symbolic_state call.origin) call
        end)
      (Lazy.force environment.termination).calls_without_decrease
  end

let rec pair_measures before after =
  match (before, after) with
  | entry :: before, called :: after ->
      let rest_before, rest_after = pair_measures before after in
      (entry :: rest_before, called :: rest_after)
  | _ -> ([], [])

let compare_measures (symbolic_state : State.symbolic_state) ~(callee_entry : State.symbolic_state)
    callee_measures =
  let after =
    List.map (fun measure -> snd (Validity.read_specification callee_entry measure)) callee_measures
  in
  let before, after = pair_measures (read_entry symbolic_state).entry_measures after in
  Logic.decreases_lexicographically before after

let check_measured_recursion (symbolic_state : State.symbolic_state) location
    ~(edge : Catalog.Prover.recursive_edge) (clauses : State.clauses)
    ~(callee_entry : State.symbolic_state) =
  match (symbolic_state.environment.measures, clauses.decreases) with
  | _ :: _, (_ :: _ as callee_measures) ->
      let measure_edge : Catalog.Prover.recursive_edge =
        match edge with
        | Direct_call call -> Direct_call { call with callee = None }
        | Function_value _ as edge -> edge
      in
      Obligations.oblige symbolic_state location
        (Measure_may_not_decrease
           {
             edge = measure_edge;
             measures =
               List.map
                 (fun (measure : Prover_tree.formula) ->
                   Facts.quote symbolic_state.source measure.origin)
                 symbolic_state.environment.measures;
           })
        (compare_measures symbolic_state ~callee_entry callee_measures)
  | ([], _ :: _ | _ :: _, []) when callee_entry.terminates ->
      Obligations.reject symbolic_state location (Recursion_may_not_end { edge })
  | [], _ | _, [] -> ()

let check_recursive_call (symbolic_state : State.symbolic_state) location ~origin ~path
    (clauses : State.clauses) ~(callee_entry : State.symbolic_state) =
  match (symbolic_state.environment.measures, clauses.decreases) with
  | [], [] -> check_size_change symbolic_state location ~origin ~callee:path
  | _ :: _, _ | _, _ :: _ ->
      check_measured_recursion symbolic_state location
        ~edge:(Direct_call { at = location; callee = Some path })
        clauses ~callee_entry

let compute_rank (symbolic_state : State.symbolic_state) (ranks : State.ranked_value list)
    (component : Size_change.component) =
  match component with
  | Level level -> Some (Logic.int level)
  | Largest_rank positions -> (
      let found =
        List.map
          (fun position ->
            List.find_opt (fun (rank : State.ranked_value) -> rank.position = position) ranks)
          positions
      in
      if List.exists Option.is_none found then None
      else
        match
          List.map
            (fun (rank : State.ranked_value) ->
              Models.rank symbolic_state.environment symbolic_state.query
                (Types.erase_views rank.type_) rank.value)
            (List.filter_map Fun.id found)
        with
        | [] -> Some (Logic.int 0)
        | first :: rest -> Some (Logic.add (Logic.int 1) (List.fold_left Logic.larger first rest)))

let rec compare_ranks before after =
  match (before, after) with
  | Logic.Integer earlier :: before, Logic.Integer later :: after ->
      if Z.lt later earlier then Some (Logic.Boolean true)
      else if Z.gt later earlier then None
      else compare_ranks before after
  | [], [] -> None
  | before, after -> Some (Logic.decreases_lexicographically before after)

let find_ranked_premise (symbolic_state : State.symbolic_state) (clauses : State.clauses) ~callee
    ~(callee_entry : State.symbolic_state) ~argument_at =
  let compute path ranks ranking =
    Option.bind
      (Option.map snd (List.find_opt (fun (member, _) -> Path.equal member path) ranking))
      (fun components ->
        let computed = List.map (compute_rank symbolic_state ranks) components in
        if List.exists Option.is_none computed then None else Some (List.filter_map Fun.id computed))
  in
  let callee_ranks =
    List.concat
      (List.mapi
         (fun position (parameter : Prover_tree.parameter) ->
           let type_ = Encoding.substitute_type callee_entry parameter.type_ in
           if is_datatype type_ then [ { State.position; type_; value = argument_at position } ]
           else [])
         clauses.parameters)
  in
  Option.bind (Lazy.force symbolic_state.environment.termination).ranking (fun ranking ->
      match
        ( compute symbolic_state.environment.node (read_entry symbolic_state).entry_ranks ranking,
          compute callee callee_ranks ranking )
      with
      | Some before, Some after -> compare_ranks before after
      | _ -> None)

let find_induction_premise (symbolic_state : State.symbolic_state) (clauses : State.clauses) ~callee
    ~(callee_entry : State.symbolic_state) ~argument_at =
  match (symbolic_state.environment.measures, clauses.decreases) with
  | [], [] when callee_entry.terminates ->
      find_ranked_premise symbolic_state clauses ~callee ~callee_entry ~argument_at
  | _ :: _, (_ :: _ as callee_measures) ->
      Some (compare_measures symbolic_state ~callee_entry callee_measures)
  | [], _ | _, [] -> None

let find_recursive_callee (symbolic_state : State.symbolic_state) location group_member =
  let reject target impl =
    Obligations.reject symbolic_state location
      (Recursion_through_impl { call = { at = location; callee = Some target }; impl });
    None
  in
  match group_member with
  | Some target when symbolic_state.makes_obligations -> (
      match Interface.find_form_origin symbolic_state.environment.lookups.interface target with
      | Some (Inherited _, _) when symbolic_state.terminates -> reject target Inherits
      | Some ((Written _ | Inherited _), _) | None -> Some target)
  | Some _ | None -> None

let reject_uncompared_recursion (symbolic_state : State.symbolic_state) location recursive_callee =
  if symbolic_state.terminates then
    Option.iter
      (fun callee ->
        Obligations.reject symbolic_state location
          (Uncompared_recursion { call = { at = location; callee = Some callee } }))
      recursive_callee

let reject_recursion_through_higher_order_argument (symbolic_state : State.symbolic_state) location
    (statement : Prover_tree.statement) =
  let environment = symbolic_state.environment in
  let reject recursion =
    Obligations.reject symbolic_state location (Recursion_through_argument recursion)
  in
  let reject_passing (argument : Call_edges.higher_order_argument) code =
    let impl_methods =
      match (argument, code) with
      | Function_value path, first :: rest when Path.equal first path -> rest
      | Function_value _, _ | Dictionary, _ | Handler, _ -> code
    in
    let recursive =
      List.filter
        (fun target ->
          Cycles.is_in_recursion_group environment target
          &&
          match argument with
          | Handler -> true
          | Dictionary | Function_value _ -> environment.measures <> [])
        impl_methods
    in
    (match argument with
    | Dictionary | Function_value _ ->
        List.iter
          (fun callee ->
            check_size_change symbolic_state location
              ~origin:(Call_edges.locate_call statement)
              ~callee)
          code
    | Handler -> ());
    List.iter
      (fun owner ->
        reject
          (match argument with
          | Dictionary -> Dictionary_through_call { call = { at = location; callee = None }; owner }
          | Function_value path -> Dictionary_through_name { path; owner }
          | Handler -> Handler owner))
      (List.sort_uniq Path.compare
         (List.filter_map
            (fun (node : Path.t) -> match node with Method { owner; _ } -> Some owner | _ -> None)
            recursive))
  in
  if symbolic_state.terminates && symbolic_state.makes_obligations then
    List.iter
      (fun (edge : Call_edges.edge) ->
        match edge with Calls _ -> () | Passes { argument; code } -> reject_passing argument code)
      (Call_edges.list_statement_edges environment.lookups.interface symbolic_state.substitution
         statement)

type loop_measure = { read : State.symbolic_state -> Logic.term list; at_head : Logic.term list }

let find_written_measures (clauses : Prover_tree.loop_clause list) =
  List.find_map (function Prover_tree.Decreases measures -> Some measures | _ -> None) clauses

let read_measures (at : State.symbolic_state) measures =
  List.map
    (fun measure -> snd (Validity.read_specification (State.without_obligations at) measure))
    measures

let make_comparison_measure (head : State.symbolic_state) measure_operands =
  match measure_operands with
  | Some (comparison, read_operands) when head.terminates ->
      Some
        (fun (at : State.symbolic_state) ->
          let left, right = read_operands (State.without_obligations (State.stop_counting at)) in
          let distance from into = Logic.subtract into from in
          let through distance = Logic.add distance (Logic.int 1) in
          match (comparison : Language.Comparison.t) with
          | Less -> [ distance left right ]
          | Less_equal -> [ through (distance left right) ]
          | Greater -> [ distance right left ]
          | Greater_equal -> [ through (distance right left) ]
          | Equal | Not_equal -> Facts.raise_bug "an equality gives a loop its measure")
  | Some _ | None -> None

let read_loop_measure ?implicit (clauses : Prover_tree.loop_clause list)
    ~(head : State.symbolic_state) =
  let read =
    match find_written_measures clauses with
    | Some written -> Some (fun at -> read_measures at written)
    | None -> implicit
  in
  Option.map (fun read -> { read; at_head = read head }) read

let require_measure (symbolic_state : State.symbolic_state) location ~loop ~is_measured =
  if symbolic_state.terminates && not is_measured then
    match Obligations.find_ruled_out symbolic_state with
    | Some { capability = Built_in Run_forever; condition } ->
        Obligations.reject symbolic_state location (Unmeasured_loop_where_ruled_out { condition })
    | Some _ | None -> Facts.raise_bug "%s has no measure in a body that terminates" loop

let check_loop_measure (symbolic_state : State.symbolic_state) location measure =
  Option.iter
    (fun measure ->
      Obligations.oblige symbolic_state location Loop_measure_may_not_decrease
        (Logic.decreases_lexicographically measure.at_head (measure.read symbolic_state)))
    measure
