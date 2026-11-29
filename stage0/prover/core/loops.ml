type measure_kind =
  | Explicit of Mir.formula list * Logic.term list
  | Compared of Mir.compared * Logic.term
  | Terminating
  | Unmeasured

type leave_mode =
  | Uncounted
  | Counted of { total_count : Logic.term; head_count : Logic.term; loop_facts : Logic.term list }

type 'extra started_loop = {
  loop_costs_opt : (Charges.tracker * Loop_costs.t) option;
  preserved : (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list;
  head_store : Store.t;
  head_clause_store : Store.t;
  iterations : Logic.term option;
  loop_mark : Vc.mark;
  extra : 'extra;
}

let allows_run_forever (ctx : Places.context) =
  match ctx.termination with
  | Some term -> Termination.allows_run_forever term
  | None -> not ctx.runner.env.terminates

let is_active_formula (ctx : Places.context) (store : Store.t) (formula : Mir.formula) =
  match Conditions.decide ctx.runner.env ~substitution:ctx.substitution formula.holds_when with
  | Always | In_run _ -> true
  | Elsewhere (Some undecided) ->
      Store.note store (Undecided undecided);
      false
  | Elsewhere None -> false

let extract_clauses (ctx : Places.context) (store : Store.t) (loop : Mir.loop) =
  let invariants =
    List.filter_map
      (function
        | Mir.Invariant formula when is_active_formula ctx store formula -> Some formula | _ -> None)
      loop.clauses
  in
  let decreases =
    List.find_map
      (function
        | Mir.Decreases formulas -> (
            match List.filter (is_active_formula ctx store) formulas with
            | [] -> None
            | active -> Some active)
        | Mir.Invariant _ | Cost _ -> None)
      loop.clauses
  in
  (invariants, decreases)

let eval_loop_formula (ctx : Places.context) (store : Store.t) (formula : Mir.formula) =
  Spec.eval
    (Store.to_spec_context ctx.runner ~source:ctx.source ~substitution:ctx.substitution
       ~holds_when:formula.holds_when store)
    formula

let assert_invariants (ctx : Places.context) (store : Store.t) moment invariants =
  List.iter
    (fun (inv : Mir.formula) ->
      let ev = eval_loop_formula ctx store inv in
      Store.emit_evaluated store ev;
      Store.assert_ store
        (Vc.make_check ~holds_when:inv.holds_when
           (Env.locate ctx.runner.env ctx.source inv.origin)
           (Loop_invariant { clause = Env.quote ctx.source inv.origin; moment })
           ev.term))
    invariants

let assume_invariants (ctx : Places.context) (store : Store.t) invariants =
  List.iter
    (fun (inv : Mir.formula) ->
      let ev = eval_loop_formula ctx store inv in
      Store.notes store ev.notes;
      Store.assumes store ev.assumptions;
      Store.assume store ev.term)
    invariants

let eval_measures (ctx : Places.context) (store : Store.t) formulas =
  List.map
    (fun (formula : Mir.formula) ->
      let ev = eval_loop_formula ctx store formula in
      Store.emit_evaluated store ev;
      Encoding.make_rank_term
        (Encoding.substitute_type ctx.runner.env ctx.substitution formula.type_)
        ev.term)
    formulas

let eval_compared ~lower_statements (ctx : Places.context) (store : Store.t)
    (compared : Mir.compared) =
  let _, (out : Places.outcome) =
    Store.capture store (fun local_store -> lower_statements ctx local_store compared.statements)
  in
  Option.bind out.fallthrough (fun prep_store ->
      let _, (left, right) =
        Store.capture prep_store (fun local_store ->
            ( Places.read_operand ctx local_store compared.left,
              Places.read_operand ctx local_store compared.right ))
      in
      Termination.make_compared_measure compared.comparison left right)

