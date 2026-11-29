type changed_part = {
  root_key : Locals.local;
  declared_root_type : Types.ty;
  root_description : Catalog.Prover.value;
  fields : string list;
}

type gain = No_gain | Whole_potential | Potential_without_elements | Whole_potential_deducted
type one_iteration_bound = { spent_at_head : Logic.term; bound : Logic.term }

type rule =
  | Clause_bound of { written : Mir.cost; gained_at_head : Logic.term option; mutable gain : gain }
  | Per_iteration of {
      rules : (gain * Logic.term) list;
      mutable one_iteration_bound : one_iteration_bound option;
    }

type loop_cost = {
  counter : Costs.counter;
  entry : Logic.term;
  rule : rule;
  measure_gained : gain -> Store.t -> Logic.term;
  holds_when : Types.condition;
}

type t = {
  costs : loop_cost list;
  mark : int;
  recursive_costs_mark : int;
  changed : changed_part list;
}

let find_changed_part (env : Env.t) (store : Store.t) (part : changed_part) =
  let root_opt =
    match part.root_key with
    | Locals.Core_local Self ->
        Option.bind store.self (fun term -> Option.map (fun ty -> (ty, term)) store.self_type)
    | key ->
        Option.bind (Locals.find_opt key store.locals) (fun term ->
            Option.map (fun ty -> (ty, term)) (Locals.find_opt key store.types))
  in
  Option.bind root_opt (fun (root_ty, root_term) ->
      List.fold_left
        (fun current field ->
          Option.bind current (fun (ty, term) ->
              Option.map
                (fun field_ty -> (field_ty, Encoding.select_field env ty None field term))
                (Encoding.find_field_type env ty None field)))
        (Some (root_ty, root_term))
        part.fields)

let read_declared_part_type (env : Env.t) (part : changed_part) =
  List.fold_left
    (fun declared field ->
      match
        Option.bind (Encoding.find_declared_fields env declared) (List.assoc_opt (None, field))
      with
      | Some field_type -> field_type
      | None ->
          Env.raise_bug "a loop changes the field `%s`, which `%s` does not declare" field
            (Types.show declared))
    part.declared_root_type part.fields

let measure_held_gains theory (entry : Store.t) (changed : changed_part list) =
  let env = Theory.env theory in
  let held =
    List.filter_map
      (fun part ->
        Option.map
          (fun _ ->
            ( read_declared_part_type env part,
              fun (at : Store.t) -> Option.map snd (find_changed_part env at part) ))
          (find_changed_part env entry part))
      changed
  in
  let sum_held measure (at : Store.t) =
    List.fold_left
      (fun total (ty, read) ->
        match read at with Some term -> Logic.add total (measure ty term) | None -> total)
      Costs.zero held
  in
  let measure_whole = sum_held (fun ty term -> Potentials.compute_potential theory ty term)
  and measure_elements =
    sum_held (fun ty term -> Potentials.compute_elements_potential theory ty term)
  in
  lazy
    (let holds_potential = List.exists (fun (ty, _) -> Potentials.has_potential theory ty) held in
     let whole_on_entry = measure_whole entry in
     let elements_on_entry = measure_elements entry in
     let rec measure_gained gain (at : Store.t) =
       match gain with
       | No_gain -> Costs.zero
       | Whole_potential -> Logic.subtract (measure_whole at) whole_on_entry
       | Whole_potential_deducted -> Logic.subtract whole_on_entry (measure_whole at)
       | Potential_without_elements ->
           Logic.subtract
             (measure_gained Whole_potential at)
             (Logic.subtract (measure_elements at) elements_on_entry)
     in
     ( (if holds_potential then [ Whole_potential ] else [])
       @ (No_gain :: (if elements_on_entry = Costs.zero then [] else [ Potential_without_elements ])),
       measure_gained ))

