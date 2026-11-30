type changed_part = {
  root_key : Locals.local;
  declared_root_type : Types.ty;
  root_description : Catalog.Prover.value;
  fields : string list;
}

type gain = No_gain | Whole_potential | Potential_without_elements | Whole_potential_deducted
type one_iteration_bound = { spent_at_head : Logic.term; bound : Logic.term }

type pending_rule =
  | Clause_bound of { written : Mir.cost; gained_at_head : Logic.term option }
  | Per_iteration of (gain * Logic.term) list

type resolved_rule =
  | Resolved_clause of { written : Mir.cost; gain : gain }
  | Resolved_per_iteration of {
      rules : (gain * Logic.term) list;
      one_iteration_bound : one_iteration_bound option;
    }

type 'rule loop_cost = {
  counter : Costs.counter;
  entry : Logic.term;
  rule : 'rule;
  measure_gained : gain -> State.t -> Logic.term;
  holds_when : Types.condition;
}

type t = {
  costs : pending_rule loop_cost list;
  mark : int;
  recursive_costs_mark : int;
  changed : changed_part list;
}

type resolved = {
  resolved_costs : resolved_rule loop_cost list;
  mark : int;
  recursive_costs_mark : int;
}

let find_changed_part (env : Env.t) (state : State.t) (part : changed_part) =
  Option.bind (Locals.find_opt part.root_key state.locals) (fun term ->
      Option.bind (Locals.find_opt part.root_key state.types) (fun root_ty ->
          List.fold_left
            (fun current field ->
              Option.bind current (fun (ty, field_term) ->
                  Option.map
                    (fun field_ty -> (field_ty, Encoding.select_field env ty None field field_term))
                    (Encoding.find_field_type env ty None field)))
            (Some (root_ty, term))
            part.fields))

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

let measure_held_gains (entry : State.t) (changed : changed_part list) =
  let env = entry.env and symbols = State.symbols entry in
  let held =
    List.filter_map
      (fun part ->
        Option.map
          (fun _ ->
            ( read_declared_part_type env part,
              fun (at : State.t) -> Option.map snd (find_changed_part env at part) ))
          (find_changed_part env entry part))
      changed
  in
  let sum_held measure (at : State.t) =
    List.fold_left
      (fun total (ty, read) ->
        match read at with Some term -> Logic.add total (measure ty term) | None -> total)
      Costs.zero held
  in
  let measure_whole = sum_held (Potentials.compute_potential env symbols) in
  let measure_elements = sum_held (Potentials.compute_elements_potential env symbols) in
  lazy
    (let holds_pot = List.exists (fun (ty, _) -> Potentials.has_potential env symbols ty) held in
     let whole_on_entry = measure_whole entry and elements_on_entry = measure_elements entry in
     let rec measure_gained gain (at : State.t) =
       match gain with
       | No_gain -> Costs.zero
       | Whole_potential -> Logic.subtract (measure_whole at) whole_on_entry
       | Whole_potential_deducted -> Logic.subtract whole_on_entry (measure_whole at)
       | Potential_without_elements ->
           Logic.subtract
             (measure_gained Whole_potential at)
             (Logic.subtract (measure_elements at) elements_on_entry)
     in
     let gains =
       (if holds_pot then [ Whole_potential ] else [])
       @ (No_gain :: (if elements_on_entry = Costs.zero then [] else [ Potential_without_elements ]))
     in
     (gains, measure_gained))

let read_amount ~emit_checks ?holds_when (at : State.t) (cost : Mir.cost) =
  let formula = match cost.bound with Order_of a | At_most a | Exactly a -> a in
  let eval_state = State.in_spec ?holds_when at in
  State.eval_formula eval_state ~emit_checks formula

let make_clause_bound (counter : Costs.counter) ~since ~amount =
  match counter.counting with
  | Units -> Logic.less_equal since (Costs.bound amount)
  | Exactly -> Logic.equal since amount
  | At_most -> Logic.less_equal since amount

let oblige_clause (at : State.t) cost (written : Mir.cost) ~moment ~since =
  let amount = read_amount ~emit_checks:true ~holds_when:cost.holds_when at written in
  State.assert_ at
    (Check.make ~holds_when:cost.holds_when
       (Env.locate at.env at.source written.origin)
       (Loop_cost_clause { clause = Env.quote at.source written.origin; moment })
       (make_clause_bound cost.counter ~since ~amount))

let make_count_bound ~(counter : Costs.counter) ~at ~bound =
  if counter.counting = Exactly then Logic.equal at bound else Logic.less_equal at bound

