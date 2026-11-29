let havoc_places vc (ctx : Places.context) (store : Store.t) places =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  List.fold_left
    (fun store place ->
      let ty = Encoding.compute_place_type env ctx.substitution ctx.infos place in
      let fresh = Symbols.fresh symbols "provided.mut" (Encoding.sort_of ty) in
      Vc.emit_assume vc (Validity_theory.make_valid_term env ty fresh);
      Store.note_valid (Places.write_place vc ctx store place fresh) ty fresh)
    store places

let havoc_provided_mut vc (ctx : Places.context) (store : Store.t) =
  havoc_places vc ctx store ctx.provided_mut

let lower_provide ~lower_block vc (ctx : Places.context) (store : Store.t) ~target ~provided ~body :
    Places.outcome =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let provider_potential =
    lazy
      (List.fold_left
         (fun total (item : Mir.provided) ->
           let term =
             snd
               (Vc.build (fun builder ->
                    Places.read_operand builder { ctx with is_ghost = true } store item.value))
           in
           Logic.add total
             (Potentials.compute_potential env symbols
                (Encoding.substitute_type env ctx.substitution item.type_)
                term))
         Costs.zero provided)
  in
  let provided_mut =
    List.filter_map
      (fun (item : Mir.provided) ->
        if item.mode = Mut then
          match item.value with
          | Borrow { place; _ } | Use { place; _ } | Take { place; _ } ->
              Some { place with Mir.projections = [] }
          | Immediate _ -> None
        else None)
      provided
  in
  let refresh builder next_store =
    let refreshed =
      Charges.spend_provided (havoc_places builder ctx next_store provided_mut) provider_potential
    in
    { refreshed with provided_blocks = store.provided_blocks }
  in
  let inner_exits : Places.exit_handlers =
    {
      on_return =
        (fun builder path s val_opt orig ->
          ctx.exits.on_return builder path (refresh builder s) val_opt orig);
      on_continue = (fun builder path s -> ctx.exits.on_continue builder path (refresh builder s));
      on_yield =
        (fun builder s mode term y orig ->
          ctx.exits.on_yield builder (refresh builder s) mode term y orig);
    }
  in
  let out : Places.block_outcome =
    lower_block vc
      { ctx with provided_mut = provided_mut @ ctx.provided_mut; exits = inner_exits }
      (Store.push_provided store provided)
      body
  in
  let breaks =
    List.map (fun (exit_ : Places.exit) -> { exit_ with store = refresh vc exit_.store }) out.breaks
  and cancels =
    List.map (fun (c : Places.cancel_exit) -> { c with store = refresh vc c.store }) out.cancels
  in
  match out.value with
  | None -> { Places.terminated with breaks; cancels }
  | Some (next_store, term) ->
      let next_store = Places.write_place vc ctx (refresh vc next_store) target term in
      { fallthrough = Some next_store; breaks; cancels }

let lower_resume ~lower_statements vc (ctx : Places.context) (store : Store.t) ~winner ~exits :
    Places.outcome =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let winner_term = Places.read_place vc ctx store { root = Local winner; projections = [] } in
  let arm_results =
    List.mapi
      (fun index (exit : Mir.early_exit) ->
        let guard = Logic.equal winner_term (Logic.int (index + 1)) in
        let body, out =
          Vc.build (fun builder ->
              let arm_store =
                match exit.returned with
                | Some ret_local ->
                    let key = Locals.make_key ctx.infos ret_local in
                    if Locals.mem key store.locals then store
                    else
                      let ty =
                        Encoding.substitute_type env ctx.substitution ctx.infos.(ret_local).type_
                      in
                      let fresh = Symbols.fresh symbols "resume.ret" (Encoding.sort_of ty) in
                      Vc.emit_assume builder (Encoding.make_in_range ty fresh);
                      Vc.emit_assume builder (Validity_theory.make_valid_term env ty fresh);
                      Store.note_valid (Store.bind store key ty fresh) ty fresh
                | None -> store
              in
              lower_statements builder
                { ctx with path = guard :: ctx.path }
                arm_store exit.resumed.statements)
        in
        (guard, body, out))
      exits
  in
  Vc.emit_branch vc (List.map (fun (guard, body, _) -> ({ guard; body } : Vc.arm)) arm_results);
  let normal_guard = Logic.equal winner_term (Logic.int 0) in
  let live_arms =
    List.filter_map
      (fun (guard, body, (out : Places.outcome)) ->
        Option.map (fun s -> (Logic.( &&& ) guard (Vc.top_guards body), s)) out.fallthrough)
      arm_results
  in
  Vc.emit_guard vc (Logic.disjunction (normal_guard :: List.map fst live_arms));
  let breaks =
    List.concat_map (fun (g, _, (o : Places.outcome)) -> Places.guard_exits g o.breaks) arm_results
  and cancels =
    List.concat_map
      (fun (g, _, (o : Places.outcome)) -> Places.guard_cancels g o.cancels)
      arm_results
  in
  let post_store =
    List.fold_left
      (fun acc (cond, arm_store) ->
        if ctx.bound_vars = [] then Store.merge ~vc ~symbols ~condition:cond arm_store acc
        else Store.merge ~condition:cond arm_store acc)
      store live_arms
  in
  { fallthrough = Some post_store; breaks; cancels }