let list_loop_costs theory (store : Store.t) (clauses : Mir.loop_clause list) ~held_gains =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  List.map
    (fun (counter : Costs.counter) ->
      let gains, measure_gained = Lazy.force held_gains in
      let measure_gained =
        if counter.amortized then measure_gained
        else fun gain at -> Costs.make_potential_credit theory (measure_gained gain at)
      in
      let gains =
        if counter.amortized then
          List.filter_map
            (function
              | Whole_potential -> Some Whole_potential_deducted
              | No_gain -> Some No_gain
              | Potential_without_elements | Whole_potential_deducted -> None)
            gains
        else gains
      in
      let entry = Store.lookup_spent store counter in
      let written =
        List.find_map
          (fun (clause : Mir.loop_clause) ->
            match clause with
            | Cost cost
              when Costs.is_same_resource cost ~locals:store.locals counter
                   && Costs.classify_counting cost = counter.counting ->
                Some cost
            | _ -> None)
          clauses
      in
      let rule =
        match written with
        | Some written ->
            let gained_at_head =
              if List.mem Whole_potential gains && counter.counting <> Exactly then
                Some (Logic.Symbol (Symbols.fresh symbols "gained" Logic.Int))
              else None
            in
            Clause_bound { written; gained_at_head; gain = No_gain }
        | None ->
            let needs_whole_potential = counter.counting = Exactly in
            Per_iteration
              {
                rules =
                  List.filter_map
                    (fun gain ->
                      if gain = Potential_without_elements && needs_whole_potential then None
                      else Some (gain, Logic.Symbol (Symbols.fresh symbols "per" Logic.Int)))
                    gains;
                one_iteration_bound = None;
              }
      in
      let is_conditional_clause =
        match written with
        | Some written ->
            Conditions.find_obligation_condition
              (Conditions.decide env ~substitution:Types.no_substitution written.holds_when)
            <> Some []
        | None -> false
      in
      let holds_when =
        if is_conditional_clause then env.condition
        else if Store.is_conditional_counter store counter then env.condition
        else []
      in
      { counter; entry; rule; measure_gained; holds_when })
    (List.map fst store.costs.spent)

let read_amount theory ~source ~substitution ?(holds_when = []) (at : Store.t) (cost : Mir.cost) =
  let formula = match cost.bound with Order_of a | At_most a | Exactly a -> a in
  let spec_ctx = Store.to_spec_context theory ~source ~substitution ~holds_when at in
  let ev = Spec.eval spec_ctx formula in
  (ev.checks, ev.assumptions, ev.term)

let make_clause_bound (counter : Costs.counter) ~since ~amount =
  match counter.counting with
  | Units -> Logic.less_equal since (Costs.bound amount)
  | Exactly -> Logic.equal since amount
  | At_most -> Logic.less_equal since amount

let oblige_clause theory ~source ~substitution (at : Store.t) cost (written : Mir.cost) ~moment
    ~since =
  let env = Theory.env theory in
  let checks, assumes, amount =
    read_amount theory ~source ~substitution ~holds_when:cost.holds_when at written
  in
  Vc.assert_all checks @ Vc.assume_all assumes
  @ Vc.assert_check
      (Vc.make_check ~holds_when:cost.holds_when
         (Env.locate env source written.origin)
         (Loop_cost_clause { clause = Env.quote source written.origin; moment })
         (make_clause_bound cost.counter ~since ~amount))

let make_count_bound ~(counter : Costs.counter) ~at ~bound =
  if counter.counting = Exactly then Logic.equal at bound else Logic.less_equal at bound

let enter tracker ~source ~substitution (store : Store.t) ~(entry : Store.t) clauses ~holds ~changed
    =
  let theory = Charges.theory tracker in
  let costs =
    list_loop_costs theory store clauses ~held_gains:(measure_held_gains theory store holds)
  in
  let entry_vc =
    List.concat_map
      (fun cost ->
        match cost.rule with
        | Clause_bound { written; _ } ->
            oblige_clause theory ~source ~substitution entry cost written ~moment:On_entry
              ~since:Costs.zero
        | Per_iteration _ -> [])
      costs
  in
  ( entry_vc,
    {
      costs;
      mark = Symbols.mark (Theory.symbols theory);
      recursive_costs_mark = Theory.count_recursive_costs_assumed theory;
      changed;
    } )

let declare_iterations theory loop =
  if
    List.exists
      (fun (cost : loop_cost) ->
        match cost.rule with Per_iteration _ -> true | Clause_bound _ -> false)
      loop.costs
  then
    let iterations = Logic.Symbol (Symbols.fresh (Theory.symbols theory) "iterations" Logic.Int) in
    (Vc.assume (Logic.less_equal (Logic.int 0) iterations), Some iterations)
  else ([], None)