let enter (tracker : State.cost_tracker) (state : State.t) ~(entry : State.t) clauses ~holds
    ~changed =
  let env = state.env and symbols = State.symbols state in
  let held_gains = measure_held_gains state holds in
  let costs =
    List.map
      (fun (counter : Costs.counter) ->
        let gains, raw_measure = Lazy.force held_gains in
        let measure_gained =
          if counter.amortized then raw_measure
          else fun gain at -> Costs.make_potential_credit (raw_measure gain at)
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
        let written =
          List.find_map
            (function
              | Mir.Cost cost
                when Costs.is_same_resource cost ~locals:state.locals counter
                     && Costs.classify_counting cost = counter.counting
                     && Option.is_some
                          (State.decide_clause_condition state ~substitution:state.substitution
                             cost.holds_when) ->
                  Some cost
              | Mir.Cost _ | Invariant _ | Decreases _ -> None)
            clauses
        in
        let rule =
          match written with
          | Some written ->
              let gained_at_head =
                if List.mem Whole_potential gains && counter.counting <> Exactly then
                  Some (Symbols.fresh symbols "gained" Logic.Int)
                else None
              in
              Clause_bound { written; gained_at_head }
          | None ->
              Per_iteration
                (List.filter_map
                   (fun gain ->
                     if gain = Potential_without_elements && counter.counting = Exactly then None
                     else Some (gain, Symbols.fresh symbols "per" Logic.Int))
                   gains)
        in
        let is_conditional =
          match written with
          | Some written_cost ->
              Conditions.find_obligation_condition
                (Conditions.decide env ~substitution:state.substitution written_cost.holds_when)
              <> Some []
          | None -> false
        in
        let holds_when =
          if is_conditional || State.is_conditional_counter state counter then env.condition else []
        in
        { counter; entry = State.lookup_spent state counter; rule; measure_gained; holds_when })
      (List.map fst state.costs.spent)
  in
  List.iter
    (fun cost ->
      match cost.rule with
      | Clause_bound { written; _ } ->
          oblige_clause entry cost written ~moment:On_entry ~since:Costs.zero
      | Per_iteration _ -> ())
    costs;
  {
    costs;
    mark = Symbols.mark symbols;
    recursive_costs_mark = Charges.count_recursive_costs_assumed tracker;
    changed;
  }

let declare_iterations (state : State.t) loop =
  if
    List.exists
      (fun cost -> match cost.rule with Per_iteration _ -> true | Clause_bound _ -> false)
      loop.costs
  then (
    let iterations = Symbols.fresh (State.symbols state) "iterations" Logic.Int in
    State.assume_raw state (Logic.less_equal (Logic.int 0) iterations);
    Some iterations)
  else None

let enter_head (head : State.t) loop ~iterations =
  let iterations = Option.value iterations ~default:Costs.zero in
  let head =
    State.set_spent head
      (List.map
         (fun cost -> (cost.counter, Symbols.fresh (State.symbols head) "spent" Logic.Int))
         loop.costs)
  in
  List.iter
    (fun cost ->
      let at_head = State.lookup_spent head cost.counter in
      match cost.rule with
      | Clause_bound { written; gained_at_head } ->
          let since =
            Logic.add
              (Logic.subtract at_head cost.entry)
              (Option.value gained_at_head ~default:Costs.zero)
          in
          let amount = read_amount ~emit_checks:false head written in
          State.assume head (make_clause_bound cost.counter ~since ~amount)
      | Per_iteration rules ->
          List.iter
            (fun (gain, per) ->
              State.assume head
                (make_count_bound ~counter:cost.counter
                   ~at:(Logic.add at_head (cost.measure_gained gain head))
                   ~bound:(Logic.add cost.entry (Logic.multiply iterations per))))
            rules)
    loop.costs;
  head

let is_written_in_home_package (env : Env.t) callee =
  match env.lookups.mir.find_form_origin callee with
  | Some (Written key, _) ->
      Path.compare_package (Path.locate_package key.path) (Path.locate_package env.home.path) = 0
  | Some (Inherited _, _) | None -> false

