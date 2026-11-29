let extract_loop_invariants (ctx : Lower_state.context) (loop : Mir.loop) =
  let env = Theory.env ctx.theory in
  List.filter_map
    (function
      | Mir.Invariant formula -> (
          match Conditions.decide env ~substitution:ctx.substitution formula.holds_when with
          | Always | In_run _ -> Some formula
          | Elsewhere (Some undecided) ->
              Theory.note_undecided_condition ctx.theory undecided;
              None
          | Elsewhere None -> None)
      | Decreases _ | Cost _ -> None)
    loop.clauses

let extract_loop_decreases (ctx : Lower_state.context) (loop : Mir.loop) =
  let env = Theory.env ctx.theory in
  List.find_map
    (function
      | Mir.Decreases formulas ->
          let active =
            List.filter
              (fun (formula : Mir.formula) ->
                match Conditions.decide env ~substitution:ctx.substitution formula.holds_when with
                | Always | In_run _ -> true
                | Elsewhere (Some undecided) ->
                    Theory.note_undecided_condition ctx.theory undecided;
                    false
                | Elsewhere None -> false)
              formulas
          in
          if active = [] then None else Some active
      | Invariant _ | Cost _ -> None)
    loop.clauses

let assert_loop_invariants (ctx : Lower_state.context) (store : Store.t)
    (moment : Catalog.Prover.moment) (invariants : Mir.formula list) : Vc.block =
  let env = Theory.env ctx.theory in
  List.concat_map
    (fun (formula : Mir.formula) ->
      let spec_ctx =
        Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution
          ~holds_when:formula.holds_when store
      in
      let ev = Spec.eval spec_ctx formula in
      let check =
        Vc.make_check ~holds_when:formula.holds_when
          (Env.locate env ctx.source formula.origin)
          (Loop_invariant { clause = Env.quote ctx.source formula.origin; moment })
          ev.term
      in
      Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check)
    invariants

let assume_loop_invariants (ctx : Lower_state.context) (store : Store.t)
    (invariants : Mir.formula list) : Vc.block =
  List.concat_map
    (fun (formula : Mir.formula) ->
      let spec_ctx =
        Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution
          ~holds_when:formula.holds_when store
      in
      let ev = Spec.eval spec_ctx formula in
      Vc.assume_all ev.assumptions @ Vc.assume ev.term)
    invariants

let eval_loop_measures (ctx : Lower_state.context) (store : Store.t) (formulas : Mir.formula list) :
    Vc.block * Logic.term list =
  let env = Theory.env ctx.theory in
  let evals =
    List.map
      (fun (formula : Mir.formula) ->
        let spec_ctx =
          Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution
            ~holds_when:formula.holds_when store
        in
        let ev = Spec.eval spec_ctx formula in
        let ty = Encoding.substitute_type env ctx.substitution formula.type_ in
        (ev, Theory.make_rank ctx.theory ty ev.term))
      formulas
  in
  let vc =
    List.concat_map
      (fun ((ev : Spec.evaluated), _) -> Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions)
      evals
  in
  (vc, List.map snd evals)

let eval_compared_measure ~lower_statements (ctx : Lower_state.context) (store : Store.t)
    (compared : Mir.compared) : Logic.term option =
  let _, (out : Lower_state.outcome) = lower_statements ctx store compared.statements in
  match out.fallthrough with
  | None -> None
  | Some (_, after_store) ->
      let _, left = Lower_state.read_operand ctx after_store compared.left in
      let _, right = Lower_state.read_operand ctx after_store compared.right in
      Termination.make_compared_measure compared.comparison left right

let assume_measure_iterations (theory : Theory.t) ~iterations ~on_entry ~at_head =
  let last = Logic.Symbol (Symbols.fresh (Theory.symbols theory) "last" Logic.Int) in
  Vc.assume
    Logic.(
      equal iterations (int 0)
      ==> less_equal at_head on_entry
      &&& (greater_equal iterations (int 1)
          ==> (less_equal (int 0) last
              &&& less_equal (add (subtract iterations (int 1)) last) on_entry
              &&& less at_head last)))

