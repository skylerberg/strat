type measure_kind =
  | Explicit of Mir.formula list * Logic.term list
  | Compared of Mir.compared * Logic.term
  | Terminating
  | Unmeasured

type leave_mode =
  | Uncounted
  | Counted of { total_count : Logic.term; head_count : Logic.term; loop_facts : Logic.term list }

let allows_run_forever (ctx : Places.context) =
  match ctx.termination with
  | Some term -> Termination.allows_run_forever term
  | None -> not ctx.runner.env.terminates

let is_active_formula vc (ctx : Places.context) (formula : Mir.formula) =
  match Conditions.decide ctx.runner.env ~substitution:ctx.substitution formula.holds_when with
  | Always | In_run _ -> true
  | Elsewhere (Some undecided) ->
      Vc.emit_note vc (Undecided undecided);
      false
  | Elsewhere None -> false

let extract_clauses vc (ctx : Places.context) (loop : Mir.loop) =
  let invariants =
    List.filter_map
      (function Mir.Invariant f when is_active_formula vc ctx f -> Some f | _ -> None)
      loop.clauses
  in
  let decreases =
    List.find_map
      (function
        | Mir.Decreases fs -> (
            match List.filter (is_active_formula vc ctx) fs with [] -> None | active -> Some active)
        | Mir.Invariant _ | Cost _ -> None)
      loop.clauses
  in
  (invariants, decreases)

let eval_loop_formula (ctx : Places.context) (store : Store.t) (formula : Mir.formula) =
  Spec.eval
    (Store.to_spec_context ctx.runner ~source:ctx.source ~substitution:ctx.substitution
       ~holds_when:formula.holds_when store)
    formula

let assert_invariants vc (ctx : Places.context) (store : Store.t) moment invariants =
  List.iter
    (fun (inv : Mir.formula) ->
      let ev = eval_loop_formula ctx store inv in
      Vc.emit_evaluated vc ev;
      Vc.emit_assert vc
        (Vc.make_check ~holds_when:inv.holds_when
           (Env.locate ctx.runner.env ctx.source inv.origin)
           (Loop_invariant { clause = Env.quote ctx.source inv.origin; moment })
           ev.term))
    invariants

let assume_invariants vc (ctx : Places.context) (store : Store.t) invariants =
  List.iter
    (fun (inv : Mir.formula) ->
      let ev = eval_loop_formula ctx store inv in
      Vc.emit_notes vc ev.notes;
      Vc.emit_assumes vc ev.assumptions;
      Vc.emit_assume vc ev.term)
    invariants

let eval_measures vc (ctx : Places.context) (store : Store.t) formulas =
  List.map
    (fun (f : Mir.formula) ->
      let ev = eval_loop_formula ctx store f in
      Vc.emit_evaluated vc ev;
      Encoding.make_rank_term (Encoding.substitute_type ctx.runner.env ctx.substitution f.type_) ev.term)
    formulas

let eval_compared ~lower_statements (ctx : Places.context) (store : Store.t) (c : Mir.compared) =
  let _, (out : Places.outcome) = Vc.build (fun b -> lower_statements b ctx store c.statements) in
  Option.bind out.fallthrough (fun prep_store ->
      let _, (l, r) =
        Vc.build (fun b ->
            (Places.read_operand b ctx prep_store c.left, Places.read_operand b ctx prep_store c.right))
      in
      Termination.make_compared_measure c.comparison l r)

let compute_measure_bounds vc ~lower_statements (ctx : Places.context) ~entry_store ~iterations
    measure =
  let relate ~on_entry ~at_head =
    Option.iter
      (fun iters ->
        let last = Logic.Symbol (Symbols.fresh ctx.runner.symbols "last" Logic.Int) in
        Vc.emit_assume vc
          Logic.(
            (equal iters (int 0) ==> less_equal at_head on_entry)
            &&& (greater_equal iters (int 1)
                ==> (less_equal (int 0) last
                    &&& less_equal (add (subtract iters (int 1)) last) on_entry
                    &&& less at_head last))))
      iterations;
    [ Logic.add on_entry (Logic.int 1) ]
  in
  match measure with
  | Explicit ([ f ], [ at_head ]) -> (
      match snd (Vc.build (fun b -> eval_measures b ctx entry_store [ f ])) with
      | [ on_entry ] -> relate ~on_entry ~at_head
      | _ -> [])
  | Compared (c, at_head) -> (
      match eval_compared ~lower_statements ctx entry_store c with
      | Some on_entry -> relate ~on_entry ~at_head
      | None -> [])
  | Explicit _ | Terminating | Unmeasured -> []

let check_termination_step vc ~lower_statements (ctx : Places.context) ~loop_location ~allows_forever
    ~advance_for_decreases measure next_store =
  match measure with
  | Explicit (formulas, before_terms) ->
      let step_guard, dec_store = advance_for_decreases next_store in
      Vc.emit_scope vc (fun inner ->
          Vc.emit_guard inner step_guard;
          let after_terms = eval_measures inner ctx dec_store formulas in
          Vc.emit_assert inner
            (Vc.make_check loop_location Loop_measure_may_not_decrease
               (Logic.decreases_lexicographically before_terms after_terms)))
  | Compared (c, before) -> (
      match eval_compared ~lower_statements ctx next_store c with
      | Some after ->
          Vc.emit_assert vc
            (Vc.make_check loop_location Loop_measure_may_not_decrease
               Logic.(less_equal (int 0) before &&& less after before))
      | None when not allows_forever ->
          Vc.emit_assert vc
            (Vc.make_check loop_location Loop_measure_may_not_decrease (Logic.Boolean false))
      | None -> ())
  | Terminating -> ()
  | Unmeasured ->
      if not allows_forever then
        match ctx.runner.env.ruled_out with
        | Some { capability = Built_in Run_forever; condition } ->
            Vc.emit_assert vc
              (Vc.make_check loop_location
                 (Unmeasured_loop_where_ruled_out { condition })
                 (Logic.Boolean false))
        | _ -> ()

