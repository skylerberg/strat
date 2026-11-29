let lower_fork ~lower_statements ~havoc_provided_mut (ctx : Lower_state.context) (store : Store.t)
    ~concurrent ~branches : Vc.block * Lower_state.outcome =
  let env = Theory.env ctx.theory in
  let branch_results =
    List.mapi
      (fun index (branch : Mir.block) ->
        let b_vc, b_out =
          lower_statements ctx { store with element_accesses = [] } branch.statements
        in
        let modified_parts = Lower_state.collect_modified_parts ctx store [ branch ] in
        let modified = List.sort_uniq compare (List.map fst modified_parts) in
        (index, b_vc, b_out, modified_parts, modified))
      branches
  in
  let fork_vc =
    Vc.branch
      (List.map
         (fun (_, b_vc, _, _, _) -> ({ guard = Logic.Boolean true; body = b_vc } : Vc.arm))
         branch_results)
  in
  let all_accesses =
    List.concat_map
      (fun (_, _, (b_out : Lower_state.outcome), _, _) ->
        let ft =
          match b_out.fallthrough with Some (_, s) -> s.Store.element_accesses | None -> []
        in
        let cn =
          List.concat_map
            (fun ({ store = s; _ } : Lower_state.cancel_exit) -> s.Store.element_accesses)
            b_out.cancels
        in
        ft @ cn)
      branch_results
  in
  let apply_modified acc (b_store : Store.t) modified =
    List.fold_left
      (fun s key ->
        match key with
        | Locals.Core_local Self -> (
            match (b_store.self, b_store.self_type) with
            | Some term, Some ty ->
                let s = Store.bind_self s ty term in
                if Store.is_known_valid b_store ty term then Store.note_valid s ty term else s
            | _ -> s)
        | _ -> (
            match (Locals.find_opt key b_store.locals, Locals.find_opt key b_store.types) with
            | Some term, Some ty ->
                let s = Store.bind s key ty term in
                if Store.is_known_valid b_store ty term then Store.note_valid s ty term else s
            | _ -> s))
      acc modified
  in
  let indexed_cancels =
    List.concat_map
      (fun (index, _, (b_out : Lower_state.outcome), _, _) ->
        List.map (fun cancel -> (index, cancel)) b_out.cancels)
      branch_results
  in
  let all_can_fallthrough =
    List.for_all
      (fun (_, _, (b_out : Lower_state.outcome), _, _) -> Option.is_some b_out.fallthrough)
      branch_results
  in
  let normal_store_opt =
    if not all_can_fallthrough then None
    else
      let guards, normal_store =
        List.fold_left
          (fun (gs, acc) (_, _, (b_out : Lower_state.outcome), _, modified) ->
            match b_out.fallthrough with
            | Some (prefix, b_store) ->
                let acc = apply_modified acc b_store modified in
                let acc =
                  Store.spend acc (fun counter ->
                      Costs.since
                        ~start:(Store.lookup_spent store counter)
                        (Store.lookup_spent b_store counter))
                in
                (gs @ prefix, acc)
            | None -> (gs, acc))
          ([], store) branch_results
      in
      Some (Logic.conjunction guards, normal_store)
  in
  let cancel_vc, outcome_store_opt =
    match indexed_cancels with
    | [] -> ([], Option.map snd normal_store_opt)
    | (_, ({ winner = winner_local; _ } : Lower_state.cancel_exit)) :: _ ->
        let winner_key = Locals.make_key ctx.infos winner_local in
        let winner_ty =
          Encoding.substitute_type env ctx.substitution ctx.infos.(winner_local).type_
        in
        let winner_sym =
          Logic.Symbol
            (Symbols.fresh (Theory.symbols ctx.theory) "fork.winner" (Encoding.sort_of winner_ty))
        in
        let havoc_vc, cancel_outcomes =
          List.fold_left
            (fun (vc_acc, outcomes_acc)
                 (branch_idx, ({ path; number; store = c_store; _ } : Lower_state.cancel_exit)) ->
              let sibling_parts =
                List.concat_map
                  (fun (other_idx, _, _, other_parts, _) ->
                    if other_idx = branch_idx then []
                    else List.filter (fun (key, _) -> key <> winner_key) other_parts)
                  branch_results
              in
              let h_vc, h_store = Store.havoc_parts ctx.theory c_store sibling_parts in
              let h_store =
                match ctx.charges with
                | Some tracker when not ctx.is_ghost ->
                    let sibling_typed =
                      List.filter_map
                        (fun key ->
                          match key with
                          | Locals.Core_local Self ->
                              Option.map (fun ty -> (key, ty)) store.self_type
                          | _ -> Option.map (fun ty -> (key, ty)) (Locals.find_opt key store.types))
                        (List.sort_uniq compare (List.map fst sibling_parts))
                    in
                    Charges.spend_forgotten tracker sibling_typed ~before:store ~after:h_store
                | _ -> h_store
              in
              let eq_num = Logic.equal winner_sym (Logic.int number) in
              ( vc_acc @ h_vc,
                outcomes_acc
                @ [
                    ( Logic.conjunction (eq_num :: path),
                      eq_num,
                      Store.bind h_store winner_key winner_ty winner_sym );
                  ] ))
            ([], []) indexed_cancels
        in
        let normal_outcomes =
          match normal_store_opt with
          | Some (normal_guard, normal_store) ->
              let eq_zero = Logic.equal winner_sym (Logic.int 0) in
              [
                ( Logic.(normal_guard &&& eq_zero),
                  eq_zero,
                  Store.bind normal_store winner_key winner_ty winner_sym );
              ]
          | None -> []
        in
        let all_outcomes = normal_outcomes @ cancel_outcomes in
        let winner_constraint =
          Vc.assume (Logic.disjunction (List.map (fun (cond, _, _) -> cond) all_outcomes))
        in
        let merged =
          Lower_state.merge_exit_stores
            (List.map (fun (_, eq_cond, s) -> (eq_cond, s)) all_outcomes)
        in
        (havoc_vc @ winner_constraint, merged)
  in
  match outcome_store_opt with
  | None -> (fork_vc @ cancel_vc, Lower_state.terminated)
  | Some joined_store ->
      let alias_vc, joined_store =
        List.fold_left
          (fun (vc, s) (access : Store.element_access) ->
            let a_vc, s =
              Lower_state.note_element_access ctx s ~node:access.node ~origin:access.origin
                ~guard:access.guard access.region
            in
            (vc @ a_vc, s))
          ([], joined_store) (List.rev all_accesses)
      in
      let wait_vc, joined_store =
        match (concurrent, ctx.charges) with
        | true, Some tracker when not ctx.is_ghost ->
            Charges.spend_wait_for_tasks tracker joined_store
        | _ -> ([], joined_store)
      in
      let prov_vc, joined_store =
        if indexed_cancels <> [] && ctx.provided_mut <> [] then havoc_provided_mut ctx joined_store
        else ([], joined_store)
      in
      (fork_vc @ cancel_vc @ wait_vc @ prov_vc @ alias_vc, Lower_state.continue_with joined_store)