let explain_unbounded_iteration (tracker : State.cost_tracker) (head : State.t)
    (counter : Costs.counter) ~changed ~parts : Catalog.Prover.unbounded =
  let env = head.env in
  let list_call_parts (call : State.call_amount) =
    if call.counter = counter then
      List.filter (fun part -> Costs.mentions_part ~part call.amount) parts
    else []
  in
  let calls =
    List.filter (fun call -> list_call_parts call <> []) (Charges.list_call_amounts tracker)
  in
  let unstated =
    List.fold_left
      (fun acc (call : State.call_amount) ->
        if call.states_cost || List.exists (Path.equal call.callee) acc then acc
        else acc @ [ call.callee ])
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
      Uncounted_potential
        {
          metric;
          callee = call.callee;
          call = call.call;
          is_editable = is_written_in_home_package env call.callee;
        }
  | Metric _, [], call :: _ ->
      let call_parts = list_call_parts call in
      Changing_cost
        {
          is_amortized = List.exists Costs.mentions_potential call_parts;
          call = call.call;
          values =
            List.filter_map
              (fun part ->
                match find_changed_part env head part with
                | Some (_, term)
                  when List.exists
                         (fun part_term -> Costs.mentions_part ~part:term part_term)
                         call_parts ->
                    Some { Catalog.Prover.root = part.root_description; fields = part.fields }
                | _ -> None)
              changed;
        }
  | _ -> Unbounded_iteration

let check_iterations ~under (tracker : State.cost_tracker) loop_at (head : State.t) (loop : t)
    ~iterations ~iteration_bounds ~facts ~ends ~breaks : resolved =
  let location = Env.locate head.env head.source loop_at in
  let frames = ends @ breaks in
  let varies = Symbols.mentions_fresh_since loop.mark in
  let assumes_recursive =
    Charges.count_recursive_costs_assumed tracker > loop.recursive_costs_mark
  in
  let constant_count =
    if assumes_recursive then None
    else
      Option.bind iterations (fun iterations ->
          List.find_map
            (fun bound ->
              match Logic.normalize_linear bound with
              | Logic.Integer count when Z.gt count Z.one -> Some (iterations, count)
              | _ -> None)
            iteration_bounds)
  in
  let resolved_costs =
    List.map
      (fun cost ->
        let measure_spent state =
          Costs.since
            ~start:(State.lookup_spent head cost.counter)
            (State.lookup_spent state cost.counter)
        in
        let spends_potential =
          List.exists (fun frame -> Costs.mentions_potential (measure_spent frame)) frames
        in
        let resolved_rule =
          match cost.rule with
          | Clause_bound { written; gained_at_head } ->
              let moves_in_potential () =
                let held_at_head =
                  Costs.list_potentials
                    (Logic.normalize_linear (cost.measure_gained Whole_potential head))
                in
                let is_moved_in term =
                  Costs.mentions_potential term && not (List.mem term held_at_head)
                in
                List.exists
                  (fun frame -> Costs.grows_with ~varies:is_moved_in (measure_spent frame))
                  frames
              in
              let gain =
                if Option.is_none gained_at_head || not spends_potential then No_gain
                else if moves_in_potential () then Potential_without_elements
                else Whole_potential
              in
              Option.iter
                (fun gained ->
                  State.assume_raw head (Logic.equal gained (cost.measure_gained gain head)))
                gained_at_head;
              let emit_exits moment exits =
                List.iter
                  (fun (exit_state : State.t) ->
                    oblige_clause exit_state cost written ~moment
                      ~since:
                        (Logic.add
                           (Logic.subtract (State.lookup_spent exit_state cost.counter) cost.entry)
                           (cost.measure_gained gain exit_state)))
                  exits
              in
              emit_exits Catalog.Prover.After_iteration ends;
              emit_exits Catalog.Prover.Where_left breaks;
              Resolved_clause { written; gain }
          | Per_iteration rules -> (
              let all_facts = facts @ List.map (fun (frame : State.t) -> frame.condition) frames in
              let measure_most (gain, per) =
                let gained_before = cost.measure_gained gain head in
                let spent =
                  List.map
                    (fun frame ->
                      let gained = Logic.subtract (cost.measure_gained gain frame) gained_before in
                      if gain = No_gain then measure_spent frame
                      else Logic.normalize_linear (Logic.add (measure_spent frame) gained))
                    frames
                in
                let candidates =
                  if gain = Potential_without_elements then
                    List.map
                      (fun amt -> Logic.normalize_linear (Costs.take_potential_as_zero amt))
                      spent
                  else spent
                in
                let most =
                  match candidates with
                  | [] -> Costs.zero
                  | first :: rest -> List.fold_left Logic.larger first rest
                in
                (per, spent, most)
              in
              let rec find_bounded unbounded = function
                | [] -> Error unbounded
                | (gain, _) :: rest when gain <> No_gain && not spends_potential ->
                    find_bounded unbounded rest
                | ((gain, _) as rule) :: rest -> (
                    let per, spent, most = measure_most rule in
                    match Costs.find_cost_bound ~varies ~facts:all_facts most with
                    | Some bound -> Ok (gain, per, spent, bound)
                    | None ->
                        find_bounded
                          (if gain = Whole_potential_deducted then unbounded else most :: unbounded)
                          rest)
              in
              match find_bounded [] rules with
              | Ok (gain, per, spent, bound) ->
                  State.assume_raw head (Logic.equal per bound);
                  let one_iteration_bound =
                    match constant_count with
                    | Some (iterations, count)
                      when cost.counter.counting = Units && gain = No_gain && not spends_potential
                      ->
                        let spent_at_head = State.lookup_spent head cost.counter in
                        let bound_term = Logic.add cost.entry (Logic.at_least_zero per) in
                        State.assume head
                          Logic.(
                            less_equal iterations (Integer count)
                            ==> less_equal spent_at_head bound_term);
                        Some { spent_at_head; bound = bound_term }
                    | _ -> None
                  in
                  List.iter2
                    (fun (exit_state : State.t) spent ->
                      State.assert_ exit_state
                        (Check.make ~holds_when:cost.holds_when location
                           Iteration_above_inferred_bound
                           (make_count_bound ~counter:cost.counter ~at:spent ~bound:per)))
                    frames spent;
                  Resolved_per_iteration { rules; one_iteration_bound }
              | Error unbounded ->
                  let parts =
                    match
                      List.map (Costs.list_unbounded_parts ~varies ~facts:all_facts) unbounded
                    with
                    | [] -> []
                    | first :: rest ->
                        List.filter (fun part -> List.for_all (List.mem part) rest) first
                  in
                  State.assert_ { head with condition = under }
                    (Check.make ~holds_when:cost.holds_when location
                       (Unbounded_iteration_cost
                          (explain_unbounded_iteration tracker head cost.counter
                             ~changed:loop.changed ~parts))
                       (Logic.Boolean false));
                  Resolved_per_iteration { rules; one_iteration_bound = None })
        in
        { cost with rule = resolved_rule })
      loop.costs
  in
  { resolved_costs; mark = loop.mark; recursive_costs_mark = loop.recursive_costs_mark }