let make_prefix_equal_axiom label ?(guard = Logic.Boolean true) ~trigger elem seq bound rhs =
  let idx_var = Symbols.make_variable label in
  let idx = Logic.Symbol idx_var in
  Logic.forall ~trigger:[ Sequences.make_at elem trigger idx ]
    ( [ (idx_var, Logic.Int) ],
      Logic.(
        guard &&& less_equal (int 0) idx &&& less idx bound
        ==> equal (Sequences.make_at elem seq idx) (rhs idx)) )

type started_loop = {
  loop_costs_opt : (Charges.tracker * Loop_costs.t) option;
  preserved : (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list;
  head_store : Store.t;
  head_clause_store : Store.t;
  iterations : Logic.term option;
  before_head_defs_vc : Vc.block;
  after_head_defs_vc : Vc.block;
}

let start_loop ?holds_parts (ctx : Places.context) ~cost_store ~entry_store ~(loop : Mir.loop) ~invariants
    ~modified_parts ~extra_before_vc ~prepare_head =
  let holds_parts = Option.value holds_parts ~default:modified_parts in
  let preserved = Places.collect_preserved_invariants ctx cost_store modified_parts in
  let before_vc, (loop_costs_opt, havoced_store) =
    Vc.build (fun b ->
        assert_invariants b ctx entry_store On_entry invariants;
        let lc =
          match ctx.charges with
          | Some tracker when (not ctx.is_ghost) && cost_store.Store.costs.spent <> [] ->
              let changed = Places.build_changed_parts ctx cost_store modified_parts in
              let holds =
                Places.build_changed_parts ctx cost_store
                  (List.map (fun (k, _) -> (k, [])) holds_parts)
              in
              Some
                ( tracker,
                  Loop_costs.enter b tracker ~source:ctx.source ~substitution:ctx.substitution
                    cost_store ~entry:entry_store loop.clauses ~holds ~changed )
          | _ -> None
        in
        let s = Store.havoc_parts b ctx.runner.env ctx.runner.symbols cost_store modified_parts in
        Places.assume_preserved_invariants b ctx s preserved;
        (lc, s))
  in
  let prep_before_vc, (head_store, head_clause_store, iterations, prep_after_vc) =
    Vc.build (fun b -> prepare_head b havoced_store loop_costs_opt)
  in
  let head_cost_vc, head_clause_store =
    Vc.build (fun b ->
        match loop_costs_opt with
        | Some (_, lc) ->
            Loop_costs.enter_head b ctx.runner ~source:ctx.source ~substitution:ctx.substitution
              head_clause_store lc ~iterations
        | None -> head_clause_store)
  in
  let head_store = Store.set_spent head_store head_clause_store.costs.spent in
  let assume_inv_vc = Vc.build_block (fun b -> assume_invariants b ctx head_clause_store invariants) in
  {
    loop_costs_opt;
    preserved;
    head_store;
    head_clause_store;
    iterations;
    before_head_defs_vc = extra_before_vc @ before_vc @ prep_before_vc;
    after_head_defs_vc = head_cost_vc @ prep_after_vc @ assume_inv_vc;
  }

let finish_loop vc (ctx : Places.context) ~(loop : Mir.loop) (started : started_loop)
    ~extra_after_head_vc ~iteration_bounds ~leave_mode ~has_more ~iter_prefix_vc ~body_vc
    ~(body_out : Places.outcome) ~continue_exits ~step_cost_vc ~back_edge_vc ~failed_vc
    ~normal_exit ~advance_for_cost ~restore_visited : Places.outcome =
  let after_head_defs_vc = started.after_head_defs_vc @ extra_after_head_vc in
  let head_defs_vc, (cost_check_vc, resolved_opt) =
    match started.loop_costs_opt with
    | None -> ([], ([], None))
    | Some (tracker, lc) ->
        let ends =
          Option.fold ~none:[] ~some:(fun s -> [ (has_more, advance_for_cost s) ]) body_out.fallthrough
          @ List.map (fun (g, s) -> (Logic.( &&& ) has_more g, advance_for_cost s)) continue_exits
        in
        let breaks =
          List.map
            (fun ({ path; store = s } : Places.exit) ->
              (Logic.conjunction (has_more :: path), advance_for_cost s))
            body_out.breaks
        in
        let facts =
          has_more
          :: Vc.collect_assumptions
               (started.before_head_defs_vc @ after_head_defs_vc @ iter_prefix_vc @ body_vc
              @ step_cost_vc)
        in
        Vc.build (fun h ->
            let checks, resolved =
              Vc.build (fun c ->
                  Loop_costs.check_iterations ~head_vc:h ~checks_vc:c tracker ~source:ctx.source
                    ~substitution:ctx.substitution loop.origin started.head_clause_store lc
                    ~iterations:started.iterations ~iteration_bounds ~facts ~ends ~breaks)
            in
            (checks, Some (tracker, resolved)))
  in
  let next_iterations = Option.map (fun it -> Logic.add it (Logic.int 1)) started.iterations in
  let leave_vc, all_exits =
    Vc.build (fun lvc ->
        let apply_leave ~clause_at ~iters ~is_break s =
          match resolved_opt with
          | None -> s
          | Some (tracker, resolved) -> (
              match leave_mode with
              | Uncounted ->
                  Loop_costs.leave lvc tracker ~source:ctx.source ~substitution:ctx.substitution
                    ~clause_at s resolved ~iterations:iters ~most:iteration_bounds
              | Counted { total_count; head_count; loop_facts } ->
                  let count = if is_break then Logic.add head_count (Logic.int 1) else head_count in
                  Loop_costs.leave_counted lvc tracker ~source:ctx.source
                    ~substitution:ctx.substitution ~clause_at s resolved ~iterations:iters
                    ~most:[ total_count ] ~count ~facts:loop_facts)
        in
        let normal_exits =
          Option.fold ~none:[]
            ~some:(fun (guard, exit_store) ->
              [
                ( guard,
                  apply_leave ~clause_at:started.head_clause_store ~iters:started.iterations
                    ~is_break:false (restore_visited exit_store) );
              ])
            normal_exit
        in
        let break_exits =
          List.map
            (fun ({ path; store = bs } : Places.exit) ->
              ( Logic.conjunction (has_more :: path),
                apply_leave ~clause_at:(advance_for_cost bs) ~iters:next_iterations ~is_break:true
                  (restore_visited bs) ))
            body_out.breaks
        in
        normal_exits @ break_exits)
  in
  Vc.emit_block vc (started.before_head_defs_vc @ head_defs_vc @ after_head_defs_vc);
  if body_out.breaks = [] then (
    Vc.emit_scope vc (fun inner ->
        Vc.emit_guard inner has_more;
        Vc.emit_block inner
          (iter_prefix_vc @ body_vc @ step_cost_vc @ back_edge_vc @ cost_check_vc));
    if failed_vc <> [] then
      Vc.emit_scope vc (fun inner ->
          Vc.emit_guard inner (Logic.not_ has_more);
          Vc.emit_block inner failed_vc))
  else
    Vc.emit_branch vc
      [
        {
          guard = has_more;
          body = iter_prefix_vc @ body_vc @ step_cost_vc @ Vc.scope (back_edge_vc @ cost_check_vc);
        };
        { guard = Logic.not_ has_more; body = failed_vc };
      ];
  Vc.emit_block vc leave_vc;
  match Places.merge_exit_stores all_exits with
  | None -> { Places.terminated with cancels = body_out.cancels }
  | Some post_store ->
      let post_store =
        match (loop.schedule, ctx.charges) with
        | Concurrent, Some tracker when not ctx.is_ghost -> Charges.spend_wait_for_tasks vc tracker post_store
        | _ -> post_store
      in
      Vc.emit_guard vc (Logic.disjunction (List.map fst all_exits));
      { fallthrough = Some post_store; breaks = []; cancels = body_out.cancels }

let run_iteration_body ~lower_statements (ctx : Places.context) iter_store ~prefix_vc
    ?(bindings = []) ~prepare stmts =
  let continue_exits = ref [] in
  let body_vc, (body_out, prepared, check_back) =
    Vc.build (fun b ->
        Vc.emit_block b prefix_vc;
        let bind_out =
          if bindings = [] then Places.continue_with iter_store
          else lower_statements b ctx iter_store bindings
        in
        match (bind_out : Places.outcome).fallthrough with
        | None -> (bind_out, None, fun _ _ -> ())
        | Some after_bind ->
            let prepared, check_back = prepare after_bind in
            let loop_ctx =
              {
                ctx with
                path = [];
                exits =
                  {
                    ctx.exits with
                    on_continue =
                      (fun inner path s ->
                        continue_exits := (Logic.conjunction path, s) :: !continue_exits;
                        Vc.emit_scope inner (fun c -> check_back c s));
                  };
              }
            in
            let b_out : Places.outcome = lower_statements b loop_ctx after_bind stmts in
            ( {
                Places.fallthrough = b_out.fallthrough;
                breaks = bind_out.breaks @ b_out.breaks;
                cancels = bind_out.cancels @ b_out.cancels;
              },
              Some prepared,
              check_back ))
  in
  let back_edge_vc =
    Vc.build_block (fun b ->
        Option.iter
          (fun s -> Vc.emit_scope b (fun inner -> check_back inner s))
          body_out.fallthrough)
  in
  (body_vc, body_out, List.rev !continue_exits, prepared, back_edge_vc)

let lower_while ~lower_statements ~lower_block vc (ctx : Places.context) (store : Store.t)
    ~(loop : Mir.loop) ~(condition : Mir.block) ~(body : Mir.block) ~(failed : Mir.statement list)
    ~(compared : Mir.compared option) : Places.outcome =
  let loop_location = Env.locate ctx.runner.env ctx.source loop.origin in
  let invariants, decreases = extract_clauses vc ctx loop in
  let allows_forever = allows_run_forever ctx in
  let modified_parts =
    Places.collect_modified_parts ctx store [ condition; body; { statements = failed; value = None } ]
  in
  let started =
    start_loop ctx ~cost_store:store ~entry_store:store ~loop ~invariants ~modified_parts
      ~extra_before_vc:[] ~prepare_head:(fun b s lc ->
        (s, s, Option.bind lc (fun (_, c) -> Loop_costs.declare_iterations b ctx.runner c), []))
  in
  let cond_vc, (cond_out : Places.block_outcome) =
    Vc.build (fun b -> lower_block b ctx started.head_store condition)
  in
  match cond_out.value with
  | None ->
      Vc.emit_block vc (started.before_head_defs_vc @ started.after_head_defs_vc);
      Vc.emit_scope vc (fun inner -> Vc.emit_block inner cond_vc);
      Places.terminated
  | Some (after_cond, cond_term) ->
      let head_measure_vc, head_measure =
        Vc.build (fun b ->
            match decreases with
            | Some formulas -> Explicit (formulas, eval_measures b ctx started.head_store formulas)
            | None when allows_forever -> Unmeasured
            | None -> (
                match Option.bind compared (eval_compared ~lower_statements ctx started.head_store) with
                | Some term -> Compared (Option.get compared, term)
                | None -> Unmeasured))
      in
      let iter_bound_vc, iteration_bounds =
        Vc.build (fun b ->
            compute_measure_bounds b ~lower_statements ctx ~entry_store:store
              ~iterations:started.iterations head_measure)
      in
      let check_back_edge inner next_store =
        assert_invariants inner ctx next_store After_iteration invariants;
        Places.assert_preserved_invariants inner ctx loop_location next_store started.preserved;
        check_termination_step inner ~lower_statements ctx ~loop_location ~allows_forever
          ~advance_for_decreases:(fun s -> (Logic.Boolean true, s))
          head_measure next_store
      in
      let body_vc, body_out, continue_exits, _, back_edge_vc =
        run_iteration_body ~lower_statements ctx (Charges.spend_step after_cond) ~prefix_vc:[]
          ~prepare:(fun _ -> ((), check_back_edge))
          body.statements
      in
      let failed_vc, failed_out = Vc.build (fun b -> lower_statements b ctx after_cond failed) in
      finish_loop vc ctx ~loop started ~extra_after_head_vc:(iter_bound_vc @ cond_vc)
        ~iteration_bounds ~leave_mode:Uncounted ~has_more:cond_term ~iter_prefix_vc:head_measure_vc
        ~body_vc ~body_out ~continue_exits ~step_cost_vc:[] ~back_edge_vc ~failed_vc
        ~normal_exit:(Option.map (fun s -> (Logic.not_ cond_term, s)) failed_out.fallthrough)
        ~advance_for_cost:Fun.id ~restore_visited:Fun.id

let read_range_bounds ~lower_block vc (ctx : Places.context) (store : Store.t) ~part_ty ~elements
    ~start ~stop ~inclusive =
  let after_count, count_value =
    match elements with
    | Some { Mir.count; _ } -> (
        let out : Places.block_outcome = lower_block vc ctx store count in
        match out.value with Some (after, term) -> (after, Some term) | None -> (store, None))
    | None -> (store, None)
  in
  let start_term = Places.read_operand vc ctx after_count start in
  let stop_term =
    match count_value with Some term -> term | None -> Places.read_operand vc ctx after_count stop
  in
  let raw =
    Logic.normalize_linear
      (Encoding.count_values part_ty ~low:start_term ~high:stop_term ~inclusive)
  in
  let total_count =
    match raw with
    | Logic.Integer value -> Logic.Integer (Z.max Z.zero value)
    | _ -> Logic.ite (Logic.less raw (Logic.int 0)) (Logic.int 0) raw
  in
  (after_count, start_term, stop_term, total_count, Encoding.offset_value part_ty ~low:start_term)

let lower_quantified_range ~lower_statements ~lower_block vc (ctx : Places.context) (store : Store.t)
    ~quantifier ~decides ~part_key ~part_ty ~elements ~start ~stop ~inclusive
    ~(bindings : Mir.block) ~(body : Mir.block) : Places.outcome =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let after_count, start_term, stop_term, total_count, _ =
    read_range_bounds ~lower_block vc ctx store ~part_ty ~elements ~start ~stop ~inclusive
  in
  let q_mark = Symbols.mark symbols in
  let q_var = Symbols.fresh symbols "q_idx" Logic.Int in
  let q = Logic.Symbol q_var in
  let q_in_bounds = Encoding.make_in_values part_ty q ~low:start_term ~high:stop_term ~inclusive in
  let q_store = Store.note_valid (Store.bind after_count part_key part_ty q) part_ty q in
  let decides_key = Locals.make_key ctx.infos decides in
  let decides_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(decides).type_ in
  let default_holds = Logic.Boolean (quantifier = Language.Quantifier.Forall) in
  let q_ctx = { ctx with bound_vars = q_var :: ctx.bound_vars } in
  let iter_vc, (holds, q_after_store) =
    Vc.build (fun b ->
        match (lower_statements b q_ctx q_store bindings.statements : Places.outcome).fallthrough with
        | Some after_bind -> (
            match (lower_statements b q_ctx after_bind body.statements : Places.outcome).fallthrough with
            | Some after_body ->
                (Option.value (Locals.find_opt decides_key after_body.locals) ~default:default_holds, after_body)
            | None -> (default_holds, after_bind))
        | None -> (default_holds, q_store))
  in
  Vc.emit_scope vc (fun inner ->
      Vc.emit_guard inner q_in_bounds;
      Vc.emit_assume inner (Encoding.make_in_range part_ty q);
      Vc.emit_block inner iter_vc);
  let after_count =
    if after_count.costs.spent = [] || ctx.is_ghost then after_count
    else
      Store.spend after_count (fun counter ->
          let spent =
            Costs.since ~start:(Store.lookup_spent after_count counter)
              (Store.lookup_spent q_after_store counter)
          in
          if Symbols.mentions_fresh_since q_mark spent || Logic.mentions [ q_var ] spent then
            Charges.declare_unknown_amount vc symbols counter
          else
            match counter.counting with
            | Units ->
                Logic.add
                  (Logic.multiply (Logic.at_least_zero total_count) (Logic.add spent (Logic.int 1)))
                  (Logic.int 1)
            | At_most | Exactly ->
                if spent = Costs.zero then Costs.zero else Charges.declare_unknown_amount vc symbols counter)
  in
  List.iter
    (fun fact ->
      let lifted =
        if not (Logic.mentions [ q_var ] fact) then Logic.(less (int 0) total_count ==> fact)
        else
          let trigger =
            match fact with
            | Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) ->
                [ Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args) ]
            | _ -> []
          in
          Logic.forall ~trigger ([ (q_var, Logic.Int) ], Logic.( ==> ) q_in_bounds fact)
      in
      Vc.emit_assume vc lifted)
    (Vc.collect_assumptions iter_vc);
  let result_term =
    match quantifier with
    | Language.Quantifier.Forall -> Logic.forall ([ (q_var, Logic.Int) ], Logic.( ==> ) q_in_bounds holds)
    | Exists -> Logic.Exists ([ (q_var, Logic.Int) ], Logic.( &&& ) q_in_bounds holds)
  in
  Places.continue_with (Store.bind after_count decides_key decides_ty result_term)