let compute_measure_bounds ~lower_statements (ctx : Places.context) ~head_store ~entry_store
    ~iterations measure =
  let relate ~on_entry ~at_head =
    Option.iter
      (fun iters ->
        let last = Symbols.fresh ctx.runner.symbols "last" Logic.Int in
        Store.assume head_store
          Logic.(
            equal iters (int 0)
            ==> less_equal at_head on_entry
            &&& (greater_equal iters (int 1)
                ==> (less_equal (int 0) last
                    &&& less_equal (add (subtract iters (int 1)) last) on_entry
                    &&& less at_head last))))
      iterations;
    [ Logic.add on_entry (Logic.int 1) ]
  in
  match measure with
  | Explicit ([ formula ], [ at_head ]) -> (
      match
        snd
          (Store.capture entry_store (fun local_store -> eval_measures ctx local_store [ formula ]))
      with
      | [ on_entry ] -> relate ~on_entry ~at_head
      | _ -> [])
  | Compared (compared, at_head) -> (
      match eval_compared ~lower_statements ctx entry_store compared with
      | Some on_entry -> relate ~on_entry ~at_head
      | None -> [])
  | Explicit _ | Terminating | Unmeasured -> []

let check_termination_step ~lower_statements (ctx : Places.context) ~loop_location ~allows_forever
    ~advance_for_decreases measure (next_store : Store.t) =
  match measure with
  | Explicit (formulas, before_terms) ->
      let step_guard, dec_store = advance_for_decreases next_store in
      let dec_store = Store.restrict dec_store step_guard in
      let after_terms = eval_measures ctx dec_store formulas in
      Store.assert_ dec_store
        (Capabilities.make_termination_check loop_location Loop_measure_may_not_decrease
           (Logic.decreases_lexicographically before_terms after_terms))
  | Compared (compared, before) -> (
      match eval_compared ~lower_statements ctx next_store compared with
      | Some after ->
          Store.assert_ next_store
            (Capabilities.make_termination_check loop_location Loop_measure_may_not_decrease
               Logic.(less_equal (int 0) before &&& less after before))
      | None when not allows_forever ->
          Store.assert_ next_store
            (Capabilities.make_termination_check loop_location Loop_measure_may_not_decrease
               (Logic.Boolean false))
      | None -> ())
  | Terminating -> ()
  | Unmeasured ->
      if not allows_forever then
        Store.assert_ next_store
          (Capabilities.make_unmeasured_loop_check ctx.runner.env loop_location)

let make_prefix_equal_axiom label ?(guard = Logic.Boolean true) ~trigger elem seq bound rhs =
  let idx_var = Symbols.make_variable label in
  let idx = Logic.Symbol idx_var in
  Logic.forall
    ~trigger:[ Sequences.make_at elem trigger idx ]
    ( [ (idx_var, Logic.Int) ],
      Logic.(
        guard
        &&& less_equal (int 0) idx
        &&& less idx bound
        ==> equal (Sequences.make_at elem seq idx) (rhs idx)) )

let lift_bound_assumptions bound_var ~in_bounds ~nonempty assumptions =
  List.map
    (fun fact ->
      if not (Logic.mentions [ bound_var ] fact) then Logic.(nonempty ==> fact)
      else
        let trigger =
          match fact with
          | Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) ->
              [ Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args) ]
          | _ -> []
        in
        Logic.forall ~trigger ([ (bound_var, Logic.Int) ], Logic.( ==> ) in_bounds fact))
    assumptions

let start_loop ?holds_parts (ctx : Places.context) ~cost_store ~entry_store ~(loop : Mir.loop)
    ~invariants ~modified_parts ~prepare_head =
  let holds_parts = Option.value holds_parts ~default:modified_parts in
  let preserved = Frame_analysis.collect_preserved_invariants ctx cost_store modified_parts in
  let loop_mark = Store.mark cost_store in
  assert_invariants ctx entry_store On_entry invariants;
  let loop_costs_opt =
    match ctx.charges with
    | Some tracker when (not ctx.is_ghost) && cost_store.Store.costs.spent <> [] ->
        let changed = Frame_analysis.build_changed_parts ctx cost_store modified_parts in
        let holds =
          Frame_analysis.build_changed_parts ctx cost_store
            (List.sort_uniq compare (List.map (fun (key, _) -> (key, [])) holds_parts))
        in
        Some
          ( tracker,
            Loop_costs.enter tracker ~source:ctx.source ~substitution:ctx.substitution cost_store
              ~entry:entry_store loop.clauses ~holds ~changed )
    | _ -> None
  in
  let havoced = Store.havoc_parts ctx.runner.env ctx.runner.symbols cost_store modified_parts in
  Frame_analysis.assume_preserved_invariants ctx havoced preserved;
  let head_store, head_clause_store, iterations, extra = prepare_head havoced loop_costs_opt in
  let head_clause_store =
    match loop_costs_opt with
    | Some (_, loop_costs) ->
        Loop_costs.enter_head ctx.runner ~source:ctx.source ~substitution:ctx.substitution
          head_clause_store loop_costs ~iterations
    | None -> head_clause_store
  in
  let head_store = Store.set_spent head_store head_clause_store.costs.spent in
  assume_invariants ctx head_clause_store invariants;
  { loop_costs_opt; preserved; head_store; head_clause_store; iterations; loop_mark; extra }

