type exit = { exited : State.symbolic_state; exit_locals : Locals.local list }

type branch = {
  read : State.symbolic_state -> State.symbolic_state option * exit list;
  read_end : State.symbolic_state -> State.symbolic_state option;
  list_changed_parts : State.symbolic_state -> State.changed_part list;
}

type outcomes = { ended : State.symbolic_state option; exits : exit list }

let read_alone (symbolic_state : State.symbolic_state) branch =
  let ended, exits = branch.read (snd (Facts.suppose symbolic_state "branch")) in
  { ended; exits }

let read_end_of_every_branch (symbolic_state : State.symbolic_state) branches alone =
  if List.exists (fun outcomes -> Option.is_none outcomes.ended) alone then None
  else
    State.run_without_obligations symbolic_state (fun without ->
        List.fold_left
          (fun after_earlier branch -> Option.bind after_earlier branch.read_end)
          (Some (snd (Facts.suppose without "ended")))
          branches)

let parts_overlap (first : State.changed_part) (second : State.changed_part) =
  first.root = second.root
  && (Types.is_field_path_prefix first.fields second.fields
     || Types.is_field_path_prefix second.fields first.fields)

let assume_an_outcome (symbolic_state : State.symbolic_state) (left : State.symbolic_state) parts
    outcomes =
  let amounts =
    List.map (fun (counter, _) -> (counter, Facts.declare_fresh left "spent" Logic.Int)) left.spent
  in
  let describe (at : State.symbolic_state) =
    Logic.conjunction
      (List.filter_map
         (fun part ->
           match (Encoding.find_changed_part left part, Encoding.find_changed_part at part) with
           | Some (_, value), Some (_, value_at) -> Some (Logic.equal value value_at)
           | _ -> None)
         parts
      @ List.map
          (fun (counter, amount) ->
            Logic.equal amount
              (Cost_bounds.Cost_expression.exact
                 (Counters.find_cost_since at ~entry:symbolic_state counter).charged))
          amounts)
  in
  Facts.assume left
    (Logic.disjunction
       (describe symbolic_state
       :: List.map
            (fun (at : State.symbolic_state) -> Logic.( &&& ) at.condition (describe at))
            outcomes));
  State.set_costs left
    (List.map
       (fun (counter, path_cost) ->
         let most =
           List.fold_left
             (fun most at ->
               Cost_bounds.Path_cost.most most
                 (Counters.find_cost_since at ~entry:symbolic_state counter))
             Cost_bounds.Path_cost.zero outcomes
         in
         let fork_cost =
           match List.assoc_opt counter amounts with
           | Some amount -> Costs.with_charged_exact most amount
           | None -> most
         in
         (counter, Cost_bounds.Path_cost.append path_cost fork_cost))
       left.spent)

let leave_other_branches (symbolic_state : State.symbolic_state) others exit =
  let _, left_early = Facts.suppose exit.exited "cancel" in
  let others =
    List.map
      (fun (branch, outcomes) ->
        ( List.filter
            (fun (part : State.changed_part) -> not (List.mem part.root exit.exit_locals))
            (branch.list_changed_parts left_early),
          Option.to_list outcomes.ended @ List.map (fun exit -> exit.exited) outcomes.exits ))
      others
  in
  let is_changed_by_one_branch (part : State.changed_part) =
    List.length (List.filter (fun (parts, _) -> List.exists (parts_overlap part) parts) others) = 1
  in
  List.fold_left
    (fun left (parts, outcomes) ->
      assume_an_outcome symbolic_state left (List.filter is_changed_by_one_branch parts) outcomes)
    (Kernel.forget_changes left_early (List.concat_map fst others))
    others

let read (symbolic_state : State.symbolic_state) origin ~concurrent branches =
  if concurrent then
    Obligations.check_ruled_out_uses symbolic_state origin
      (Types.make_capability_set [ Capability (Well_known.make_path Tasks) ]);
  let alone = List.map (read_alone symbolic_state) branches in
  let ended = read_end_of_every_branch symbolic_state branches alone in
  let with_outcomes = List.combine branches alone in
  let other_branches index = List.filteri (fun other _ -> other <> index) with_outcomes in
  let left =
    List.concat
      (List.mapi
         (fun index outcomes ->
           List.map (leave_other_branches symbolic_state (other_branches index)) outcomes.exits)
         alone)
  in
  let joined = Kernel.join_states (Option.to_list ended @ left) in
  if concurrent then Option.map Amounts.spend_wait_for_tasks joined else joined