let loop_mentions_visited (loop : Mir.loop) =
  let has_visited (f : Mir.formula) =
    let seen = ref false in
    Mir.iter_formula
      (fun (s : Mir.statement) ->
        match s.kind with Basic (Assign { value = Specification Visited; _ }) -> seen := true | _ -> ())
      f;
    !seen
  in
  List.exists
    (function
      | Mir.Invariant f -> has_visited f
      | Decreases fs -> List.exists has_visited fs
      | Cost { bound = Order_of f | At_most f | Exactly f; _ } -> has_visited f)
    loop.clauses

let make_cursor_model_reader (ctx : Places.context) ~cursor ~cursor_ty ~visited_ty ~next_origin
    (loop : Mir.loop) =
  let env = ctx.runner.env in
  if not (loop_mentions_visited loop) then None
  else
    let model_trait : Types.trait_reference =
      { trait = Well_known.make_path Model; trait_arguments = []; associated = [] }
    in
    Option.map
      (fun _ ->
        let model_callee =
          Callee.resolve env ctx.substitution
            (Core.Trait_method
               {
                 trait = model_trait;
                 name = "model";
                 evidence = Bound;
                 self_type = cursor_ty;
                 instantiation = { type_arguments = []; capability_arguments = [] };
               })
            ~lends:None ~uses:Types.no_capabilities
        in
        fun b read_store ->
          let arg : Store.passed_arg =
            {
              position = 0;
              mode = Read;
              place = None;
              type_ = cursor_ty;
              declared_type = cursor_ty;
              term = Places.read_place b ctx read_store cursor;
            }
          in
          snd
            (Calls.apply b { ctx with is_ghost = true; charges = None } read_store
               ~origin:next_origin ~result_type:visited_ty ~declared_result_type:visited_ty
               model_callee [ arg ]))
      (Encoding.find_impl env model_trait cursor_ty)