let leave (tracker : State.cost_tracker) ~(clause_at : State.t) (exit_state : State.t)
    (loop : resolved) ~iterations ~most =
  let iterations = Option.value iterations ~default:Costs.zero in
  let assumes_recursive =
    Charges.count_recursive_costs_assumed tracker > loop.recursive_costs_mark
  in
  let spent =
    List.map
      (fun cost ->
        let at = State.lookup_spent exit_state cost.counter in
        match cost.rule with
        | Resolved_clause { written; gain } ->
            let amount =
              read_amount ~emit_checks:false
                { clause_at with sink = exit_state.sink; condition = exit_state.condition }
                written
            in
            let counted =
              match cost.counter.counting with
              | Units when assumes_recursive -> Costs.bound amount
              | Units -> Costs.units amount
              | At_most -> Charges.declare_bounded_amount exit_state amount
              | Exactly -> amount
            in
            ( cost.counter,
              Logic.add
                (Logic.subtract (Logic.add cost.entry counted) (cost.measure_gained gain clause_at))
                (Costs.since ~start:(State.lookup_spent clause_at cost.counter) at) )
        | Resolved_per_iteration { rules; one_iteration_bound } -> (
            List.iter
              (fun (gain, per) ->
                let banked = Logic.add at (cost.measure_gained gain exit_state) in
                if cost.counter.counting <> Exactly then
                  List.iter
                    (fun bound_iters ->
                      State.assume exit_state
                        Logic.(
                          conjunction
                            [
                              less_equal banked (add cost.entry (multiply iterations per));
                              less_equal (int 0) iterations;
                              less_equal iterations bound_iters;
                              less_equal (int 0) per;
                            ]
                          ==> less_equal banked (add cost.entry (multiply bound_iters per))))
                    most)
              rules;
            ( cost.counter,
              match one_iteration_bound with
              | Some { spent_at_head; bound } ->
                  Logic.add bound (Costs.since ~start:spent_at_head at)
              | None -> at )))
      loop.resolved_costs
  in
  State.set_spent exit_state spent

let leave_counted (tracker : State.cost_tracker) ~clause_at exit_state (loop : resolved) ~iterations
    ~most ~count ~facts =
  let varies = Symbols.mentions_fresh_since loop.mark in
  leave tracker ~clause_at exit_state loop ~iterations
    ~most:(most @ Costs.list_upper_bounds ~varies ~facts count)