let enter_head theory ~source ~substitution (head : Store.t) loop ~iterations =
  let symbols = Theory.symbols theory in
  let iterations = Option.value iterations ~default:Costs.zero in
  let head =
    Store.set_spent head
      (List.map
         (fun cost -> (cost.counter, Logic.Symbol (Symbols.fresh symbols "spent" Logic.Int)))
         loop.costs)
  in
  let head_vc =
    List.concat_map
      (fun cost ->
        let at_head = Store.lookup_spent head cost.counter in
        match cost.rule with
        | Clause_bound { written; gained_at_head; _ } ->
            let since =
              Logic.add
                (Logic.subtract at_head cost.entry)
                (Option.value gained_at_head ~default:Costs.zero)
            in
            let _, assumes, amount = read_amount theory ~source ~substitution head written in
            Vc.assume_all assumes @ Vc.assume (make_clause_bound cost.counter ~since ~amount)
        | Per_iteration { rules; _ } ->
            List.concat_map
              (fun (gain, per) ->
                Vc.assume
                  (make_count_bound ~counter:cost.counter
                     ~at:(Logic.add at_head (cost.measure_gained gain head))
                     ~bound:(Logic.add cost.entry (Logic.multiply iterations per))))
              rules)
      loop.costs
  in
  (head_vc, head)

let find_constant_count bounds =
  List.find_map
    (fun bound ->
      match Logic.normalize_linear bound with
      | Logic.Integer count when Z.gt count Z.one -> Some count
      | _ -> None)
    bounds

let is_written_in_home_package (env : Env.t) callee =
  match env.lookups.mir.find_form_origin callee with
  | Some (Written key, _) ->
      Path.compare_package (Path.locate_package key.path) (Path.locate_package env.home.path) = 0
  | Some ((Derived _ | Inherited _), _) | None -> false

let explain_uncounted_potential (env : Env.t) (call : Charges.call_amount) metric :
    Catalog.Prover.unbounded =
  Uncounted_potential
    {
      metric;
      callee = call.callee;
      call = call.call;
      is_editable = is_written_in_home_package env call.callee;
    }

let describe_part (part : changed_part) : Catalog.Prover.changed_part =
  { root = part.root_description; fields = part.fields }

let explain_changing_cost (env : Env.t) (head : Store.t) (call : Charges.call_amount)
    ~(changed : changed_part list) ~parts : Catalog.Prover.unbounded =
  let is_mentioned = function
    | Some (_, term) -> List.exists (fun part -> Costs.mentions_part ~part:term part) parts
    | None -> false
  in
  Changing_cost
    {
      is_amortized = List.exists Costs.mentions_potential parts;
      call = call.call;
      values =
        List.filter_map
          (fun part ->
            if is_mentioned (find_changed_part env head part) then Some (describe_part part)
            else None)
          changed;
    }

let explain_unbounded_iteration tracker (head : Store.t) (counter : Costs.counter) ~changed ~parts :
    Catalog.Prover.unbounded =
  let env = Theory.env (Charges.theory tracker) in
  let list_call_parts (call : Charges.call_amount) =
    if call.counter = counter then
      List.filter (fun part -> Costs.mentions_part ~part call.amount) parts
    else []
  in
  let calls =
    List.filter (fun call -> list_call_parts call <> []) (Charges.list_call_amounts tracker)
  in
  let unstated =
    List.fold_left
      (fun callees (call : Charges.call_amount) ->
        if call.states_cost || List.exists (Path.equal call.callee) callees then callees
        else callees @ [ call.callee ])
      [] calls
  in
  match (counter.resource, unstated, calls) with
  | Metric metric, _ :: _, _ ->
      Unstated_costs
        {
          metric;
          callees = unstated;
          editable = List.filter (is_written_in_home_package env) unstated;
          counts_units = counter.counting = Units;
        }
  | Metric metric, [], call :: _
    when counter.amortized && (not call.counts_potential)
         && List.exists Costs.mentions_potential (list_call_parts call) ->
      explain_uncounted_potential env call metric
  | Metric _, [], call :: _ ->
      explain_changing_cost env head call ~changed ~parts:(list_call_parts call)
  | (Metric _ | Calls _), _, _ -> Unbounded_iteration