let lower_for ~lower_statements ~lower_block vc (ctx : Places.context) (store : Store.t)
    ~(loop : Mir.loop) ~(iteration : Mir.iteration) ~(part : Mir.local)
    ~(elements : Mir.elements option) ~(bindings : Mir.block) ~(body : Mir.block) : Places.outcome =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let part_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(part).type_ in
  let part_key = Locals.make_key ctx.infos part in
  match (iteration, loop.quantified) with
  | Range { start; stop; inclusive }, Some { quantifier; decides } ->
      lower_quantified_range ~lower_statements ~lower_block vc ctx store ~quantifier ~decides
        ~part_key ~part_ty ~elements ~start ~stop ~inclusive ~bindings ~body
  | _ -> (
      let loop_location = Env.locate env ctx.source loop.origin in
      let invariants, decreases = extract_clauses vc ctx loop in
      let allows_forever = allows_run_forever ctx in
      let visited_elem_ty =
        match elements with
        | Some { element = Lent_by_call l; _ } -> Encoding.substitute_type env ctx.substitution ctx.infos.(l).type_
        | Some { element = Sequence_element { place; _ }; _ } ->
            Encoding.compute_place_type env ctx.substitution ctx.infos place
        | None -> part_ty
      in
      let visited_ty = Encoding.make_sequence_type visited_elem_ty in
      let visited_sort = Encoding.sort_of visited_ty in
      let seq_len term = Sequences.make_length visited_elem_ty term in
      let empty_visited = Logic.Symbol (Symbols.fresh symbols "visited.empty" visited_sort) in
      let entry_visited_vc =
        Vc.assume_all
          [
            Logic.equal (seq_len empty_visited) (Logic.int 0);
            Sequences.make_empty_sum_axiom symbols visited_elem_ty empty_visited;
          ]
      in
      let extra_modified =
        match iteration with
        | Pull { cursor; _ } ->
            List.filter_map
              (fun (_, (r : Mir.place)) ->
                match r.root with
                | Local l -> Some (Locals.make_key ctx.infos l, Places.extract_field_prefix r.projections)
                | Constant _ | Literal _ -> None)
              (Places.resolve_aliases ctx store cursor)
        | _ -> []
      in
      let modified_parts =
        ((part_key, []) :: extra_modified) @ Places.collect_modified_parts ctx store [ bindings; body ]
      in
      let head_visited = Logic.Symbol (Symbols.fresh symbols "visited.head" visited_sort) in
      let head_len = Logic.Symbol (Symbols.fresh symbols "visited.index" Logic.Int) in
      let head_len_fact = Logic.equal (seq_len head_visited) head_len in
      let step_visited_vc ~next_visited = function
        | Some item ->
            Vc.assume_all (Sequences.make_append_axioms symbols visited_elem_ty head_visited next_visited item)
        | None -> Vc.assume (Logic.equal (seq_len next_visited) (Logic.add head_len (Logic.int 1)))
      in
      let make_back_edge ~preserved ?(extra_check = fun _ _ -> ()) ~appended_item
          ~advance_for_invariants ~advance_for_decreases measure inner next_store =
        let next_visited = Logic.Symbol (Symbols.fresh symbols "visited.next" visited_sort) in
        let next_store = Store.with_visited next_store (Some next_visited) in
        Vc.emit_block inner (step_visited_vc ~next_visited appended_item);
        assert_invariants inner ctx (advance_for_invariants next_store) After_iteration invariants;
        Places.assert_preserved_invariants inner ctx loop_location next_store preserved;
        extra_check inner next_store;
        check_termination_step inner ~lower_statements ctx ~loop_location ~allows_forever
          ~advance_for_decreases measure next_store
      in
      let restore_visited s = Store.with_visited s store.visited in
      let next_visited_for_cost = Logic.Symbol (Symbols.fresh symbols "visited.step" visited_sort) in
      match iteration with
      | Range { start; stop; inclusive } ->
          let bounds_vc, (after_count, _, stop_term, total_count, part_at) =
            Vc.build (fun b ->
                read_range_bounds ~lower_block b ctx store ~part_ty ~elements ~start ~stop ~inclusive)
          in
          let split_at_lend lent statements =
            let rec scan prefix = function
              | [] -> (List.rev prefix, [])
              | ({ kind = Basic (Lend { part; _ }); _ } as stmt : Mir.statement) :: rest when part = lent ->
                  (List.rev (stmt :: prefix), rest)
              | stmt :: rest -> scan (stmt :: prefix) rest
            in
            scan [] statements
          in
          let element_prefix, loop_body_stmts =
            match elements with
            | Some { element = Lent_by_call lent; _ } ->
                let prefix, rest = split_at_lend lent body.statements in
                (bindings.statements @ prefix, rest)
            | _ -> (bindings.statements, body.statements)
          in
          let bind_index base_store idx =
            let p = part_at idx in
            let s = Store.note_valid (Store.bind base_store part_key part_ty p) part_ty p in
            if elements <> None then s
            else
              Option.value
                (snd (Vc.build (fun b -> lower_statements b ctx s bindings.statements))).Places.fallthrough
                ~default:s
          in
          let collection_is_modified =
            match elements with
            | Some { collection; _ } ->
                let roots = List.map fst modified_parts in
                List.exists
                  (fun (_, (r : Mir.place)) ->
                    match r.root with Local l -> List.mem (Locals.make_key ctx.infos l) roots | _ -> false)
                  (Places.resolve_aliases ctx store collection)
            | None -> false
          in
          let started =
            start_loop ctx ~cost_store:after_count
              ~entry_store:(bind_index (Store.with_visited after_count (Some empty_visited)) (Logic.int 0))
              ~loop ~invariants ~modified_parts ~extra_before_vc:(bounds_vc @ entry_visited_vc)
              ~prepare_head:(fun b havoced lc ->
                let hs = Store.with_visited havoced (Some head_visited) in
                let col_facts =
                  match elements with
                  | Some { collection; element; _ } -> (
                      try
                        let col_ty = Encoding.compute_place_type env ctx.substitution ctx.infos collection in
                        let _, col_term = Vc.build (fun cb -> Places.read_place cb ctx hs collection) in
                        let prefix_facts =
                          match Sequences.model_of env col_ty col_term with
                          | Some (elem, model) ->
                              [
                                make_prefix_equal_axiom "range.visited" ~trigger:head_visited elem
                                  head_visited head_len (Sequences.make_at elem model);
                                Sequence_theory.make_extensionality symbols elem head_visited model;
                              ]
                          | None -> (
                              let lent_facts =
                                match element with
                                | Lent_by_call lent when ctx.infos.(lent).kind <> Lent Mut ->
                                    let pos_var = Symbols.fresh_name symbols "range.pos" in
                                    let pos = Logic.Symbol pos_var in
                                    let pos_in_bounds = Logic.(less_equal (int 0) pos &&& less pos head_len) in
                                    let pos_part = part_at pos in
                                    let pos_store = Store.note_valid (Store.bind hs part_key part_ty pos_part) part_ty pos_part in
                                    let ghost_ctx = { ctx with is_ghost = true; charges = None; bound_vars = pos_var :: ctx.bound_vars } in
                                    let lent_vc, lent_term_opt =
                                      Vc.build (fun lb ->
                                          match (lower_statements lb ghost_ctx pos_store element_prefix : Places.outcome).fallthrough with
                                          | Some st' -> Locals.find_opt (Locals.make_key ctx.infos lent) st'.locals
                                          | None -> None)
                                    in
                                    List.iter (function Vc.Note n -> Vc.emit_note b n | _ -> ()) lent_vc;
                                    let lifted =
                                      List.map
                                        (fun fact ->
                                          if not (Logic.mentions [ pos_var ] fact) then
                                            Logic.(less (int 0) head_len ==> fact)
                                          else
                                            let trigger =
                                              match fact with
                                              | Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) ->
                                                  [ Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args) ]
                                              | _ -> []
                                            in
                                            Logic.forall ~trigger ([ (pos_var, Logic.Int) ], Logic.( ==> ) pos_in_bounds fact))
                                        (Vc.collect_assumptions lent_vc)
                                    in
                                    (match lent_term_opt with
                                    | Some lent_term ->
                                        Logic.forall
                                          ~trigger:[ Sequences.make_at visited_elem_ty head_visited pos ]
                                          ( [ (pos_var, Logic.Int) ],
                                            Logic.( ==> ) pos_in_bounds
                                              (Logic.equal (Sequences.make_at visited_elem_ty head_visited pos) lent_term) )
                                        :: lifted
                                    | None -> lifted)
                                | _ -> []
                              in
                              let ext_facts =
                                match Sequence_theory.find_model_function env symbols col_ty ~model:visited_ty with
                                | Some model_fn ->
                                    [ Sequence_theory.make_extensionality symbols visited_elem_ty head_visited (model_fn col_term) ]
                                | None -> []
                              in
                              lent_facts @ ext_facts)
                        in
                        prefix_facts
                      with Env.Unsupported _ -> [])
                  | None ->
                      [ make_prefix_equal_axiom "range.visited" ~trigger:head_visited visited_elem_ty head_visited head_len part_at ]
                in
                let head_count_assumes =
                  match elements with
                  | Some { count; _ } when collection_is_modified -> (
                      let c_vc, c_out = Vc.build (fun cb -> lower_block cb ctx hs count) in
                      match c_out.Places.value with
                      | Some (_, head_stop) -> Vc.collect_assumptions c_vc @ [ Logic.equal head_stop stop_term ]
                      | None -> [])
                  | _ -> []
                in
                Vc.emit_assumes b
                  ([ head_len_fact; Logic.(less_equal (int 0) head_len &&& less_equal head_len total_count) ]
                  @ col_facts @ head_count_assumes);
                (hs, bind_index hs head_len, Option.map (fun _ -> head_len) lc, []))
          in
          let current_part = part_at head_len and has_more = Logic.less head_len total_count in
          let iter_store =
            Charges.spend_step
              (Store.note_valid (Store.bind started.head_store part_key part_ty current_part)
                 part_ty current_part)
          in
          let advance_for_invariants s = bind_index s (Logic.add head_len (Logic.int 1)) in
          let advance_for_decreases s =
            (Logic.less (Logic.add head_len (Logic.int 1)) total_count, advance_for_invariants s)
          in
          let count_unchanged_check inner next_store =
            match elements with
            | Some { count; _ } when collection_is_modified ->
                Option.iter
                  (fun (_, after_stop) ->
                    Vc.emit_assert inner
                      (Vc.make_check loop_location Element_count_changes (Logic.equal after_stop stop_term)))
                  (lower_block inner ctx next_store count).Places.value
            | _ -> ()
          in
          let body_vc, body_out, continue_exits, prepared_opt, back_edge_vc =
            run_iteration_body ~lower_statements ctx iter_store ~prefix_vc:[] ~bindings:element_prefix
              ~prepare:(fun after_bind ->
                let appended_item =
                  match elements with
                  | Some { element = Lent_by_call l; _ } -> Locals.find_opt (Locals.make_key ctx.infos l) after_bind.locals
                  | Some { element = Sequence_element { place; _ }; _ } ->
                      Some (snd (Vc.build (fun b -> Places.read_place b ctx after_bind place)))
                  | None -> Some current_part
                in
                let hm_vc, measure =
                  Vc.build (fun b ->
                      match decreases with
                      | Some fs -> Explicit (fs, eval_measures b ctx after_bind fs)
                      | None -> Terminating)
                in
                ( (appended_item, hm_vc),
                  make_back_edge ~preserved:started.preserved ~extra_check:count_unchanged_check
                    ~appended_item ~advance_for_invariants ~advance_for_decreases measure ))
              loop_body_stmts
          in
          let appended_item, hm_vc = Option.value prepared_opt ~default:(None, []) in
          let step_cost_vc =
            if started.loop_costs_opt = None then []
            else step_visited_vc ~next_visited:next_visited_for_cost appended_item
          in
          let loop_facts = Vc.collect_assumptions (started.before_head_defs_vc @ started.after_head_defs_vc) in
          finish_loop vc ctx ~loop started ~extra_after_head_vc:[] ~iteration_bounds:[ total_count ]
            ~leave_mode:(Counted { total_count; head_count = head_len; loop_facts }) ~has_more
            ~iter_prefix_vc:(Vc.assume (Encoding.make_in_range part_ty current_part) @ hm_vc)
            ~body_vc ~body_out ~continue_exits ~step_cost_vc ~back_edge_vc ~failed_vc:[]
            ~normal_exit:(Some (Logic.not_ has_more, started.head_store))
            ~advance_for_cost:(fun s -> advance_for_invariants (Store.with_visited s (Some next_visited_for_cost)))
            ~restore_visited
      | Pull { cursor; next; next_origin } ->
          let cursor_ty = Encoding.compute_place_type env ctx.substitution ctx.infos cursor in
          let option_ty =
            Types.Named { path = Well_known.make_path Option; arguments = [ Types.Type part_ty ] }
          in
          let cursor_reader = make_cursor_model_reader ctx ~cursor ~cursor_ty ~visited_ty ~next_origin loop in
          let init_model_vc, init_model_opt =
            match cursor_reader with
            | None -> ([], None)
            | Some read_model ->
                let ivc, im = Vc.build (fun b -> read_model b store) in
                (ivc, Some (read_model, im))
          in
          let next_callee = Callee.resolve env ctx.substitution next.target ~lends:None ~uses:next.uses in
          let holds_parts =
            let states_only_amortized =
              match next_callee.target with
              | Definition { contract = Some contract; _ } ->
                  let next_costs =
                    List.concat_map
                      (fun (c : Contracts.clauses) -> c.costs)
                      (Contracts.list_clause_sets contract)
                  in
                  List.exists
                    (fun (cost : Mir.cost) ->
                      cost.amortized
                      && not
                           (List.exists
                              (fun (other : Mir.cost) ->
                                (not other.amortized) && other.resource = cost.resource)
                              next_costs))
                    next_costs
              | _ -> false
            in
            if states_only_amortized then modified_parts
            else Places.collect_modified_parts ctx store [ bindings; body ]
          in
          let head_model_ref = ref None in
          let started =
            start_loop ctx ~cost_store:store ~entry_store:(Store.with_visited store (Some empty_visited))
              ~loop ~invariants ~modified_parts ~holds_parts ~extra_before_vc:(init_model_vc @ entry_visited_vc)
              ~prepare_head:(fun b havoced lc ->
                let hs = Store.with_visited havoced (Some head_visited) in
                Vc.emit_assumes b [ head_len_fact; Logic.less_equal (Logic.int 0) head_len ];
                let head_model_vc =
                  match init_model_opt with
                  | None -> []
                  | Some (read_model, init_model) ->
                      let hvc, head_model = Vc.build (fun hb -> read_model hb hs) in
                      head_model_ref := Some (read_model, init_model, head_model);
                      let init_len = seq_len init_model and head_m_len = seq_len head_model in
                      hvc
                      @ Vc.assume_all
                          [
                            Logic.(less_equal (int 0) head_len &&& less_equal head_len init_len);
                            Logic.equal (Logic.add head_len head_m_len) init_len;
                            make_prefix_equal_axiom "cursor.visited" ~trigger:head_visited visited_elem_ty
                              head_visited head_len (Sequences.make_at visited_elem_ty init_model);
                            make_prefix_equal_axiom "cursor.remaining" ~trigger:head_model visited_elem_ty
                              head_model head_m_len (fun pos ->
                                Sequences.make_at visited_elem_ty init_model (Logic.add head_len pos));
                            Sequence_theory.make_extensionality symbols visited_elem_ty head_visited init_model;
                          ]
                in
                (hs, hs, Option.map (fun _ -> head_len) lc, head_model_vc))
          in
          let pre_next_measure_vc, pre_next_measure =
            Vc.build (fun b ->
                match decreases with
                | Some fs -> Explicit (fs, eval_measures b ctx started.head_store fs)
                | None when Types.may_use (Built_in Run_forever) next_callee.uses -> Unmeasured
                | None -> Terminating)
          in
          let iter_bound_vc, iteration_bounds =
            Vc.build (fun b ->
                compute_measure_bounds b ~lower_statements ctx ~entry_store:store
                  ~iterations:started.iterations pre_next_measure)
          in
          let next_vc, (after_next, option_term) =
            Vc.build (fun b ->
                let cursor_term = Places.read_place b ctx started.head_store cursor in
                let arg : Store.passed_arg =
                  { position = 0; mode = Mut; place = Some cursor; type_ = cursor_ty; declared_type = cursor_ty; term = cursor_term }
                in
                Option.iter
                  (fun term ->
                    match Termination.check_call term ~origin:next_origin next_callee [ (0, cursor_term) ] with
                    | [] -> Vc.emit_block b (Termination.check_call term ~origin:loop.origin next_callee [ (0, cursor_term) ])
                    | t_vc -> Vc.emit_block b t_vc)
                  ctx.termination;
                Calls.apply b ctx started.head_store ~origin:next_origin ~result_type:option_ty
                  ~declared_result_type:option_ty next_callee [ arg ])
          in
          let has_more = Logic.Is (Encoding.make_constructor_symbol option_ty (Some "Some"), option_term) in
          let some_field =
            match Option.bind (Encoding.find_constructors env option_ty) (List.assoc_opt (Some "Some")) with
            | Some ((field, _) :: _) -> field
            | _ -> "value"
          in
          let pulled_part = Encoding.select_field env option_ty (Some "Some") some_field option_term in
          let after_next_model_vc =
            match !head_model_ref with
            | None -> []
            | Some (read_model, init_model, head_model) ->
                Vc.build_block (fun b ->
                    let head_m_len = seq_len head_model in
                    let after_model = read_model b after_next in
                    let after_m_len = seq_len after_model in
                    let tail_matches =
                      make_prefix_equal_axiom "cursor.order" ~trigger:after_model visited_elem_ty
                        after_model after_m_len (fun ci ->
                          Sequences.make_at visited_elem_ty head_model (Logic.add ci (Logic.int 1)))
                    in
                    let order_holds =
                      Logic.(
                        (has_more
                        ==> (less (int 0) head_m_len
                            &&& equal pulled_part (Sequences.make_at visited_elem_ty head_model (int 0))
                            &&& equal (add after_m_len (int 1)) head_m_len
                            &&& tail_matches))
                        &&& (not_ has_more ==> equal head_m_len (int 0)))
                    in
                    Vc.emit_assert b (Vc.make_check loop_location Visited_out_of_order order_holds);
                    Vc.emit_assume b
                      (make_prefix_equal_axiom "cursor.done" ~guard:(Logic.not_ has_more)
                         ~trigger:init_model visited_elem_ty head_visited (seq_len init_model)
                         (Sequences.make_at visited_elem_ty init_model)))
          in
          let pulled_valid_vc =
            Vc.assume (Encoding.make_in_range part_ty pulled_part)
            @ Vc.assume (Validity_theory.make_valid_term env part_ty pulled_part)
          in
          let iter_store =
            Charges.spend_step
              (Store.note_valid (Store.bind after_next part_key part_ty pulled_part)
                 part_ty pulled_part)
          in
          let body_vc, body_out, continue_exits, _, back_edge_vc =
            run_iteration_body ~lower_statements ctx iter_store ~prefix_vc:pulled_valid_vc
              ~bindings:bindings.statements
              ~prepare:(fun _ ->
                ( (),
                  make_back_edge ~preserved:started.preserved ~appended_item:(Some pulled_part)
                    ~advance_for_invariants:Fun.id
                    ~advance_for_decreases:(fun s -> (Logic.Boolean true, s))
                    pre_next_measure ))
              body.statements
          in
          let step_cost_vc =
            if started.loop_costs_opt = None then []
            else step_visited_vc ~next_visited:next_visited_for_cost (Some pulled_part)
          in
          finish_loop vc ctx ~loop started
            ~extra_after_head_vc:(iter_bound_vc @ pre_next_measure_vc @ next_vc @ after_next_model_vc)
            ~iteration_bounds ~leave_mode:Uncounted ~has_more ~iter_prefix_vc:[] ~body_vc ~body_out
            ~continue_exits ~step_cost_vc ~back_edge_vc ~failed_vc:[]
            ~normal_exit:(Some (Logic.not_ has_more, after_next))
            ~advance_for_cost:(fun s -> Store.with_visited s (Some next_visited_for_cost))
            ~restore_visited)