let run_iteration_body ~lower_statements (ctx : Places.context) (iter_store : Store.t)
    ?(bindings = []) ~prepare stmts =
  let bind_out : Places.outcome =
    if bindings = [] then Places.continue_with iter_store
    else lower_statements ctx iter_store bindings
  in
  match bind_out.fallthrough with
  | None -> (bind_out, None)
  | Some after_bind ->
      let prepared, check_back = prepare after_bind in
      let body_out : Places.outcome = lower_statements ctx after_bind stmts in
      Option.iter (fun s -> Store.scoped s check_back) body_out.fallthrough;
      List.iter (fun s -> Store.scoped s check_back) body_out.exits.continues;
      ( {
          Places.fallthrough = body_out.fallthrough;
          exits = Places.append_exits bind_out.exits body_out.exits;
        },
        Some prepared )

let finish_loop ?(failed_exits = Places.empty_exits) (ctx : Places.context) ~(loop : Mir.loop)
    (started : _ started_loop) ~iteration_bounds ~leave_mode ~iter_condition
    ~(body_out : Places.outcome) ~normal_exit ~advance_for_cost ~restore_visited : Places.outcome =
  let body_leaving_exits = { body_out.exits with breaks = []; continues = [] } in
  let leave_stores =
    body_out.exits.breaks
    @ List.map (fun (r : Places.return_exit) -> r.store) body_out.exits.returns
    @ List.map (fun (y : Places.yield_exit) -> y.store) body_out.exits.yields
    @ List.map (fun (c : Places.cancel_exit) -> c.store) body_out.exits.cancels
  in
  let resolved_opt =
    Option.map
      (fun (tracker, loop_costs) ->
        let ends =
          List.map advance_for_cost (Option.to_list body_out.fallthrough @ body_out.exits.continues)
        in
        let breaks = List.map advance_for_cost leave_stores in
        let facts = iter_condition :: Store.facts_since started.head_store started.loop_mark in
        ( tracker,
          Loop_costs.check_iterations ~under:iter_condition tracker ~source:ctx.source
            ~substitution:ctx.substitution loop.origin started.head_clause_store loop_costs
            ~iterations:started.iterations ~iteration_bounds ~facts ~ends ~breaks ))
      started.loop_costs_opt
  in
  let next_iterations =
    Option.map (fun iters -> Logic.add iters (Logic.int 1)) started.iterations
  in
  let apply_leave ~clause_at ~iters ~is_break store =
    match resolved_opt with
    | None -> store
    | Some (tracker, resolved) -> (
        match leave_mode with
        | Uncounted ->
            Loop_costs.leave tracker ~source:ctx.source ~substitution:ctx.substitution ~clause_at
              store resolved ~iterations:iters ~most:iteration_bounds
        | Counted { total_count; head_count; loop_facts } ->
            let count = if is_break then Logic.add head_count (Logic.int 1) else head_count in
            Loop_costs.leave_counted tracker ~source:ctx.source ~substitution:ctx.substitution
              ~clause_at store resolved ~iterations:iters ~most:[ total_count ] ~count
              ~facts:loop_facts)
  in
  let leave_iter_store store =
    apply_leave ~clause_at:(advance_for_cost store) ~iters:next_iterations ~is_break:true
      (restore_visited store)
  in
  let leave_normal_store store =
    apply_leave ~clause_at:started.head_clause_store ~iters:started.iterations ~is_break:false
      (restore_visited store)
  in
  let normal_exits = Option.to_list (Option.map leave_normal_store normal_exit) in
  let break_exits = List.map leave_iter_store body_out.exits.breaks in
  let propagated_exits =
    Places.append_exits
      (Places.map_exit_stores leave_iter_store body_leaving_exits)
      (Places.map_exit_stores leave_normal_store failed_exits)
  in
  let joined =
    if ctx.bound_vars = [] then
      Store.join_stores ~symbols:ctx.runner.symbols (normal_exits @ break_exits)
    else Store.join_stores (normal_exits @ break_exits)
  in
  match joined with
  | None -> { Places.terminated with exits = propagated_exits }
  | Some post_store ->
      let post_store =
        match (loop.schedule, ctx.charges) with
        | Concurrent, Some tracker when not ctx.is_ghost ->
            Charges.spend_wait_for_tasks tracker post_store
        | _ -> post_store
      in
      { fallthrough = Some post_store; exits = propagated_exits }