let lower_while
    ~(lower_statements :
       Lower_state.context -> Store.t -> Mir.statement list -> Vc.block * Lower_state.outcome)
    ~(lower_block :
       Lower_state.context -> Store.t -> Mir.block -> Vc.block * Lower_state.block_outcome)
    (ctx : Lower_state.context) (store : Store.t) ~(loop : Mir.loop) ~(condition : Mir.block)
    ~(body : Mir.block) ~(failed : Mir.statement list) ~(compared : Mir.compared option) :
    Vc.block * Lower_state.outcome =
  let env = Theory.env ctx.theory in
  let loop_location = Env.locate env ctx.source loop.origin in
  let invariants = extract_loop_invariants ctx loop in
  let decreases = extract_loop_decreases ctx loop in
  let allows_forever =
    match ctx.termination with
    | Some termination -> Termination.allows_run_forever termination
    | None ->
        List.exists
          (function Types.Built_in Language.Builtin_capability.Run_forever -> true | _ -> false)
          (Types.list_capabilities env.available)
  in
  let entry_inv_vc = assert_loop_invariants ctx store On_entry invariants in
  let modified_parts =
    Lower_state.collect_modified_parts ctx store
      [ condition; body; { statements = failed; value = None } ]
  in
  let preserved_invariants = Lower_state.collect_preserved_invariants ctx store modified_parts in
  let changed_parts = Lower_state.build_changed_parts ctx store modified_parts in
  let cost_enter_vc, loop_costs_opt =
    match ctx.charges with
    | Some tracker when (not ctx.is_ghost) && store.costs.spent <> [] ->
        let vc, lc =
          Loop_costs.enter tracker ~source:ctx.source ~substitution:ctx.substitution store
            ~entry:store loop.clauses ~holds:changed_parts ~changed:changed_parts
        in
        (vc, Some (tracker, lc))
    | _ -> ([], None)
  in
  let havoc_vc, loop_store = Store.havoc_parts ctx.theory store modified_parts in
  let iter_decl_vc, iterations =
    match loop_costs_opt with
    | Some (_, lc) -> Loop_costs.declare_iterations ctx.theory lc
    | None -> ([], None)
  in
  let head_cost_vc, loop_store =
    match loop_costs_opt with
    | Some (_, lc) ->
        Loop_costs.enter_head ctx.theory ~source:ctx.source ~substitution:ctx.substitution
          loop_store lc ~iterations
    | None -> ([], loop_store)
  in
  let assume_inv_vc = assume_loop_invariants ctx loop_store invariants in
  let cond_vc, cond_out = lower_block ctx loop_store condition in
  match cond_out.value with
  | None ->
      ( entry_inv_vc @ cost_enter_vc @ havoc_vc @ iter_decl_vc @ head_cost_vc @ assume_inv_vc
        @ Vc.scope cond_vc,
        Lower_state.terminated )
  | Some (_, after_cond, cond_term) -> (
      let entered_store = Charges.spend_step after_cond in
      let head_measure_vc, head_measures =
        match decreases with
        | Some formulas ->
            let vc, terms = eval_loop_measures ctx loop_store formulas in
            (vc, Some (`Explicit (formulas, terms)))
        | None when allows_forever -> ([], None)
        | None -> (
            match Option.bind compared (eval_compared_measure ~lower_statements ctx loop_store) with
            | Some term -> ([], Some (`Compared (Option.get compared, term)))
            | None -> ([], None))
      in
      let iter_bound_vc, iteration_bounds =
        match (head_measures, iterations) with
        | Some (`Explicit ([ formula ], [ at_head ])), Some iters -> (
            let _, entry_terms = eval_loop_measures ctx store [ formula ] in
            match entry_terms with
            | [ on_entry ] ->
                ( assume_measure_iterations ctx.theory ~iterations:iters ~on_entry ~at_head,
                  [ Logic.add on_entry (Logic.int 1) ] )
            | _ -> ([], []))
        | Some (`Compared (cmp, at_head)), Some iters -> (
            match eval_compared_measure ~lower_statements ctx store cmp with
            | Some on_entry ->
                ( assume_measure_iterations ctx.theory ~iterations:iters ~on_entry ~at_head,
                  [ Logic.add on_entry (Logic.int 1) ] )
            | None -> ([], []))
        | _ -> ([], [])
      in
      let check_back_edge (next_store : Store.t) =
        let inv_vc = assert_loop_invariants ctx next_store After_iteration invariants in
        let preserved_vc =
          Lower_state.assert_preserved_invariants ctx loop_location next_store preserved_invariants
        in
        let term_vc =
          match head_measures with
          | Some (`Explicit (formulas, before_terms)) ->
              let m_vc, after_terms = eval_loop_measures ctx next_store formulas in
              m_vc
              @ Vc.assert_check
                  (Vc.make_check loop_location Loop_measure_may_not_decrease
                     (Logic.decreases_lexicographically before_terms after_terms))
          | Some (`Compared (cmp, before_term)) -> (
              match eval_compared_measure ~lower_statements ctx next_store cmp with
              | Some after_term ->
                  Vc.assert_check
                    (Vc.make_check loop_location Loop_measure_may_not_decrease
                       (Logic.decreases_lexicographically [ before_term ] [ after_term ]))
              | None -> [])
          | None -> (
              if allows_forever then []
              else
                match ctx.termination with
                | Some termination when Termination.ruled_out_run_forever termination <> [] ->
                    List.concat_map
                      (fun (cond, quotes) ->
                        Vc.assert_check
                          (Vc.make_check loop_location
                             (Unmeasured_loop_where_ruled_out { condition = quotes })
                             (Logic.not_ cond)))
                      (Termination.ruled_out_run_forever termination)
                | _ ->
                    Vc.assert_check
                      (Vc.make_check loop_location Loop_measure_may_not_decrease
                         (Logic.Boolean false)))
        in
        inv_vc @ preserved_vc @ term_vc
      in
      let body_ctx = { ctx with on_continue = Some check_back_edge } in
      let body_vc, body_out = lower_statements body_ctx entered_store body.statements in
      let fallthrough_vc =
        match body_out.fallthrough with
        | Some (_, next_store) -> check_back_edge next_store
        | None -> []
      in
      let failed_vc, failed_out = lower_statements ctx after_cond failed in
      let end_pairs =
        (match body_out.fallthrough with
          | Some (p, s) -> [ (Logic.conjunction (cond_term :: p), s) ]
          | None -> [])
        @ List.map
            (fun ({ path; store = s } : Lower_state.exit) ->
              (Logic.conjunction (cond_term :: path), s))
            body_out.continues
      in
      let break_pairs =
        List.map
          (fun ({ path; store = break_store } : Lower_state.exit) ->
            (Logic.conjunction (cond_term :: path), break_store))
          body_out.breaks
      in
      let cost_head_defs_vc, cost_check_vc =
        match loop_costs_opt with
        | Some (tracker, lc) ->
            let facts =
              Vc.collect_assumptions
                (havoc_vc @ iter_decl_vc @ head_cost_vc @ assume_inv_vc @ iter_bound_vc @ cond_vc
               @ body_vc)
            in
            Loop_costs.check_iterations tracker ~source:ctx.source ~substitution:ctx.substitution
              loop.origin loop_store lc ~iterations ~iteration_bounds ~facts ~ends:end_pairs
              ~breaks:break_pairs
        | None -> ([], [])
      in
      let most = List.map Logic.at_least_zero iteration_bounds in
      let next_iterations = Option.map (fun count -> Logic.add count (Logic.int 1)) iterations in
      let leave_vc_ref = ref [] in
      let apply_leave ~clause_at ~iters exit_store =
        match loop_costs_opt with
        | Some (_, lc) ->
            let l_vc, s =
              Loop_costs.leave ctx.theory ~source:ctx.source ~substitution:ctx.substitution
                ~clause_at exit_store lc ~iterations:iters ~most
            in
            leave_vc_ref := !leave_vc_ref @ l_vc;
            s
        | None -> exit_store
      in
      let normal_exit =
        match failed_out.fallthrough with
        | Some (fail_prefix, after_failed) ->
            let after_failed = apply_leave ~clause_at:loop_store ~iters:iterations after_failed in
            [ (Logic.conjunction (Logic.not_ cond_term :: fail_prefix), after_failed) ]
        | None -> []
      in
      let break_exits =
        List.map
          (fun (guard, break_store) ->
            let break_store =
              apply_leave ~clause_at:break_store ~iters:next_iterations break_store
            in
            (guard, break_store))
          break_pairs
      in
      let all_exits = normal_exit @ break_exits in
      let exit_guard = Logic.disjunction (List.map fst all_exits) in
      let iteration_vc, normal_vc =
        if body_out.breaks = [] then
          ( Vc.scope
              (Vc.guard cond_term @ head_measure_vc @ body_vc @ fallthrough_vc @ cost_check_vc),
            Vc.scope (Vc.guard (Logic.not_ cond_term) @ failed_vc) )
        else
          ( Vc.branch
              [
                {
                  guard = cond_term;
                  body = head_measure_vc @ body_vc @ Vc.scope (fallthrough_vc @ cost_check_vc);
                };
                { guard = Logic.not_ cond_term; body = failed_vc };
              ],
            [] )
      in
      let prefix_vc =
        entry_inv_vc @ cost_enter_vc @ havoc_vc @ iter_decl_vc @ cost_head_defs_vc @ head_cost_vc
        @ assume_inv_vc @ iter_bound_vc @ cond_vc @ iteration_vc @ normal_vc @ !leave_vc_ref
      in
      match Lower_state.merge_exit_stores all_exits with
      | None -> (prefix_vc, { Lower_state.terminated with cancels = body_out.cancels })
      | Some post_store ->
          let wait_vc, post_store =
            match (loop.schedule, ctx.charges) with
            | Concurrent, Some tracker when not ctx.is_ghost ->
                Charges.spend_wait_for_tasks tracker post_store
            | _ -> ([], post_store)
          in
          ( prefix_vc @ wait_vc @ Vc.guard exit_guard,
            {
              fallthrough = Some ([ exit_guard ], post_store);
              breaks = [];
              continues = [];
              cancels = body_out.cancels;
            } ))

