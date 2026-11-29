let lower_fork ~lower_statements ~havoc_provided_mut vc (ctx : Places.context) (store : Store.t)
    ~concurrent ~branches : Places.outcome =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let branch_results =
    List.mapi
      (fun index (branch : Mir.block) ->
        let body, out =
          Vc.build (fun b ->
              lower_statements b ctx { store with element_accesses = [] } branch.statements)
        in
        let modified_parts = Places.collect_modified_parts ctx store [ branch ] in
        (index, body, out, modified_parts, List.sort_uniq compare (List.map fst modified_parts)))
      branches
  in
  Vc.emit_branch vc
    (List.map
       (fun (_, body, _, _, _) -> ({ guard = Logic.Boolean true; body } : Vc.arm))
       branch_results);
  let all_accesses =
    List.concat_map
      (fun (_, _, (out : Places.outcome), _, _) ->
        let ft = Option.fold ~none:[] ~some:(fun s -> s.Store.element_accesses) out.fallthrough in
        let cn =
          List.concat_map (fun (c : Places.cancel_exit) -> c.store.element_accesses) out.cancels
        in
        ft @ cn)
      branch_results
  in
  let apply_modified acc (b_store : Store.t) modified =
    List.fold_left
      (fun s key ->
        match (Locals.find_opt key b_store.locals, Locals.find_opt key b_store.types) with
        | Some term, Some ty ->
            let s = Store.bind s key ty term in
            if Store.is_known_valid b_store ty term then Store.note_valid s ty term else s
        | _ -> s)
      acc modified
  in
  let indexed_cancels =
    List.concat_map
      (fun (idx, _, (out : Places.outcome), _, _) -> List.map (fun c -> (idx, c)) out.cancels)
      branch_results
  in
  let normal_store_opt =
    if
      not
        (List.for_all
           (fun (_, _, (out : Places.outcome), _, _) -> Option.is_some out.fallthrough)
           branch_results)
    then None
    else
      Some
        (List.fold_left
           (fun acc (_, _, (out : Places.outcome), _, modified) ->
             match out.fallthrough with
             | Some b_store ->
                 Store.spend (apply_modified acc b_store modified) (fun counter ->
                     Costs.since
                       ~start:(Store.lookup_spent store counter)
                       (Store.lookup_spent b_store counter))
             | None -> acc)
           store branch_results)
  in
  let outcome_store_opt =
    match indexed_cancels with
    | [] -> normal_store_opt
    | (_, ({ winner = winner_local; _ } : Places.cancel_exit)) :: _ ->
        let winner_key = Locals.make_key ctx.infos winner_local in
        let winner_ty =
          Encoding.substitute_type env ctx.substitution ctx.infos.(winner_local).type_
        in
        let winner_sym =
          Logic.Symbol (Symbols.fresh symbols "fork.winner" (Encoding.sort_of winner_ty))
        in
        let cancel_outcomes =
          List.map
            (fun (branch_idx, ({ path; number; store = c_store; _ } : Places.cancel_exit)) ->
              let sibling_parts =
                List.concat_map
                  (fun (other_idx, _, _, other_parts, _) ->
                    if other_idx = branch_idx then []
                    else List.filter (fun (key, _) -> key <> winner_key) other_parts)
                  branch_results
              in
              let h_store = Store.havoc_parts vc env symbols c_store sibling_parts in
              let h_store =
                match ctx.charges with
                | Some tracker when not ctx.is_ghost ->
                    let sibling_typed =
                      List.filter_map
                        (fun key ->
                          Option.map (fun ty -> (key, ty)) (Locals.find_opt key store.types))
                        (List.sort_uniq compare (List.map fst sibling_parts))
                    in
                    Charges.spend_forgotten tracker sibling_typed ~before:store ~after:h_store
                | _ -> h_store
              in
              let cond = Logic.conjunction (Logic.equal winner_sym (Logic.int number) :: path) in
              (cond, Store.bind h_store winner_key winner_ty winner_sym))
            indexed_cancels
        in
        let all_outcomes =
          match normal_store_opt with
          | Some n_store ->
              ( Logic.equal winner_sym (Logic.int 0),
                Store.bind n_store winner_key winner_ty winner_sym )
              :: cancel_outcomes
          | None -> cancel_outcomes
        in
        Places.merge_exit_stores all_outcomes
  in
  match outcome_store_opt with
  | None -> Places.terminated
  | Some joined ->
      let joined =
        List.fold_left
          (fun s (access : Store.element_access) ->
            Places.note_element_access vc ctx s ~node:access.node ~origin:access.origin
              ~guard:access.guard access.region)
          joined (List.rev all_accesses)
      in
      let joined =
        match (concurrent, ctx.charges) with
        | true, Some tracker when not ctx.is_ghost -> Charges.spend_wait_for_tasks vc tracker joined
        | _ -> joined
      in
      let joined =
        if indexed_cancels <> [] && ctx.provided_mut <> [] then havoc_provided_mut vc ctx joined
        else joined
      in
      Places.continue_with joined

let lower_resume ~lower_statements vc (ctx : Places.context) (store : Store.t) ~winner ~exits :
    Places.outcome =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let winner_term = Places.read_place vc ctx store { root = Local winner; projections = [] } in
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
                  Logic.Symbol (Symbols.fresh symbols "resume.ret" (Encoding.sort_of ty))
                in
                Store.note_valid (Store.bind store key ty fresh) ty fresh
          | None -> store
        in
        let body, out =
          Vc.build (fun b -> lower_statements b ctx arm_store exit.resumed.statements)
        in
        (guard, body, out))
      exits
  in
  let normal_guard = Logic.equal winner_term (Logic.int 0) in
  Vc.emit_branch vc
    (List.map (fun (guard, body, _) -> ({ guard; body } : Vc.arm)) arm_results
    @ [ { guard = normal_guard; body = [] } ]);
  let live_exits =
    (normal_guard, store)
    :: List.filter_map
         (fun (guard, _, (out : Places.outcome)) ->
           Option.map (fun s -> (guard, s)) out.fallthrough)
         arm_results
  in
  let breaks =
    List.concat_map (fun (g, _, (o : Places.outcome)) -> Places.guard_exits g o.breaks) arm_results
  and cancels =
    List.concat_map
      (fun (g, _, (o : Places.outcome)) -> Places.guard_cancels g o.cancels)
      arm_results
  in
  match Places.merge_exit_stores live_exits with
  | None -> { fallthrough = None; breaks; cancels }
  | Some post_store ->
      Vc.emit_guard vc (Logic.disjunction (List.map fst live_exits));
      { fallthrough = Some post_store; breaks; cancels }

let lower_cancel ~havoc_provided_mut vc (ctx : Places.context) (store : Store.t) ~winner ~number
    ~returned : Places.outcome =
  let env = ctx.runner.env in
  let cancel_store =
    match returned with
    | Some (op, target_local) ->
        let term = Places.read_operand vc ctx store op in
        let ty = Encoding.substitute_type env ctx.substitution ctx.infos.(target_local).type_ in
        Store.bind store (Locals.make_key ctx.infos target_local) ty term
    | None -> store
  in
  let winner_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(winner).type_ in
  let cancel_store =
    havoc_provided_mut vc ctx
      (Store.bind cancel_store (Locals.make_key ctx.infos winner) winner_ty (Logic.int number))
  in
  { Places.terminated with cancels = [ { path = []; winner; number; store = cancel_store } ] }