let assumes_recursive_costs theory loop =
  Theory.count_recursive_costs_assumed theory > loop.recursive_costs_mark

let check_iterations tracker ~source ~substitution loop_at (head : Store.t) loop ~iterations
    ~iteration_bounds ~facts ~ends ~breaks =
  let theory = Charges.theory tracker in
  let env = Theory.env theory in
  let location = Env.locate env source loop_at in
  let exit_pairs = ends @ breaks in
  let frames = List.map snd exit_pairs in
  let varies = Symbols.mentions_fresh_since loop.mark in
  let constant_count =
    if assumes_recursive_costs theory loop then None
    else
      Option.bind iterations (fun iterations ->
          Option.map (fun count -> (iterations, count)) (find_constant_count iteration_bounds))
  in
  let head_defs = ref [] in
  let checks = ref [] in
  List.iter
    (fun cost ->
      let measure_spent (store : Store.t) =
        Costs.since
          ~start:(Store.lookup_spent head cost.counter)
          (Store.lookup_spent store cost.counter)
      in
      let spends_potential =
        List.exists (fun store -> Costs.mentions_potential (measure_spent store)) frames
      in
      match cost.rule with
      | Clause_bound clause ->
          let moves_in_potential () =
            let held_at_head =
              Costs.list_potentials
                (Logic.normalize_linear (cost.measure_gained Whole_potential head))
            in
            let is_moved_in term =
              Costs.mentions_potential term && not (List.mem term held_at_head)
            in
            List.exists
              (fun store -> Costs.grows_with ~varies:is_moved_in (measure_spent store))
              frames
          in
          clause.gain <-
            (if Option.is_none clause.gained_at_head || not spends_potential then No_gain
             else if moves_in_potential () then Potential_without_elements
             else Whole_potential);
          Option.iter
            (fun gained ->
              head_defs :=
                !head_defs @ Vc.assume (Logic.equal gained (cost.measure_gained clause.gain head)))
            clause.gained_at_head;
          let emit_exits moment exits =
            List.iter
              (fun (guard, exit_store) ->
                let vc =
                  oblige_clause theory ~source ~substitution exit_store cost clause.written ~moment
                    ~since:
                      (Logic.add
                         (Logic.subtract (Store.lookup_spent exit_store cost.counter) cost.entry)
                         (cost.measure_gained clause.gain exit_store))
                in
                checks := !checks @ Vc.scope (Vc.guard guard @ vc))
              exits
          in
          emit_exits Catalog.Prover.After_iteration ends;
          emit_exits Catalog.Prover.Where_left breaks
      | Per_iteration per_iteration -> (
          let all_facts = facts @ List.map fst exit_pairs in
          let measure_most (gain, per) =
            let gained_before = cost.measure_gained gain head in
            let measure_iteration (store : Store.t) =
              let gained = Logic.subtract (cost.measure_gained gain store) gained_before in
              if gain = No_gain then measure_spent store
              else Logic.normalize_linear (Logic.add (measure_spent store) gained)
            in
            let spent = List.map measure_iteration frames in
            let amortize amount = Logic.normalize_linear (Costs.take_potential_as_zero amount) in
            let most =
              match
                if gain = Potential_without_elements then List.map amortize spent else spent
              with
              | [] -> Costs.zero
              | first :: rest -> List.fold_left Logic.larger first rest
            in
            (per, spent, most)
          in
          let rec find_bounded unbounded = function
            | [] -> Error unbounded
            | (gain, _) :: rules when gain <> No_gain && not spends_potential ->
                find_bounded unbounded rules
            | ((gain, _) as rule) :: rules -> (
                let per, spent, most = measure_most rule in
                match Costs.find_cost_bound ~varies ~facts:all_facts most with
                | Some bound -> Ok (gain, per, spent, bound)
                | None ->
                    find_bounded
                      (if gain = Whole_potential_deducted then unbounded else most :: unbounded)
                      rules)
          in
          match find_bounded [] per_iteration.rules with
          | Ok (gain, per, spent, bound) ->
              head_defs := !head_defs @ Vc.assume (Logic.equal per bound);
              (match constant_count with
              | Some (iterations, count)
                when cost.counter.counting = Units && gain = No_gain && not spends_potential ->
                  let spent_at_head = Store.lookup_spent head cost.counter in
                  let bound = Logic.add cost.entry (Logic.at_least_zero per) in
                  head_defs :=
                    !head_defs
                    @ Vc.assume
                        Logic.(
                          less_equal iterations (Integer count) ==> less_equal spent_at_head bound);
                  per_iteration.one_iteration_bound <- Some { spent_at_head; bound }
              | _ -> ());
              List.iter2
                (fun (guard, _exit_store) spent ->
                  checks :=
                    !checks
                    @ Vc.scope
                        (Vc.guard guard
                        @ Vc.assert_check
                            (Vc.make_check ~holds_when:cost.holds_when location
                               Iteration_above_inferred_bound
                               (make_count_bound ~counter:cost.counter ~at:spent ~bound:per))))
                exit_pairs spent
          | Error unbounded ->
              let parts =
                match List.map (Costs.list_unbounded_parts ~varies ~facts:all_facts) unbounded with
                | [] -> []
                | first :: rest -> List.filter (fun part -> List.for_all (List.mem part) rest) first
              in
              checks :=
                !checks
                @ Vc.assert_check
                    (Vc.make_check ~holds_when:cost.holds_when location
                       (Unbounded_iteration_cost
                          (explain_unbounded_iteration tracker head cost.counter
                             ~changed:loop.changed ~parts))
                       (Logic.Boolean false))))
    loop.costs;
  (!head_defs, !checks)