let lower_fork ~lower_statements vc (ctx : Places.context) (store : Store.t) ~concurrent ~branches
    ~exits : Places.outcome =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let own_winner = if concurrent then Option.map fst exits else None in
  let is_own (exit_ : Places.cancel_exit) = own_winner = Some exit_.winner in
  let branch_results =
    List.mapi
      (fun index (branch : Mir.block) ->
        let body, out =
          Vc.build (fun b ->
              lower_statements b ctx { store with element_accesses = [] } branch.statements)
        in
        let modified_parts = Frame_analysis.collect_modified_parts ctx store [ branch ] in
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
      (fun (idx, _, (out : Places.outcome), _, _) ->
        List.filter_map (fun c -> if is_own c then Some (idx, c) else None) out.cancels)
      branch_results
  and outer_cancels =
    List.concat_map
      (fun (_, _, (out : Places.outcome), _, _) ->
        List.filter (fun c -> not (is_own c)) out.cancels)
      branch_results
  and outer_breaks =
    List.concat_map (fun (_, _, (out : Places.outcome), _, _) -> out.breaks) branch_results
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
        let winner_sym = Symbols.fresh symbols "fork.winner" (Encoding.sort_of winner_ty) in
        let cancel_outcomes =
          List.map
            (fun ( branch_idx,
                   ({ path; number; returned_key; store = c_store; _ } : Places.cancel_exit) ) ->
              let is_exit_key key =
                key = winner_key || Option.fold ~none:false ~some:(( = ) key) returned_key
              in
              let sibling_parts =
                List.concat_map
                  (fun (other_idx, _, _, other_parts, _) ->
                    if other_idx = branch_idx then []
                    else List.filter (fun (key, _) -> not (is_exit_key key)) other_parts)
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
              (number, path, cond, Store.bind h_store winner_key winner_ty winner_sym))
            indexed_cancels
        in
        let paths_by_number =
          List.fold_left
            (fun acc (number, path, _, _) ->
              let path_term = Logic.conjunction path in
              match List.assoc_opt number acc with
              | Some existing -> (number, path_term :: existing) :: List.remove_assoc number acc
              | None -> (number, [ path_term ]) :: acc)
            [] cancel_outcomes
        in
        List.iter
          (fun (number, paths) ->
            Vc.emit_assume vc
              (Logic.( ==> ) (Logic.equal winner_sym (Logic.int number)) (Logic.disjunction paths)))
          paths_by_number;
        let all_outcomes =
          let cancels = List.map (fun (_, _, cond, s) -> (cond, s)) cancel_outcomes in
          match normal_store_opt with
          | Some n_store ->
              ( Logic.equal winner_sym (Logic.int 0),
                Store.bind n_store winner_key winner_ty winner_sym )
              :: cancels
          | None ->
              Vc.emit_assume vc
                (Logic.disjunction
                   (List.map
                      (fun (number, _) -> Logic.equal winner_sym (Logic.int number))
                      paths_by_number));
              cancels
        in
        Places.merge_exit_stores all_outcomes
  in
  match outcome_store_opt with
  | None -> { Places.terminated with breaks = outer_breaks; cancels = outer_cancels }
  | Some joined -> (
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
      let joined = if ctx.provided_mut <> [] then havoc_provided_mut vc ctx joined else joined in
      match exits with
      | Some (winner, resume_exits) ->
          let res = lower_resume ~lower_statements vc ctx joined ~winner ~exits:resume_exits in
          { res with breaks = outer_breaks @ res.breaks; cancels = outer_cancels @ res.cancels }
      | None -> { Places.fallthrough = Some joined; breaks = outer_breaks; cancels = outer_cancels }
      )

let lower_cancel vc (ctx : Places.context) (store : Store.t) ~winner ~number ~returned :
    Places.outcome =
  let env = ctx.runner.env in
  let returned_key, cancel_store =
    match returned with
    | Some (op, target_local) ->
        let term = Places.read_operand vc ctx store op in
        let ty = Encoding.substitute_type env ctx.substitution ctx.infos.(target_local).type_ in
        let key = Locals.make_key ctx.infos target_local in
        let bound = Store.bind store key ty term in
        let bound =
          if Store.is_known_valid store ty term then Store.note_valid bound ty term else bound
        in
        (Some key, bound)
    | None -> (None, store)
  in
  let winner_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(winner).type_ in
  let cancel_store =
    havoc_provided_mut vc ctx
      (Store.bind cancel_store (Locals.make_key ctx.infos winner) winner_ty (Logic.int number))
  in
  {
    Places.terminated with
    cancels = [ { path = []; winner; number; returned_key; store = cancel_store } ];
  }