let lower_for
    ~(lower_statements :
       Lower_state.context -> Store.t -> Mir.statement list -> Vc.block * Lower_state.outcome)
    ~(lower_block :
       Lower_state.context -> Store.t -> Mir.block -> Vc.block * Lower_state.block_outcome)
    (ctx : Lower_state.context) (store : Store.t) ~(loop : Mir.loop) ~(iteration : Mir.iteration)
    ~(part : Mir.local) ~(elements : Mir.elements option) ~(bindings : Mir.block)
    ~(body : Mir.block) : Vc.block * Lower_state.outcome =
  let env = Theory.env ctx.theory in
  let symbols = Theory.symbols ctx.theory in
  let loop_location = Env.locate env ctx.source loop.origin in
  let invariants = extract_loop_invariants ctx loop in
  let decreases = extract_loop_decreases ctx loop in
  let allows_forever =
    match ctx.termination with
    | Some termination -> Termination.allows_run_forever termination
    | None ->
        List.exists
          (function Types.Built_in Language.Builtin_capability.Run_forever -> true | _ -> false)
          (Types.list_capabilities env.available)
  in
  let part_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(part).type_ in
  let part_key = Locals.make_key ctx.infos part in
  let visited_element_ty =
    match elements with
    | Some { element = Lent_by_call lent_local; _ } ->
        Encoding.substitute_type env ctx.substitution ctx.infos.(lent_local).type_
    | Some { element = Sequence_element { place; _ }; _ } ->
        Encoding.compute_place_type env ctx.substitution ctx.infos place
    | None -> part_ty
  in
  let visited_ty = Encoding.make_sequence_type visited_element_ty in
  let visited_sort = Encoding.sort_of visited_ty in
  let seq_len term = Sequences.make_length ctx.theory visited_element_ty term in
  let empty_visited = Logic.Symbol (Symbols.fresh symbols "visited.empty" visited_sort) in
  let entry_visited_vc =
    Vc.assume_all
      [
        Logic.equal (seq_len empty_visited) (Logic.int 0);
        Sequences.make_empty_sum_axiom ctx.theory visited_element_ty empty_visited;
      ]
  in
  let modified_parts =
    let extra =
      match iteration with
      | Pull { cursor; _ } ->
          List.filter_map
            (fun (_, (resolved : Mir.place)) ->
              match resolved.root with
              | Local local ->
                  Some
                    ( Locals.make_key ctx.infos local,
                      Lower_state.extract_field_prefix resolved.projections )
              | Constant _ | Literal _ -> None)
            (Lower_state.resolve_aliases ctx store cursor)
      | _ -> []
    in
    ((part_key, []) :: extra) @ Lower_state.collect_modified_parts ctx store [ bindings; body ]
  in
  let preserved_invariants = Lower_state.collect_preserved_invariants ctx store modified_parts in
  let havoc_vc, loop_store = Store.havoc_parts ctx.theory store modified_parts in
  let head_visited = Logic.Symbol (Symbols.fresh symbols "visited.head" visited_sort) in
  let head_len = Logic.Symbol (Symbols.fresh symbols "visited.index" Logic.Int) in
  let head_len_fact = Logic.equal (seq_len head_visited) head_len in
  let loop_store = Store.with_visited loop_store (Some head_visited) in
  let find_collection_model read_store =
    match elements with
    | Some { collection; _ } -> (
        try
          let col_ty = Encoding.compute_place_type env ctx.substitution ctx.infos collection in
          let _, col_term = Lower_state.read_place ctx read_store collection in
          Sequences.model_of ctx.theory col_ty col_term
        with Env.Unsupported _ -> None)
    | None -> None
  in
  let make_back_edge ?(extra_check = fun _ -> []) ~appended_item ~advance_for_invariants
      ~advance_for_decreases head_measures (next_store : Store.t) =
    let next_visited = Logic.Symbol (Symbols.fresh symbols "visited.next" visited_sort) in
    let step_visited_vc =
      match appended_item with
      | Some item ->
          Vc.assume_all
            (Sequences.make_append_axioms ctx.theory visited_element_ty head_visited next_visited
               item)
      | None -> Vc.assume (Logic.equal (seq_len next_visited) (Logic.add head_len (Logic.int 1)))
    in
    let next_store = Store.with_visited next_store (Some next_visited) in
    let inv_store = advance_for_invariants next_store in
    let inv_vc = assert_loop_invariants ctx inv_store After_iteration invariants in
    let preserved_vc =
      Lower_state.assert_preserved_invariants ctx loop_location next_store preserved_invariants
    in
    let extra_vc = extra_check next_store in
    let term_vc =
      match head_measures with
      | Some (`Explicit (formulas, before_terms)) ->
          let dec_guard, dec_store = advance_for_decreases next_store in
          let m_vc, after_terms = eval_loop_measures ctx dec_store formulas in
          Vc.scope
            (Vc.guard dec_guard @ m_vc
            @ Vc.assert_check
                (Vc.make_check loop_location Loop_measure_may_not_decrease
                   (Logic.decreases_lexicographically before_terms after_terms)))
      | Some `Unmeasured -> (
          if allows_forever then []
          else
            match ctx.termination with
            | Some termination when Termination.ruled_out_run_forever termination <> [] ->
                List.concat_map
                  (fun (cond, quotes) ->
                    Vc.assert_check
                      (Vc.make_check loop_location
                         (Unmeasured_loop_where_ruled_out { condition = quotes })
                         (Logic.not_ cond)))
                  (Termination.ruled_out_run_forever termination)
            | _ ->
                Vc.assert_check
                  (Vc.make_check loop_location Loop_measure_may_not_decrease (Logic.Boolean false)))
      | None -> []
    in
    step_visited_vc @ inv_vc @ preserved_vc @ extra_vc @ term_vc
  in
  let compute_range_layout ~start_term ~stop_term ~inclusive =
    let is_character = Types.find_builtin part_ty = Some Character in
    let raw_count =
      if inclusive then Logic.add (Logic.subtract stop_term start_term) (Logic.int 1)
      else Logic.subtract stop_term start_term
    in
    if is_character then
      let spans_surrogates =
        Logic.(less start_term (int 0xD800) &&& greater_equal stop_term (int 0xE000))
      in
      let total_count =
        Logic.at_least_zero
          (Logic.subtract raw_count (Logic.ite spans_surrogates (Logic.int 2048) (Logic.int 0)))
      in
      let part_at idx =
        let raw = Logic.add start_term idx in
        Logic.ite
          Logic.(less start_term (int 0xD800) &&& greater_equal raw (int 0xD800))
          (Logic.add raw (Logic.int 2048))
          raw
      in
      (total_count, part_at)
    else (Logic.at_least_zero raw_count, fun idx -> Logic.add start_term idx)
  in
  match iteration with
  | Range { start; stop; inclusive } when Option.is_some loop.quantified ->
      let { Mir.quantifier; decides } = Option.get loop.quantified in
      let count_vc, after_count, stop_term =
        match elements with
        | Some { count; _ } -> (
            let c_vc, c_out = lower_block ctx store count in
            match c_out.value with
            | Some (_, s, t) -> (c_vc, s, t)
            | None ->
                let s_vc, s_term = Lower_state.read_operand ctx store stop in
                (c_vc @ s_vc, store, s_term))
        | None ->
            let s_vc, s_term = Lower_state.read_operand ctx store stop in
            (s_vc, store, s_term)
      in
      let start_vc, start_term = Lower_state.read_operand ctx after_count start in
      let total_count, part_at = compute_range_layout ~start_term ~stop_term ~inclusive in
      let check_idx = Logic.Symbol (Symbols.fresh symbols "q_check" Logic.Int) in
      let check_in_bounds = Logic.(less_equal (int 0) check_idx &&& less check_idx total_count) in
      let check_part = part_at check_idx in
      let check_store =
        Store.note_valid (Store.bind after_count part_key part_ty check_part) part_ty check_part
      in
      let check_bind_vc, check_bind_out = lower_statements ctx check_store bindings.statements in
      let check_body_vc =
        match check_bind_out.fallthrough with
        | Some (_, after_bind) -> fst (lower_statements ctx after_bind body.statements)
        | None -> []
      in
      let check_vc =
        Vc.scope
          (Vc.guard check_in_bounds
          @ Vc.assume (Encoding.make_in_range part_ty check_part)
          @ check_bind_vc @ check_body_vc)
      in
      let q_mark = Symbols.mark symbols in
      let q_var = Symbols.fresh_name symbols "q_idx" in
      let q = Logic.Symbol q_var in
      let q_in_bounds = Logic.(less_equal (int 0) q &&& less q total_count) in
      let q_part = part_at q in
      let q_store =
        Store.note_valid (Store.bind after_count part_key part_ty q_part) part_ty q_part
      in
      let q_bind_vc, q_bind_out = lower_statements ctx q_store bindings.statements in
      let decides_key = Locals.make_key ctx.infos decides in
      let decides_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(decides).type_ in
      let q_body_vc, holds, q_after_store =
        match q_bind_out.fallthrough with
        | Some (_, q_after_bind) -> (
            let b_vc, q_body_out = lower_statements ctx q_after_bind body.statements in
            match q_body_out.fallthrough with
            | Some (_, q_after_body) ->
                ( b_vc,
                  Option.value
                    (Locals.find_opt decides_key q_after_body.locals)
                    ~default:(Logic.Boolean (quantifier = Forall)),
                  q_after_body )
            | None -> (b_vc, Logic.Boolean (quantifier = Forall), q_after_bind))
        | None -> ([], Logic.Boolean (quantifier = Forall), q_store)
      in
      let q_cost_vc, after_count =
        if after_count.costs.spent = [] || ctx.is_ghost then ([], after_count)
        else
          let vc_acc = ref [] in
          let updated =
            Store.spend after_count (fun counter ->
                let spent =
                  Costs.since
                    ~start:(Store.lookup_spent after_count counter)
                    (Store.lookup_spent q_after_store counter)
                in
                if Symbols.mentions_fresh_since q_mark spent || Logic.mentions [ q_var ] spent then (
                  let v, amt = Charges.declare_unknown_amount ctx.theory counter in
                  vc_acc := !vc_acc @ v;
                  amt)
                else
                  match counter.counting with
                  | Units ->
                      Logic.add
                        (Logic.multiply (Logic.at_least_zero total_count)
                           (Logic.add spent (Logic.int 1)))
                        (Logic.int 1)
                  | At_most | Exactly ->
                      if spent = Costs.zero then Costs.zero
                      else
                        let v, amt = Charges.declare_unknown_amount ctx.theory counter in
                        vc_acc := !vc_acc @ v;
                        amt)
          in
          (!vc_acc, updated)
      in
      let rec collect_vc_assumes = function
        | [] -> []
        | Vc.Assume f :: rest -> f :: collect_vc_assumes rest
        | Vc.Guard _ :: rest | Vc.Assert _ :: rest -> collect_vc_assumes rest
        | Vc.Scope inner :: rest -> collect_vc_assumes inner @ collect_vc_assumes rest
        | Vc.Branch arms :: rest ->
            List.map
              (fun (arm : Vc.arm) ->
                Logic.( ==> ) arm.guard (Logic.conjunction (collect_vc_assumes arm.body)))
              arms
            @ collect_vc_assumes rest
      in
      let lifted_q_assumes =
        List.map
          (fun fact ->
            if not (Logic.mentions [ q_var ] fact) then Logic.(less (int 0) total_count ==> fact)
            else
              let trigger =
                match fact with
                | Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) ->
                    [ Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args) ]
                | _ -> []
              in
              Logic.forall ~trigger ([ (q_var, Logic.Int) ], Logic.( ==> ) q_in_bounds fact))
          (collect_vc_assumes (q_bind_vc @ q_body_vc))
      in
      let result_term =
        match quantifier with
        | Forall -> Logic.forall ([ (q_var, Logic.Int) ], Logic.( ==> ) q_in_bounds holds)
        | Exists -> Logic.Exists ([ (q_var, Logic.Int) ], Logic.( &&& ) q_in_bounds holds)
      in
      let post_store = Store.bind after_count decides_key decides_ty result_term in
      ( count_vc @ start_vc @ check_vc @ q_cost_vc @ Vc.assume_all lifted_q_assumes,
        Lower_state.continue_with post_store )
  | Range { start; stop; inclusive } ->
      let count_vc, after_count, stop_term =
        match elements with
        | Some { count; _ } -> (
            let c_vc, c_out = lower_block ctx store count in
            match c_out.value with
            | Some (_, s, t) -> (c_vc, s, t)
            | None ->
                let s_vc, s_term = Lower_state.read_operand ctx store stop in
                (c_vc @ s_vc, store, s_term))
        | None ->
            let s_vc, s_term = Lower_state.read_operand ctx store stop in
            (s_vc, store, s_term)
      in
      let start_vc, start_term = Lower_state.read_operand ctx after_count start in
      let total_count, part_at = compute_range_layout ~start_term ~stop_term ~inclusive in
      let bind_range_index base_store idx =
        let current_part = part_at idx in
        let s =
          Store.note_valid
            (Store.bind base_store part_key part_ty current_part)
            part_ty current_part
        in
        if elements <> None then s
        else
          let _, b_out = lower_statements ctx s bindings.statements in
          match b_out.fallthrough with Some (_, after_b) -> after_b | None -> s
      in
      let entry_store_with_visited =
        bind_range_index (Store.with_visited after_count (Some empty_visited)) (Logic.int 0)
      in
      let entry_inv_vc = assert_loop_invariants ctx entry_store_with_visited On_entry invariants in
      let changed_parts = Lower_state.build_changed_parts ctx after_count modified_parts in
      let cost_enter_vc, loop_costs_opt =
        match ctx.charges with
        | Some tracker when (not ctx.is_ghost) && after_count.costs.spent <> [] ->
            let vc, lc =
              Loop_costs.enter tracker ~source:ctx.source ~substitution:ctx.substitution after_count
                ~entry:entry_store_with_visited loop.clauses ~holds:changed_parts
                ~changed:changed_parts
            in
            (vc, Some (tracker, lc))
        | _ -> ([], None)
      in
      let collection_is_modified =
        match elements with
        | Some { collection; _ } ->
            let modified_roots = List.map fst modified_parts in
            List.exists
              (fun (_, (resolved : Mir.place)) ->
                match resolved.root with
                | Local local -> List.mem (Locals.make_key ctx.infos local) modified_roots
                | Constant _ | Literal _ -> false)
              (Lower_state.resolve_aliases ctx store collection)
        | None -> false
      in
      let count_unchanged_check (next_store : Store.t) =
        match elements with
        | Some { count; _ } when collection_is_modified -> (
            let c_vc, c_out = lower_block ctx next_store count in
            match c_out.value with
            | Some (_, _, after_stop) ->
                c_vc
                @ Vc.assert_check
                    (Vc.make_check loop_location Element_count_changes
                       (Logic.equal after_stop stop_term))
            | None -> c_vc)
        | _ -> []
      in
      let head_count_vc =
        match elements with
        | Some { count; _ } when collection_is_modified -> (
            let c_vc, c_out = lower_block ctx loop_store count in
            match c_out.value with
            | Some (_, _, head_stop) ->
                Vc.assume_all (Vc.collect_assumptions c_vc)
                @ Vc.assume (Logic.equal head_stop stop_term)
            | None -> [])
        | _ -> []
      in
      let visited_bounds_vc =
        let range_fact = Logic.(less_equal (int 0) head_len &&& less_equal head_len total_count) in
        let prefix_facts =
          match find_collection_model loop_store with
          | Some (elem_ty, col_model) ->
              [
                Logic.equal head_visited
                  (Sequences.make_range ctx.theory elem_ty col_model (Logic.int 0) head_len);
              ]
          | None when elements = None ->
              let idx_var = Symbols.make_variable "range.visited" in
              let idx = Logic.Symbol idx_var in
              [
                Logic.forall
                  ~trigger:[ Sequences.make_at ctx.theory visited_element_ty head_visited idx ]
                  ( [ (idx_var, Logic.Int) ],
                    Logic.(
                      less_equal (int 0) idx
                      &&& less idx head_len
                      ==> equal
                            (Sequences.make_at ctx.theory visited_element_ty head_visited idx)
                            (part_at idx)) );
              ]
          | None ->
              if Theory.has_invariants ctx.theory visited_element_ty then
                let idx_var = Symbols.make_variable "range.visited" in
                let idx = Logic.Symbol idx_var in
                let elem = Sequences.make_at ctx.theory visited_element_ty head_visited idx in
                [
                  Logic.forall ~trigger:[ elem ]
                    ( [ (idx_var, Logic.Int) ],
                      Logic.(
                        less_equal (int 0) idx
                        &&& less idx head_len
                        ==> Theory.make_validity ctx.theory visited_element_ty elem) );
                ]
              else []
        in
        head_count_vc @ Vc.assume_all (head_len_fact :: range_fact :: prefix_facts)
      in
      let loop_store_for_inv = bind_range_index loop_store head_len in
      let range_iterations = Option.map (fun _ -> head_len) loop_costs_opt in
      let head_cost_vc, loop_store_for_inv =
        match loop_costs_opt with
        | Some (_, lc) ->
            Loop_costs.enter_head ctx.theory ~source:ctx.source ~substitution:ctx.substitution
              loop_store_for_inv lc ~iterations:range_iterations
        | None -> ([], loop_store_for_inv)
      in
      let loop_store = Store.set_spent loop_store loop_store_for_inv.costs.spent in
      let assume_inv_vc = assume_loop_invariants ctx loop_store_for_inv invariants in
      let has_more = Logic.less head_len total_count in
      let current_part = part_at head_len in
      let iter_store =
        Charges.spend_step
          (Store.note_valid
             (Store.bind loop_store part_key part_ty current_part)
             part_ty current_part)
      in
      let advance_for_invariants next_store =
        bind_range_index next_store (Logic.add head_len (Logic.int 1))
      in
      let advance_for_decreases next_store =
        let next_idx = Logic.add head_len (Logic.int 1) in
        let has_next = Logic.less next_idx total_count in
        let next_part = part_at next_idx in
        let next_store =
          Store.note_valid (Store.bind next_store part_key part_ty next_part) part_ty next_part
        in
        let _, bind_out = lower_statements ctx next_store bindings.statements in
        match bind_out.fallthrough with
        | Some (_, after_next_bind) -> (has_next, after_next_bind)
        | None -> (has_next, next_store)
      in
      let bind_vc, bind_out = lower_statements ctx iter_store bindings.statements in
      let appended_item, body_vc, body_out, head_measure_vc, fallthrough_vc =
        match bind_out.fallthrough with
        | None -> (None, bind_vc, bind_out, [], [])
        | Some (bind_prefix, after_bind) ->
            let appended_item =
              match elements with
              | Some { element = Lent_by_call lent_local; _ } -> (
                  match
                    Locals.find_opt (Locals.make_key ctx.infos lent_local) after_bind.locals
                  with
                  | Some term -> Some term
                  | None -> (
                      match find_collection_model loop_store with
                      | Some (elem_ty, col_model) ->
                          Some (Sequences.make_at ctx.theory elem_ty col_model head_len)
                      | None -> None))
              | Some { element = Sequence_element { place; _ }; _ } -> (
                  match find_collection_model loop_store with
                  | Some (elem_ty, col_model) ->
                      Some (Sequences.make_at ctx.theory elem_ty col_model head_len)
                  | None -> (
                      try Some (snd (Lower_state.read_place ctx after_bind place))
                      with Env.Unsupported _ -> None))
              | None -> Some current_part
            in
            let hm_vc, head_measures =
              match decreases with
              | Some formulas ->
                  let vc, terms = eval_loop_measures ctx after_bind formulas in
                  (vc, Some (`Explicit (formulas, terms)))
              | None -> ([], None)
            in
            let check_back_edge =
              make_back_edge ~extra_check:count_unchanged_check ~appended_item
                ~advance_for_invariants ~advance_for_decreases head_measures
            in
            let body_ctx = { ctx with on_continue = Some check_back_edge } in
            let b_vc, b_out = lower_statements body_ctx after_bind body.statements in
            let ft_vc =
              match b_out.fallthrough with
              | Some (_, next_store) -> check_back_edge next_store
              | None -> []
            in
            ( appended_item,
              bind_vc @ b_vc,
              {
                fallthrough =
                  Option.map
                    (fun (p, s) -> (Lower_state.prepend_path bind_prefix p, s))
                    b_out.fallthrough;
                breaks = bind_out.breaks @ Lower_state.prepend_exits bind_prefix b_out.breaks;
                continues =
                  bind_out.continues @ Lower_state.prepend_exits bind_prefix b_out.continues;
                cancels = bind_out.cancels @ Lower_state.prepend_cancels bind_prefix b_out.cancels;
              },
              hm_vc,
              ft_vc )
      in
      let next_visited_for_cost =
        Logic.Symbol (Symbols.fresh symbols "visited.step" visited_sort)
      in
      let step_visited_cost_vc =
        if loop_costs_opt = None then []
        else
          match appended_item with
          | Some item ->
              Vc.assume_all
                (Sequences.make_append_axioms ctx.theory visited_element_ty head_visited
                   next_visited_for_cost item)
          | None ->
              Vc.assume
                (Logic.equal (seq_len next_visited_for_cost) (Logic.add head_len (Logic.int 1)))
      in
      let advance_for_cost s =
        advance_for_invariants (Store.with_visited s (Some next_visited_for_cost))
      in
      let end_pairs =
        (match body_out.fallthrough with
          | Some (p, s) -> [ (Logic.conjunction (has_more :: p), advance_for_cost s) ]
          | None -> [])
        @ List.map
            (fun ({ path; store = s } : Lower_state.exit) ->
              (Logic.conjunction (has_more :: path), advance_for_cost s))
            body_out.continues
      in
      let break_pairs =
        List.map
          (fun ({ path; store = s } : Lower_state.exit) ->
            (Logic.conjunction (has_more :: path), advance_for_cost s))
          body_out.breaks
      in
      let cost_head_defs_vc, cost_check_vc =
        match loop_costs_opt with
        | Some (tracker, lc) ->
            let facts =
              Vc.collect_assumptions
                (count_vc @ start_vc @ havoc_vc @ visited_bounds_vc @ head_cost_vc @ assume_inv_vc
               @ body_vc @ step_visited_cost_vc)
            in
            Loop_costs.check_iterations tracker ~source:ctx.source ~substitution:ctx.substitution
              loop.origin loop_store_for_inv lc ~iterations:range_iterations
              ~iteration_bounds:[ total_count ] ~facts ~ends:end_pairs ~breaks:break_pairs
        | None -> ([], [])
      in
      let iter_vc =
        if body_out.breaks = [] then
          Vc.scope
            (Vc.guard has_more
            @ Vc.assume (Encoding.make_in_range part_ty current_part)
            @ head_measure_vc @ body_vc @ step_visited_cost_vc @ fallthrough_vc @ cost_check_vc)
        else
          Vc.branch
            [
              {
                guard = has_more;
                body =
                  Vc.assume (Encoding.make_in_range part_ty current_part)
                  @ head_measure_vc @ body_vc @ step_visited_cost_vc
                  @ Vc.scope (fallthrough_vc @ cost_check_vc);
              };
              { guard = Logic.not_ has_more; body = [] };
            ]
      in
      let leave_vc_ref = ref [] in
      let all_loop_facts =
        Vc.collect_assumptions
          (count_vc @ start_vc @ havoc_vc @ visited_bounds_vc @ head_cost_vc @ assume_inv_vc)
      in
      let apply_range_leave ~clause_at ~iters ~count exit_store =
        match loop_costs_opt with
        | Some (_, lc) ->
            let l_vc, s =
              Loop_costs.leave_counted ctx.theory ~source:ctx.source ~substitution:ctx.substitution
                ~clause_at exit_store lc ~iterations:iters ~most:[ total_count ] ~count
                ~facts:all_loop_facts
            in
            leave_vc_ref := !leave_vc_ref @ l_vc;
            s
        | None -> exit_store
      in
      let normal_exit =
        let s =
          apply_range_leave ~clause_at:loop_store_for_inv ~iters:range_iterations ~count:head_len
            (Store.with_visited loop_store store.visited)
        in
        [ (Logic.not_ has_more, s) ]
      in
      let next_iters = Option.map (fun h -> Logic.add h (Logic.int 1)) range_iterations in
      let break_exits =
        List.map
          (fun ({ path; store = break_store } : Lower_state.exit) ->
            let clause_at = advance_for_cost break_store in
            let s =
              apply_range_leave ~clause_at ~iters:next_iters
                ~count:(Logic.add head_len (Logic.int 1))
                (Store.with_visited break_store store.visited)
            in
            (Logic.conjunction (has_more :: path), s))
          body_out.breaks
      in
      let all_exits = normal_exit @ break_exits in
      let exit_guard = Logic.disjunction (List.map fst all_exits) in
      let prefix_vc =
        count_vc @ start_vc @ entry_visited_vc @ entry_inv_vc @ cost_enter_vc @ havoc_vc
        @ visited_bounds_vc @ cost_head_defs_vc @ head_cost_vc @ assume_inv_vc @ iter_vc
        @ !leave_vc_ref
      in
      let post_store = Option.get (Lower_state.merge_exit_stores all_exits) in
      let wait_vc, post_store =
        match (loop.schedule, ctx.charges) with
        | Concurrent, Some tracker when not ctx.is_ghost ->
            Charges.spend_wait_for_tasks tracker post_store
        | _ -> ([], post_store)
      in
      ( prefix_vc @ wait_vc @ Vc.guard exit_guard,
        {
          fallthrough = Some ([ exit_guard ], post_store);
          breaks = [];
          continues = [];
          cancels = body_out.cancels;
        } )
  | Pull { cursor; next; next_origin } ->
      let formula_mentions_visited (formula : Mir.formula) =
        let mentions = ref false in
        Mir.iter_formula
          (fun (statement : Mir.statement) ->
            match statement.kind with
            | Basic (Assign { value = Specification Visited; _ }) -> mentions := true
            | _ -> ())
          formula;
        !mentions
      in
      let loop_mentions_visited =
        List.exists
          (function
            | Mir.Invariant formula -> formula_mentions_visited formula
            | Mir.Decreases formulas -> List.exists formula_mentions_visited formulas
            | Mir.Cost { bound = Order_of f | At_most f | Exactly f; _ } ->
                formula_mentions_visited f)
          loop.clauses
      in
      let entry_store_with_visited = Store.with_visited store (Some empty_visited) in
      let entry_inv_vc = assert_loop_invariants ctx entry_store_with_visited On_entry invariants in
      let changed_parts = Lower_state.build_changed_parts ctx store modified_parts in
      let cost_enter_vc, loop_costs_opt =
        match ctx.charges with
        | Some tracker when (not ctx.is_ghost) && store.costs.spent <> [] ->
            let vc, lc =
              Loop_costs.enter tracker ~source:ctx.source ~substitution:ctx.substitution store
                ~entry:entry_store_with_visited loop.clauses ~holds:changed_parts
                ~changed:changed_parts
            in
            (vc, Some (tracker, lc))
        | _ -> ([], None)
      in
      let pull_iterations = Option.map (fun _ -> head_len) loop_costs_opt in
      let head_cost_vc, loop_store =
        match loop_costs_opt with
        | Some (_, lc) ->
            Loop_costs.enter_head ctx.theory ~source:ctx.source ~substitution:ctx.substitution
              loop_store lc ~iterations:pull_iterations
        | None -> ([], loop_store)
      in
      let cursor_ty = Encoding.compute_place_type env ctx.substitution ctx.infos cursor in
      let option_ty =
        Types.Named { path = Well_known.make_path Option; arguments = [ Types.Type part_ty ] }
      in
      let cursor_model_reader =
        if not loop_mentions_visited then None
        else
          let model_trait : Types.trait_reference =
            { trait = Well_known.make_path Model; trait_arguments = []; associated = [] }
          in
          match Encoding.find_impl env model_trait cursor_ty with
          | Some _ ->
              let model_target : Mir.operand Core.target =
                Core.Trait_method
                  {
                    trait = model_trait;
                    name = "model";
                    receiver = Instance Read;
                    evidence = Bound;
                    self_type = cursor_ty;
                    instantiation = { type_arguments = []; capability_arguments = [] };
                  }
              in
              let model_callee =
                Callee.resolve env ctx.substitution model_target ~lends:None
                  ~uses:Types.no_capabilities
              in
              Some
                (fun read_store ->
                  let c_vc, c_term = Lower_state.read_place ctx read_store cursor in
                  let passed_c : Calls.passed =
                    {
                      position = 0;
                      mode = Language.Mode.Read;
                      passed_place = None;
                      type_ = cursor_ty;
                      declared_type = cursor_ty;
                      term = c_term;
                    }
                  in
                  let m_vc, _, model_term =
                    Calls.apply ctx.theory ~source:ctx.source ~substitution:ctx.substitution
                      ~is_ghost:true read_store ~origin:next_origin ~result_type:visited_ty
                      ~declared_result_type:visited_ty model_callee [ passed_c ]
                  in
                  (c_vc @ m_vc, model_term))
          | None -> None
      in
      let init_model_vc, head_model_vc, cursor_model_info =
        match cursor_model_reader with
        | Some read_model ->
            let init_vc, init_model = read_model store in
            let head_vc, head_model = read_model loop_store in
            let init_len = seq_len init_model in
            let head_model_len = seq_len head_model in
            let idx_var = Symbols.make_variable "cursor.visited" in
            let idx = Logic.Symbol idx_var in
            let prefix_eq =
              Logic.forall
                ~trigger:[ Sequences.make_at ctx.theory visited_element_ty head_visited idx ]
                ( [ (idx_var, Logic.Int) ],
                  Logic.(
                    less_equal (int 0) idx
                    &&& less idx head_len
                    ==> equal
                          (Sequences.make_at ctx.theory visited_element_ty head_visited idx)
                          (Sequences.make_at ctx.theory visited_element_ty init_model idx)) )
            in
            let bounds =
              [
                Logic.(less_equal (int 0) head_len &&& less_equal head_len init_len);
                Logic.equal (Logic.add head_len head_model_len) init_len;
                prefix_eq;
                Logic.(
                  less head_len init_len
                  ==> equal
                        (Sequences.make_at ctx.theory visited_element_ty head_model (int 0))
                        (Sequences.make_at ctx.theory visited_element_ty init_model head_len));
              ]
            in
            (init_vc, head_vc @ Vc.assume_all bounds, Some (read_model, init_model, head_model))
        | None -> ([], [], None)
      in
      let visited_bounds_vc =
        Vc.assume_all [ head_len_fact; Logic.less_equal (Logic.int 0) head_len ]
      in
      let assume_inv_vc = assume_loop_invariants ctx loop_store invariants in
      let next_callee =
        Callee.resolve env ctx.substitution next.target ~lends:None ~uses:next.uses
      in
      let pre_next_measure_vc, pre_next_measures =
        match decreases with
        | Some formulas ->
            let vc, terms = eval_loop_measures ctx loop_store formulas in
            (vc, Some (`Explicit (formulas, terms)))
        | None when Types.may_use (Built_in Run_forever) next_callee.uses -> ([], Some `Unmeasured)
        | None -> ([], None)
      in
      let iter_bound_vc, iteration_bounds =
        match (pre_next_measures, pull_iterations) with
        | Some (`Explicit ([ formula ], [ at_head ])), Some iters -> (
            let _, entry_terms = eval_loop_measures ctx store [ formula ] in
            match entry_terms with
            | [ on_entry ] ->
                ( assume_measure_iterations ctx.theory ~iterations:iters ~on_entry ~at_head,
                  [ Logic.add on_entry (Logic.int 1) ] )
            | _ -> ([], []))
        | _ -> ([], [])
      in
      let cursor_vc, cursor_term = Lower_state.read_place ctx loop_store cursor in
      let passed_cursor : Calls.passed =
        {
          position = 0;
          mode = Language.Mode.Mut;
          passed_place = Some (Lower_state.make_passed_place ctx cursor);
          type_ = cursor_ty;
          declared_type = cursor_ty;
          term = cursor_term;
        }
      in
      let next_term_vc =
        match ctx.termination with
        | Some termination -> (
            match
              Termination.check_call termination ~origin:next_origin next_callee [ passed_cursor ]
            with
            | [] ->
                Termination.check_call termination ~origin:loop.origin next_callee [ passed_cursor ]
            | vc -> vc)
        | None -> []
      in
      let next_vc, after_next, option_term =
        Calls.apply ctx.theory ?charges:ctx.charges ~source:ctx.source
          ~substitution:ctx.substitution ~is_ghost:ctx.is_ghost loop_store ~origin:next_origin
          ~result_type:option_ty ~declared_result_type:option_ty next_callee [ passed_cursor ]
      in
      let next_vc = next_term_vc @ next_vc in
      let has_more =
        Logic.Is (Encoding.make_constructor_symbol option_ty (Some "Some"), option_term)
      in
      let some_field =
        match Encoding.find_constructors env option_ty with
        | Some shape -> (
            match List.assoc_opt (Some "Some") shape with
            | Some ((field, _) :: _) -> field
            | _ -> "value")
        | None -> "value"
      in
      let pulled_part = Encoding.select_field env option_ty (Some "Some") some_field option_term in
      let after_next_model_vc =
        match cursor_model_info with
        | Some (read_model, init_model, head_model) ->
            let order_check_vc =
              let after_vc, after_model = read_model after_next in
              let head_m_len = seq_len head_model in
              let after_m_len = seq_len after_model in
              let check_idx = Symbols.fresh_name symbols "cursor.order" in
              let ci = Logic.Symbol check_idx in
              let tail_matches =
                Logic.forall
                  ( [ (check_idx, Logic.Int) ],
                    Logic.(
                      less_equal (int 0) ci
                      &&& less ci after_m_len
                      ==> equal
                            (Sequences.make_at ctx.theory visited_element_ty after_model ci)
                            (Sequences.make_at ctx.theory visited_element_ty head_model
                               (add ci (int 1)))) )
              in
              let in_order_on_some =
                Logic.(
                  has_more
                  ==> (less (int 0) head_m_len
                      &&& equal pulled_part
                            (Sequences.make_at ctx.theory visited_element_ty head_model (int 0))
                      &&& equal (add after_m_len (int 1)) head_m_len
                      &&& tail_matches))
              in
              let empty_on_none = Logic.(not_ has_more ==> equal head_m_len (int 0)) in
              Vc.scope
                (after_vc
                @ Vc.assert_check
                    (Vc.make_check loop_location Visited_out_of_order
                       (Logic.( &&& ) in_order_on_some empty_on_none)))
            in
            let idx_var = Symbols.make_variable "cursor.done" in
            let idx = Logic.Symbol idx_var in
            let done_eq =
              Logic.forall
                ~trigger:[ Sequences.make_at ctx.theory visited_element_ty init_model idx ]
                ( [ (idx_var, Logic.Int) ],
                  Logic.(
                    not_ has_more
                    &&& less_equal (int 0) idx
                    &&& less idx (seq_len init_model)
                    ==> equal
                          (Sequences.make_at ctx.theory visited_element_ty head_visited idx)
                          (Sequences.make_at ctx.theory visited_element_ty init_model idx)) )
            in
            order_check_vc
            @ Vc.assume_all
                [ Logic.(not_ has_more ==> equal (seq_len head_model) (int 0)); done_eq ]
        | None -> []
      in
      let pulled_valid_vc =
        Vc.assume (Encoding.make_in_range part_ty pulled_part)
        @ Vc.assume (Theory.make_validity ctx.theory part_ty pulled_part)
      in
      let iter_store =
        Charges.spend_step
          (Store.note_valid
             (Store.bind after_next part_key part_ty pulled_part)
             part_ty pulled_part)
      in
      let bind_vc, bind_out = lower_statements ctx iter_store bindings.statements in
      let bind_vc = pulled_valid_vc @ bind_vc in
      let body_vc, body_out, fallthrough_vc =
        match bind_out.fallthrough with
        | None -> (bind_vc, bind_out, [])
        | Some (bind_prefix, after_bind) ->
            let check_back_edge =
              make_back_edge ~appended_item:(Some pulled_part) ~advance_for_invariants:Fun.id
                ~advance_for_decreases:(fun next_store -> (Logic.Boolean true, next_store))
                pre_next_measures
            in
            let body_ctx = { ctx with on_continue = Some check_back_edge } in
            let b_vc, b_out = lower_statements body_ctx after_bind body.statements in
            let ft_vc =
              match b_out.fallthrough with
              | Some (_, next_store) -> check_back_edge next_store
              | None -> []
            in
            ( bind_vc @ b_vc,
              {
                fallthrough =
                  Option.map
                    (fun (p, s) -> (Lower_state.prepend_path bind_prefix p, s))
                    b_out.fallthrough;
                breaks = bind_out.breaks @ Lower_state.prepend_exits bind_prefix b_out.breaks;
                continues =
                  bind_out.continues @ Lower_state.prepend_exits bind_prefix b_out.continues;
                cancels = bind_out.cancels @ Lower_state.prepend_cancels bind_prefix b_out.cancels;
              },
              ft_vc )
      in
      let next_visited_for_cost =
        Logic.Symbol (Symbols.fresh symbols "visited.step" visited_sort)
      in
      let step_visited_cost_vc =
        if loop_costs_opt = None then []
        else
          Vc.assume_all
            (Sequences.make_append_axioms ctx.theory visited_element_ty head_visited
               next_visited_for_cost pulled_part)
      in
      let advance_for_cost s = Store.with_visited s (Some next_visited_for_cost) in
      let end_pairs =
        (match body_out.fallthrough with
          | Some (p, s) -> [ (Logic.conjunction (has_more :: p), advance_for_cost s) ]
          | None -> [])
        @ List.map
            (fun ({ path; store = s } : Lower_state.exit) ->
              (Logic.conjunction (has_more :: path), advance_for_cost s))
            body_out.continues
      in
      let break_pairs =
        List.map
          (fun ({ path; store = s } : Lower_state.exit) ->
            (Logic.conjunction (has_more :: path), advance_for_cost s))
          body_out.breaks
      in
      let cost_head_defs_vc, cost_check_vc =
        match loop_costs_opt with
        | Some (tracker, lc) ->
            let facts =
              Vc.collect_assumptions
                (havoc_vc @ visited_bounds_vc @ head_cost_vc @ head_model_vc @ assume_inv_vc
               @ iter_bound_vc @ cursor_vc @ next_vc @ after_next_model_vc @ body_vc
               @ step_visited_cost_vc)
            in
            Loop_costs.check_iterations tracker ~source:ctx.source ~substitution:ctx.substitution
              loop.origin loop_store lc ~iterations:pull_iterations ~iteration_bounds ~facts
              ~ends:end_pairs ~breaks:break_pairs
        | None -> ([], [])
      in
      let iter_vc =
        if body_out.breaks = [] then
          Vc.scope
            (Vc.guard has_more @ body_vc @ step_visited_cost_vc @ fallthrough_vc @ cost_check_vc)
        else
          Vc.branch
            [
              {
                guard = has_more;
                body = body_vc @ step_visited_cost_vc @ Vc.scope (fallthrough_vc @ cost_check_vc);
              };
              { guard = Logic.not_ has_more; body = [] };
            ]
      in
      let most = List.map Logic.at_least_zero iteration_bounds in
      let leave_vc_ref = ref [] in
      let apply_pull_leave ~clause_at ~iters exit_store =
        match loop_costs_opt with
        | Some (_, lc) ->
            let l_vc, s =
              Loop_costs.leave ctx.theory ~source:ctx.source ~substitution:ctx.substitution
                ~clause_at exit_store lc ~iterations:iters ~most
            in
            leave_vc_ref := !leave_vc_ref @ l_vc;
            s
        | None -> exit_store
      in
      let normal_exit =
        let s =
          apply_pull_leave ~clause_at:loop_store ~iters:pull_iterations
            (Store.with_visited after_next store.visited)
        in
        [ (Logic.not_ has_more, s) ]
      in
      let next_iters = Option.map (fun h -> Logic.add h (Logic.int 1)) pull_iterations in
      let break_exits =
        List.map
          (fun ({ path; store = break_store } : Lower_state.exit) ->
            let clause_at = advance_for_cost break_store in
            let s =
              apply_pull_leave ~clause_at ~iters:next_iters
                (Store.with_visited break_store store.visited)
            in
            (Logic.conjunction (has_more :: path), s))
          body_out.breaks
      in
      let all_exits = normal_exit @ break_exits in
      let exit_guard = Logic.disjunction (List.map fst all_exits) in
      let prefix_vc =
        init_model_vc @ entry_visited_vc @ entry_inv_vc @ cost_enter_vc @ havoc_vc
        @ visited_bounds_vc @ cost_head_defs_vc @ head_cost_vc @ head_model_vc @ assume_inv_vc
        @ iter_bound_vc @ pre_next_measure_vc @ cursor_vc @ next_vc @ after_next_model_vc @ iter_vc
        @ !leave_vc_ref
      in
      let post_store = Option.get (Lower_state.merge_exit_stores all_exits) in
      let wait_vc, post_store =
        match (loop.schedule, ctx.charges) with
        | Concurrent, Some tracker when not ctx.is_ghost ->
            Charges.spend_wait_for_tasks tracker post_store
        | _ -> ([], post_store)
      in
      ( prefix_vc @ wait_vc @ Vc.guard exit_guard,
        {
          fallthrough = Some ([ exit_guard ], post_store);
          breaks = [];
          continues = [];
          cancels = body_out.cancels;
        } )