let leave theory ~source ~substitution ~(clause_at : Store.t) (exit_ : Store.t) loop ~iterations
    ~most =
  let iterations = Option.value iterations ~default:Costs.zero in
  let assumes_recursive_costs = assumes_recursive_costs theory loop in
  let vc_acc = ref [] in
  let spent =
    List.map
      (fun cost ->
        let at = Store.lookup_spent exit_ cost.counter in
        match cost.rule with
        | Clause_bound { written; gain; _ } ->
            let _, assumes, amount = read_amount theory ~source ~substitution clause_at written in
            vc_acc := !vc_acc @ Vc.assume_all assumes;
            let counted_vc, counted =
              match cost.counter.counting with
              | Units when assumes_recursive_costs -> ([], Costs.bound amount)
              | Units -> ([], Costs.units amount)
              | At_most -> Charges.declare_bounded_amount theory amount
              | Exactly -> ([], amount)
            in
            vc_acc := !vc_acc @ counted_vc;
            ( cost.counter,
              Logic.add
                (Logic.subtract (Logic.add cost.entry counted) (cost.measure_gained gain clause_at))
                (Costs.since ~start:(Store.lookup_spent clause_at cost.counter) at) )
        | Per_iteration { rules; one_iteration_bound } -> (
            List.iter
              (fun (gain, per) ->
                let banked = Logic.add at (cost.measure_gained gain exit_) in
                if cost.counter.counting <> Exactly then
                  List.iter
                    (fun most ->
                      vc_acc :=
                        !vc_acc
                        @ Vc.assume
                            Logic.(
                              conjunction
                                [
                                  less_equal banked (add cost.entry (multiply iterations per));
                                  less_equal (int 0) iterations;
                                  less_equal iterations most;
                                  less_equal (int 0) per;
                                ]
                              ==> less_equal banked (add cost.entry (multiply most per))))
                    most)
              rules;
            ( cost.counter,
              match one_iteration_bound with
              | Some { spent_at_head; bound } ->
                  Logic.add bound (Costs.since ~start:spent_at_head at)
              | None -> at )))
      loop.costs
  in
  (!vc_acc, Store.set_spent exit_ spent)

let leave_counted theory ~source ~substitution ~clause_at exit_ loop ~iterations ~most ~count ~facts
    =
  let varies = Symbols.mentions_fresh_since loop.mark in
  leave theory ~source ~substitution ~clause_at exit_ loop ~iterations
    ~most:(most @ Costs.list_upper_bounds ~varies ~facts count)