let lower_resume ~lower_statements (ctx : Lower_state.context) (store : Store.t) ~winner ~exits :
    Vc.block * Lower_state.outcome =
  let env = Theory.env ctx.theory in
  let winner_vc, winner_term = Lower_state.read_root ctx store (Local winner) in
  let arm_results =
    List.mapi
      (fun index (exit : Mir.early_exit) ->
        let guard = Logic.equal winner_term (Logic.int (index + 1)) in
        let arm_store =
          match exit.returned with
          | Some ret_local ->
              let key = Locals.make_key ctx.infos ret_local in
              if Locals.mem key store.locals then store
              else
                let ty =
                  Encoding.substitute_type env ctx.substitution ctx.infos.(ret_local).type_
                in
                let fresh =
                  Logic.Symbol
                    (Symbols.fresh (Theory.symbols ctx.theory) "resume.ret" (Encoding.sort_of ty))
                in
                Store.note_valid (Store.bind store key ty fresh) ty fresh
          | None -> store
        in
        let vc, out = lower_statements ctx arm_store exit.resumed.statements in
        (guard, vc, out))
      exits
  in
  let normal_guard = Logic.equal winner_term (Logic.int 0) in
  let branch_vc =
    Vc.branch
      (List.map (fun (guard, body, _) -> ({ guard; body } : Vc.arm)) arm_results
      @ [ { guard = normal_guard; body = [] } ])
  in
  let live_exits =
    (normal_guard, store)
    :: List.filter_map
         (fun (guard, _, (out : Lower_state.outcome)) ->
           Option.map (fun (prefix, s) -> (Logic.conjunction (guard :: prefix), s)) out.fallthrough)
         arm_results
  in
  let breaks =
    List.concat_map
      (fun (guard, _, (out : Lower_state.outcome)) -> Lower_state.guard_exits guard out.breaks)
      arm_results
  in
  let returns =
    List.concat_map
      (fun (guard, _, (out : Lower_state.outcome)) -> Lower_state.guard_returns guard out.returns)
      arm_results
  in
  let yields =
    List.concat_map
      (fun (guard, _, (out : Lower_state.outcome)) -> Lower_state.guard_yields guard out.yields)
      arm_results
  in
  let cancels =
    List.concat_map
      (fun (guard, _, (out : Lower_state.outcome)) -> Lower_state.guard_cancels guard out.cancels)
      arm_results
  in
  match Lower_state.merge_exit_stores live_exits with
  | None ->
      ( winner_vc @ branch_vc,
        { fallthrough = None; breaks; continues = []; returns; yields; cancels } )
  | Some post_store ->
      let exit_guard = Logic.disjunction (List.map fst live_exits) in
      ( winner_vc @ branch_vc @ Vc.guard exit_guard,
        {
          fallthrough = Some ([ exit_guard ], post_store);
          breaks;
          continues = [];
          returns;
          yields;
          cancels;
        } )

let lower_cancel ~havoc_provided_mut (ctx : Lower_state.context) (store : Store.t) ~winner ~number
    ~returned : Vc.block * Lower_state.outcome =
  let env = Theory.env ctx.theory in
  let ret_vc, cancel_store =
    match returned with
    | Some (op, target_local) ->
        let vc, term = Lower_state.read_operand ctx store op in
        let ty = Encoding.substitute_type env ctx.substitution ctx.infos.(target_local).type_ in
        let key = Locals.make_key ctx.infos target_local in
        (vc, Store.bind store key ty term)
    | None -> ([], store)
  in
  let winner_key = Locals.make_key ctx.infos winner in
  let winner_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(winner).type_ in
  let cancel_store = Store.bind cancel_store winner_key winner_ty (Logic.int number) in
  let prov_vc, cancel_store = havoc_provided_mut ctx cancel_store in
  ( ret_vc @ prov_vc,
    {
      Lower_state.terminated with
      cancels = [ { path = []; winner; number; store = cancel_store } ];
    } )