let lower_while ~lower_statements ~lower_block (ctx : Places.context) (store : Store.t)
    ~(loop : Mir.loop) ~(condition : Mir.block) ~(body : Mir.block) ~(failed : Mir.statement list)
    ~(compared : Mir.compared option) : Places.outcome =
  let symbols = ctx.runner.symbols in
  let loop_location = Env.locate ctx.runner.env ctx.source loop.origin in
  let invariants, decreases = extract_clauses ctx store loop in
  let allows_forever = allows_run_forever ctx in
  let modified_parts =
    Frame_analysis.collect_modified_parts ctx store
      [ condition; body; { statements = failed; value = None } ]
  in
  let started =
    start_loop ctx ~cost_store:store ~entry_store:store ~loop ~invariants ~modified_parts
      ~prepare_head:(fun havoced loop_costs ->
        ( havoced,
          havoced,
          Option.bind loop_costs (fun (_, lc) ->
              Loop_costs.declare_iterations havoced ctx.runner lc),
          () ))
  in
  let cond_out : Places.block_outcome = lower_block ctx started.head_store condition in
  match cond_out.value with
  | None ->
      let cond_leaving = { cond_out.exits with breaks = []; continues = [] } in
      let post_store =
        if ctx.bound_vars = [] then Store.join_stores ~symbols cond_out.exits.breaks
        else Store.join_stores cond_out.exits.breaks
      in
      { fallthrough = post_store; exits = cond_leaving }
  | Some (after_cond, cond_term) ->
      let iter_store =
        if ctx.bound_vars = [] then Store.restrict ~symbols after_cond cond_term
        else Store.restrict after_cond cond_term
      in
      let failed_store =
        if ctx.bound_vars = [] then Store.restrict ~symbols after_cond (Logic.not_ cond_term)
        else Store.restrict after_cond (Logic.not_ cond_term)
      in
      let head_measure =
        match decreases with
        | Some formulas ->
            Explicit
              ( formulas,
                eval_measures ctx
                  { started.head_store with condition = iter_store.condition }
                  formulas )
        | None when allows_forever -> Unmeasured
        | None -> (
            match Option.bind compared (eval_compared ~lower_statements ctx started.head_store) with
            | Some term -> Compared (Option.get compared, term)
            | None -> Unmeasured)
      in
      let iteration_bounds =
        compute_measure_bounds ~lower_statements ctx ~head_store:started.head_store
          ~entry_store:store ~iterations:started.iterations head_measure
      in
      let check_back_edge next_store =
        assert_invariants ctx next_store After_iteration invariants;
        Frame_analysis.assert_preserved_invariants ctx loop_location next_store started.preserved;
        check_termination_step ~lower_statements ctx ~loop_location ~allows_forever
          ~advance_for_decreases:(fun target_store -> (Logic.Boolean true, target_store))
          head_measure next_store
      in
      let body_out, _ =
        run_iteration_body ~lower_statements ctx (Charges.spend_step iter_store)
          ~prepare:(fun _ -> ((), check_back_edge))
          body.statements
      in
      let failed_out = lower_statements ctx failed_store failed in
      let body_out = { body_out with exits = Places.append_exits cond_out.exits body_out.exits } in
      finish_loop ctx ~loop started ~iteration_bounds ~leave_mode:Uncounted
        ~iter_condition:iter_store.condition ~body_out ~failed_exits:failed_out.exits
        ~normal_exit:failed_out.fallthrough ~advance_for_cost:Fun.id ~restore_visited:Fun.id
