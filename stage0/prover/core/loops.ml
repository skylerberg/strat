type measure_kind =
  | Explicit of Mir.formula list * Logic.term list
  | Compared of Mir.compared * Logic.term
  | Terminating
  | Unmeasured

type leave_mode =
  | Uncounted
  | Counted of { total_count : Logic.term; head_count : Logic.term; loop_facts : Logic.term list }

type 'extra started_loop = {
  loop_costs_opt : (State.cost_tracker * Loop_costs.t) option;
  preserved : (Locals.local * Types.ty * Catalog.Prover.value * Logic.term) list;
  head_state : State.t;
  head_clause_state : State.t;
  iterations : Logic.term option;
  loop_mark : Obligations.mark;
  extra : 'extra;
}

type visited_frame = {
  loop_location : Obligation.location;
  invariants : Mir.formula list;
  decreases : Mir.formula list option;
  allows_forever : bool;
  part_key : Locals.local;
  part_ty : Types.ty;
  visited_elem_ty : Types.ty;
  visited_ty : Types.ty;
  visited_sort : Logic.sort;
  empty_visited : Logic.term;
  entry_visited_facts : Logic.term list;
  head_visited : Logic.term;
  head_len : Logic.term;
  head_len_fact : Logic.term;
  next_visited_for_cost : Logic.term;
  modified_parts : (Locals.local * string list) list;
  restore_visited : State.t -> State.t;
}

let allows_run_forever (state : State.t) =
  match state.termination with
  | Some term -> term.allows_run_forever
  | None -> not state.env.terminates

let is_active_formula (state : State.t) (formula : Mir.formula) =
  match Conditions.decide state.env ~substitution:state.substitution formula.holds_when with
  | Always | In_run _ -> true
  | Elsewhere (Some undecided) ->
      State.note state (Check.Undecided undecided);
      false
  | Elsewhere None -> false

let extract_clauses (state : State.t) (loop : Mir.loop) =
  let invariants =
    List.filter_map
      (function
        | Mir.Invariant formula when is_active_formula state formula -> Some formula | _ -> None)
      loop.clauses
  in
  let decreases =
    List.find_map
      (function
        | Mir.Decreases formulas -> (
            match List.filter (is_active_formula state) formulas with
            | [] -> None
            | active -> Some active)
        | Mir.Invariant _ | Cost _ -> None)
      loop.clauses
  in
  (invariants, decreases)

let assert_invariants (state : State.t) moment invariants =
  List.iter
    (fun (inv : Mir.formula) ->
      let eval_state = State.in_spec ~holds_when:inv.holds_when state in
      let term = State.eval_formula eval_state ~emit_checks:true inv in
      State.assert_ state
        (Check.make ~holds_when:inv.holds_when
           (Env.locate state.env state.source inv.origin)
           (Loop_invariant { clause = Env.quote state.source inv.origin; moment })
           term))
    invariants

let assume_invariants (state : State.t) invariants =
  List.iter
    (fun (inv : Mir.formula) ->
      let eval_state = State.in_spec ~holds_when:inv.holds_when state in
      let term = State.eval_formula eval_state ~emit_checks:false inv in
      State.assume state term)
    invariants

let eval_measures (state : State.t) formulas =
  List.map
    (fun (formula : Mir.formula) ->
      let eval_state = State.in_spec ~holds_when:formula.holds_when state in
      let term = State.eval_formula eval_state ~emit_checks:true formula in
      Encoding.make_rank_term
        (Encoding.substitute_type state.env state.substitution formula.type_)
        term)
    formulas

let eval_compared (state : State.t) (compared : Mir.compared) =
  let _, _, (out : State.outcome) =
    State.collect state ~assume_asserts:false (fun local_state ->
        State.lower_statements local_state compared.statements)
  in
  Option.bind out.fallthrough (fun prep_state ->
      let left = Places.read_operand_pure prep_state compared.left
      and right = Places.read_operand_pure prep_state compared.right in
      Termination.make_compared_measure compared.comparison left right)

let compute_measure_bounds ~head_state ~entry_state ~iterations measure =
  let relate ~on_entry ~at_head =
    Option.iter
      (fun iters ->
        let last = Symbols.fresh (State.symbols head_state) "last" Logic.Int in
        State.assume head_state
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
      let _, _, measures =
        State.collect entry_state ~assume_asserts:false (fun local_state ->
            eval_measures local_state [ formula ])
      in
      match measures with [ on_entry ] -> relate ~on_entry ~at_head | _ -> [])
  | Compared (compared, at_head) -> (
      match eval_compared entry_state compared with
      | Some on_entry -> relate ~on_entry ~at_head
      | None -> [])
  | Explicit _ | Terminating | Unmeasured -> []

let check_termination_step ~loop_location ~allows_forever ~advance_for_decreases measure
    (next_state : State.t) =
  match measure with
  | Explicit (formulas, before_terms) ->
      let step_guard, dec_state = advance_for_decreases next_state in
      let dec_state = State.restrict dec_state step_guard in
      let after_terms = eval_measures dec_state formulas in
      State.assert_ dec_state
        (Capabilities.make_termination_check loop_location Loop_measure_may_not_decrease
           (Logic.decreases_lexicographically before_terms after_terms))
  | Compared (compared, before) -> (
      match eval_compared next_state compared with
      | Some after ->
          State.assert_ next_state
            (Capabilities.make_termination_check loop_location Loop_measure_may_not_decrease
               Logic.(less_equal (int 0) before &&& less after before))
      | None when not allows_forever ->
          State.assert_ next_state
            (Capabilities.make_termination_check loop_location Loop_measure_may_not_decrease
               (Logic.Boolean false))
      | None -> ())
  | Terminating -> ()
  | Unmeasured ->
      if not allows_forever then
        State.assert_ next_state
          (Capabilities.make_unmeasured_loop_check next_state.env loop_location)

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

let start_loop ?holds_parts ~(cost_state : State.t) ~(entry_state : State.t) ~(loop : Mir.loop)
    ~invariants ~modified_parts prepare_head =
  let holds_parts = Option.value holds_parts ~default:modified_parts in
  let preserved = Places.collect_preserved_invariants cost_state modified_parts in
  let loop_mark = State.mark cost_state in
  assert_invariants entry_state On_entry invariants;
  let loop_costs_opt =
    match cost_state.charges with
    | Some tracker when (not cost_state.is_ghost) && cost_state.costs.spent <> [] ->
        let changed = Places.build_changed_parts cost_state modified_parts in
        let holds =
          Places.build_changed_parts cost_state
            (List.sort_uniq compare (List.map (fun (key, _) -> (key, [])) holds_parts))
        in
        Some
          ( tracker,
            Loop_costs.enter tracker cost_state ~entry:entry_state loop.clauses ~holds ~changed )
    | _ -> None
  in
  let havoced = State.havoc_parts cost_state modified_parts in
  Places.assume_preserved_invariants havoced preserved;
  let head_state, head_clause_state, iterations, extra = prepare_head havoced loop_costs_opt in
  let head_clause_state =
    match loop_costs_opt with
    | Some (_, loop_costs) -> Loop_costs.enter_head head_clause_state loop_costs ~iterations
    | None -> head_clause_state
  in
  let head_state = State.set_spent head_state head_clause_state.costs.spent in
  assume_invariants head_clause_state invariants;
  { loop_costs_opt; preserved; head_state; head_clause_state; iterations; loop_mark; extra }

let run_iteration_body (iter_state : State.t) ?(bindings = []) ~prepare stmts =
  let bind_out : State.outcome =
    if bindings = [] then State.continue_with iter_state
    else State.lower_statements iter_state bindings
  in
  match bind_out.fallthrough with
  | None -> (bind_out, None)
  | Some after_bind ->
      let prepared, check_back = prepare after_bind in
      let body_out : State.outcome = State.lower_statements after_bind stmts in
      Option.iter (fun next -> State.scoped next check_back) body_out.fallthrough;
      List.iter (fun next -> State.scoped next check_back) body_out.exits.continues;
      ( {
          State.fallthrough = body_out.fallthrough;
          exits = State.append_exits bind_out.exits body_out.exits;
        },
        Some prepared )

let finish_loop ?(failed_exits = State.empty_exits) ~(loop : Mir.loop) (started : _ started_loop)
    ~iteration_bounds ~leave_mode ~iter_condition ~(body_out : State.outcome) ~normal_exit
    ~advance_for_cost ~restore_visited : State.outcome =
  let body_leaving_exits = { body_out.exits with breaks = []; continues = [] } in
  let leave_states =
    body_out.exits.breaks
    @ List.map (fun (ret : State.return_exit) -> ret.state) body_out.exits.returns
    @ List.map (fun (yld : State.yield_exit) -> yld.state) body_out.exits.yields
    @ List.map (fun (cnl : State.cancel_exit) -> cnl.state) body_out.exits.cancels
  in
  let resolved_opt =
    Option.map
      (fun (tracker, loop_costs) ->
        let ends =
          List.map advance_for_cost (Option.to_list body_out.fallthrough @ body_out.exits.continues)
        in
        let breaks = List.map advance_for_cost leave_states in
        let facts = iter_condition :: State.facts_since started.head_state started.loop_mark in
        ( tracker,
          Loop_costs.check_iterations ~under:iter_condition tracker loop.origin
            started.head_clause_state loop_costs ~iterations:started.iterations ~iteration_bounds
            ~facts ~ends ~breaks ))
      started.loop_costs_opt
  in
  let next_iterations =
    Option.map (fun iters -> Logic.add iters (Logic.int 1)) started.iterations
  in
  let apply_leave ~clause_at ~iters ~is_break state =
    match resolved_opt with
    | None -> state
    | Some (tracker, resolved) -> (
        match leave_mode with
        | Uncounted ->
            Loop_costs.leave tracker ~clause_at state resolved ~iterations:iters
              ~most:iteration_bounds
        | Counted { total_count; head_count; loop_facts } ->
            let count = if is_break then Logic.add head_count (Logic.int 1) else head_count in
            Loop_costs.leave_counted tracker ~clause_at state resolved ~iterations:iters
              ~most:[ total_count ] ~count ~facts:loop_facts)
  in
  let leave_iter_state state =
    apply_leave ~clause_at:(advance_for_cost state) ~iters:next_iterations ~is_break:true
      (restore_visited state)
  in
  let leave_normal_state state =
    apply_leave ~clause_at:started.head_clause_state ~iters:started.iterations ~is_break:false
      (restore_visited state)
  in
  let normal_exits = Option.to_list (Option.map leave_normal_state normal_exit) in
  let break_exits = List.map leave_iter_state body_out.exits.breaks in
  let propagated_exits =
    State.append_exits
      (State.map_exit_states leave_iter_state body_leaving_exits)
      (State.map_exit_states leave_normal_state failed_exits)
  in
  match State.join (normal_exits @ break_exits) with
  | None -> { State.terminated with exits = propagated_exits }
  | Some post_state ->
      let post_state =
        match loop.schedule with
        | Concurrent -> Charges.spend_wait_for_tasks post_state
        | Sequential | Parallel -> post_state
      in
      { fallthrough = Some post_state; exits = propagated_exits }

let lower_while (state : State.t) ~(loop : Mir.loop) ~(condition : Mir.block) ~(body : Mir.block)
    ~(failed : Mir.statement list) ~(compared : Mir.compared option) : State.outcome =
  let loop_location = Env.locate state.env state.source loop.origin in
  let invariants, decreases = extract_clauses state loop in
  let allows_forever = allows_run_forever state in
  let modified_parts =
    Places.collect_modified_parts state [ condition; body; { statements = failed; value = None } ]
  in
  let started =
    start_loop ~cost_state:state ~entry_state:state ~loop ~invariants ~modified_parts
      (fun havoced loop_costs ->
        ( havoced,
          havoced,
          Option.bind loop_costs (fun (_, lc) -> Loop_costs.declare_iterations havoced lc),
          () ))
  in
  let cond_out = State.lower_block started.head_state condition in
  match cond_out.value with
  | None ->
      let cond_leaving = { cond_out.exits with breaks = []; continues = [] } in
      { fallthrough = State.join cond_out.exits.breaks; exits = cond_leaving }
  | Some (after_cond, cond_term) ->
      let iter_state = State.restrict after_cond cond_term
      and failed_state = State.restrict after_cond (Logic.not_ cond_term) in
      let head_measure =
        match decreases with
        | Some formulas ->
            Explicit
              ( formulas,
                eval_measures { started.head_state with condition = iter_state.condition } formulas
              )
        | None when allows_forever -> Unmeasured
        | None -> (
            match Option.bind compared (eval_compared started.head_state) with
            | Some term -> Compared (Option.get compared, term)
            | None -> Unmeasured)
      in
      let iteration_bounds =
        compute_measure_bounds ~head_state:started.head_state ~entry_state:state
          ~iterations:started.iterations head_measure
      in
      let check_back_edge next_state =
        assert_invariants next_state After_iteration invariants;
        Places.assert_preserved_invariants next_state loop_location started.preserved;
        check_termination_step ~loop_location ~allows_forever
          ~advance_for_decreases:(fun target_state -> (Logic.Boolean true, target_state))
          head_measure next_state
      in
      let body_out, _ =
        run_iteration_body (Charges.spend_step iter_state)
          ~prepare:(fun _ -> ((), check_back_edge))
          body.statements
      in
      let failed_out = State.lower_statements failed_state failed in
      let body_out = { body_out with exits = State.append_exits cond_out.exits body_out.exits } in
      finish_loop ~loop started ~iteration_bounds ~leave_mode:Uncounted
        ~iter_condition:iter_state.condition ~body_out ~failed_exits:failed_out.exits
        ~normal_exit:failed_out.fallthrough ~advance_for_cost:Fun.id ~restore_visited:Fun.id

let emit_step_visited (state : State.t) frame ~next_visited = function
  | Some item ->
      State.assumes state
        (Sequences.make_append_axioms (State.symbols state) frame.visited_elem_ty frame.head_visited
           next_visited item)
  | None ->
      State.assume state
        (Logic.equal
           (Sequences.make_length frame.visited_elem_ty next_visited)
           (Logic.add frame.head_len (Logic.int 1)))

let make_back_edge frame ~preserved ?(extra_check = fun _ -> ()) ~appended_item
    ~advance_for_invariants ~advance_for_decreases measure (next_state : State.t) =
  let next_visited = Symbols.fresh (State.symbols next_state) "visited.next" frame.visited_sort in
  let next_state = State.with_visited next_state (Some next_visited) in
  emit_step_visited next_state frame ~next_visited appended_item;
  assert_invariants (advance_for_invariants next_state) After_iteration frame.invariants;
  Places.assert_preserved_invariants next_state frame.loop_location preserved;
  extra_check next_state;
  check_termination_step ~loop_location:frame.loop_location ~allows_forever:frame.allows_forever
    ~advance_for_decreases measure next_state

let loop_mentions_visited (loop : Mir.loop) =
  let has_visited (formula : Mir.formula) =
    let seen = ref false in
    Mir.iter_formula
      (fun (stmt : Mir.statement) ->
        match stmt.kind with
        | Basic (Assign { value = Specification Visited; _ }) -> seen := true
        | _ -> ())
      formula;
    !seen
  in
  List.exists
    (function
      | Mir.Invariant formula -> has_visited formula
      | Decreases formulas -> List.exists has_visited formulas
      | Cost { bound = Order_of formula | At_most formula | Exactly formula; _ } ->
          has_visited formula)
    loop.clauses

let make_cursor_model_reader (state : State.t) ~cursor ~cursor_ty ~visited_ty ~next_origin
    (loop : Mir.loop) =
  let env = state.env in
  if not (loop_mentions_visited loop) then None
  else
    let model_trait : Types.trait_reference =
      { trait = Well_known.make_path Model; trait_arguments = []; associated = [] }
    in
    Option.map
      (fun _ ->
        let model_callee =
          Callee.resolve env state.substitution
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
        fun (read_state : State.t) ->
          let arg : State.passed_arg =
            {
              position = 0;
              mode = Read;
              place = None;
              type_ = cursor_ty;
              declared_type = cursor_ty;
              term = Places.read_place read_state cursor;
            }
          in
          snd
            (Calls.apply
               { read_state with is_ghost = true; charges = None }
               ~origin:next_origin ~result_type:visited_ty ~declared_result_type:visited_ty
               model_callee [ arg ]))
      (Encoding.find_impl env model_trait cursor_ty)

let states_only_amortized (callee : Callee.t) =
  match callee.target with
  | Definition { contract = Some contract; _ } ->
      let costs =
        List.concat_map
          (fun (clauses : Contracts.clauses) -> clauses.costs)
          (Contracts.list_clause_sets contract)
      in
      List.exists
        (fun (cost : Mir.cost) ->
          cost.amortized
          && not
               (List.exists
                  (fun (other : Mir.cost) ->
                    (not other.amortized) && other.resource = cost.resource)
                  costs))
        costs
  | _ -> false

let lower_pull_for (state : State.t) frame ~(loop : Mir.loop) ~(bindings : Mir.block)
    ~(body : Mir.block) ~cursor ~(next : Mir.callee) ~next_origin : State.outcome =
  let env = state.env and symbols = State.symbols state in
  let seq_len term = Sequences.make_length frame.visited_elem_ty term in
  let cursor_ty = Encoding.compute_place_type env state.substitution state.infos cursor in
  let option_ty =
    Types.Named { path = Well_known.make_path Option; arguments = [ Types.Type frame.part_ty ] }
  in
  let init_model_opt =
    Option.map
      (fun read_model -> (read_model, read_model state))
      (make_cursor_model_reader state ~cursor ~cursor_ty ~visited_ty:frame.visited_ty ~next_origin
         loop)
  in
  State.assumes state frame.entry_visited_facts;
  let next_callee = Callee.resolve env state.substitution next.target ~lends:None ~uses:next.uses in
  let holds_parts =
    if states_only_amortized next_callee then frame.modified_parts
    else Places.collect_modified_parts state [ bindings; body ]
  in
  let started =
    start_loop ~cost_state:state ~entry_state:(State.with_visited state (Some frame.empty_visited))
      ~loop ~invariants:frame.invariants ~modified_parts:frame.modified_parts ~holds_parts
      (fun havoced loop_costs ->
        let head_state = State.with_visited havoced (Some frame.head_visited) in
        State.assumes head_state
          [ frame.head_len_fact; Logic.less_equal (Logic.int 0) frame.head_len ];
        let head_model_info =
          Option.map
            (fun (read_model, init_model) ->
              let head_model = read_model head_state in
              let init_len = seq_len init_model and head_m_len = seq_len head_model in
              State.assumes head_state
                [
                  Logic.(less_equal (int 0) frame.head_len &&& less_equal frame.head_len init_len);
                  Logic.equal (Logic.add frame.head_len head_m_len) init_len;
                  make_prefix_equal_axiom "cursor.visited" ~trigger:frame.head_visited
                    frame.visited_elem_ty frame.head_visited frame.head_len
                    (Sequences.make_at frame.visited_elem_ty init_model);
                  make_prefix_equal_axiom "cursor.remaining" ~trigger:head_model
                    frame.visited_elem_ty head_model head_m_len (fun pos ->
                      Sequences.make_at frame.visited_elem_ty init_model
                        (Logic.add frame.head_len pos));
                  Sequence_theory.make_extensionality symbols frame.visited_elem_ty
                    frame.head_visited init_model;
                ];
              (read_model, init_model, head_model))
            init_model_opt
        in
        (head_state, head_state, Option.map (fun _ -> frame.head_len) loop_costs, head_model_info))
  in
  let pre_next_measure =
    match frame.decreases with
    | Some formulas -> Explicit (formulas, eval_measures started.head_state formulas)
    | None when Types.may_use (Built_in Run_forever) next_callee.uses -> Unmeasured
    | None -> Terminating
  in
  let iteration_bounds =
    compute_measure_bounds ~head_state:started.head_state ~entry_state:state
      ~iterations:started.iterations pre_next_measure
  in
  let cursor_term = Places.read_place started.head_state cursor in
  let arg : State.passed_arg =
    {
      position = 0;
      mode = Mut;
      place = Some cursor;
      type_ = cursor_ty;
      declared_type = cursor_ty;
      term = cursor_term;
    }
  in
  Option.iter
    (fun (term : State.termination_hooks) ->
      term.check_call started.head_state ~origin:next_origin ~fallback_origin:loop.origin
        next_callee
        [ (0, cursor_term) ])
    started.head_state.termination;
  let after_next, option_term =
    Calls.apply started.head_state ~origin:next_origin ~result_type:option_ty
      ~declared_result_type:option_ty next_callee [ arg ]
  in
  let has_more = Logic.Is (Encoding.make_constructor_symbol option_ty (Some "Some"), option_term) in
  let some_field =
    match Option.bind (Encoding.find_constructors env option_ty) (List.assoc_opt (Some "Some")) with
    | Some ((field, _) :: _) -> field
    | _ -> "value"
  in
  let pulled_part = Encoding.select_field env option_ty (Some "Some") some_field option_term in
  Option.iter
    (fun (read_model, init_model, head_model) ->
      let head_m_len = seq_len head_model in
      let after_model = read_model after_next in
      let after_m_len = seq_len after_model in
      let tail_matches =
        make_prefix_equal_axiom "cursor.order" ~trigger:after_model frame.visited_elem_ty
          after_model after_m_len (fun idx ->
            Sequences.make_at frame.visited_elem_ty head_model (Logic.add idx (Logic.int 1)))
      in
      let order_holds =
        Logic.(
          has_more
          ==> (less (int 0) head_m_len
              &&& equal pulled_part (Sequences.make_at frame.visited_elem_ty head_model (int 0))
              &&& equal (add after_m_len (int 1)) head_m_len
              &&& tail_matches)
          &&& (not_ has_more ==> equal head_m_len (int 0)))
      in
      State.assert_ after_next (Check.make frame.loop_location Visited_out_of_order order_holds);
      State.assume after_next
        (make_prefix_equal_axiom "cursor.done" ~guard:(Logic.not_ has_more) ~trigger:init_model
           frame.visited_elem_ty frame.head_visited (seq_len init_model)
           (Sequences.make_at frame.visited_elem_ty init_model)))
    started.extra;
  let iter_base = State.restrict after_next has_more
  and normal_exit = State.restrict after_next (Logic.not_ has_more) in
  State.assumes iter_base
    [
      Encoding.make_in_range frame.part_ty pulled_part;
      Validity_theory.make_valid_term env frame.part_ty pulled_part;
    ];
  let iter_state =
    Charges.spend_step
      (State.note_valid
         (State.bind iter_base frame.part_key frame.part_ty pulled_part)
         frame.part_ty pulled_part)
  in
  let body_out, _ =
    run_iteration_body iter_state ~bindings:bindings.statements
      ~prepare:(fun _ ->
        ( (),
          make_back_edge frame ~preserved:started.preserved ~appended_item:(Some pulled_part)
            ~advance_for_invariants:Fun.id
            ~advance_for_decreases:(fun target_state -> (Logic.Boolean true, target_state))
            pre_next_measure ))
      body.statements
  in
  if Option.is_some started.loop_costs_opt then
    emit_step_visited iter_base frame ~next_visited:frame.next_visited_for_cost (Some pulled_part);
  finish_loop ~loop started ~iteration_bounds ~leave_mode:Uncounted
    ~iter_condition:iter_base.condition ~body_out ~normal_exit:(Some normal_exit)
    ~advance_for_cost:(fun target_state ->
      State.with_visited target_state (Some frame.next_visited_for_cost))
    ~restore_visited:frame.restore_visited

let read_range_bounds (state : State.t) ~part_ty ~elements ~start ~stop ~inclusive =
  let after_count, count_value =
    match elements with
    | Some { Mir.count; _ } -> (
        match (State.lower_block state count).value with
        | Some (after, term) -> (after, Some term)
        | None -> (state, None))
    | None -> (state, None)
  in
  let start_term = Places.read_operand after_count start in
  let stop_term = Option.value count_value ~default:(Places.read_operand after_count stop) in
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

let lower_quantified_range (state : State.t) ~quantifier ~decides ~part_key ~part_ty ~elements
    ~start ~stop ~inclusive ~(bindings : Mir.block) ~(body : Mir.block) : State.outcome =
  let env = state.env and symbols = State.symbols state in
  let after_count, start_term, stop_term, total_count, _ =
    read_range_bounds state ~part_ty ~elements ~start ~stop ~inclusive
  in
  let mark = Symbols.mark symbols in
  let idx_var = Symbols.fresh_constant symbols "q_idx" Logic.Int in
  let idx = Logic.Symbol idx_var in
  let in_bounds = Encoding.make_in_values part_ty idx ~low:start_term ~high:stop_term ~inclusive in
  let decides_key = Locals.make_key state.infos decides in
  let decides_ty = Encoding.substitute_type env state.substitution state.infos.(decides).type_ in
  let holds, q_after_state, iter_assumptions =
    State.scoped_under after_count (fun outer_scoped ->
        Obligations.scoped_under outer_scoped.sink in_bounds (fun () ->
            State.assume outer_scoped (Encoding.make_in_range part_ty idx);
            let q_state =
              State.note_valid
                (State.bind
                   { outer_scoped with bound_vars = idx_var :: outer_scoped.bound_vars }
                   part_key part_ty idx)
                part_ty idx
            in
            let iter_mark = State.mark q_state in
            let holds, q_after =
              Symbols.with_binders symbols
                [ (idx_var, Logic.Int) ]
                (fun () ->
                  match (State.lower_statements q_state bindings.statements).fallthrough with
                  | Some after_bind -> (
                      match (State.lower_statements after_bind body.statements).fallthrough with
                      | Some after_body ->
                          ( Option.value
                              (Locals.find_opt decides_key after_body.locals)
                              ~default:(Logic.Boolean (quantifier = Language.Quantifier.Forall)),
                            after_body )
                      | None -> (Symbols.fresh symbols "diverged" Logic.Bool, after_bind))
                  | None -> (Symbols.fresh symbols "diverged" Logic.Bool, q_state))
            in
            (holds, q_after, State.facts_since q_state iter_mark)))
  in
  let after_count =
    if after_count.costs.spent = [] || after_count.is_ghost then after_count
    else
      State.spend after_count (fun counter ->
          let spent =
            Costs.since
              ~start:(State.lookup_spent after_count counter)
              (State.lookup_spent q_after_state counter)
          in
          if Symbols.mentions_fresh_since mark spent || Logic.mentions [ idx_var ] spent then
            Charges.declare_unknown_amount after_count counter
          else
            match counter.counting with
            | Units ->
                Logic.add
                  (Logic.multiply (Logic.at_least_zero total_count) (Logic.add spent (Logic.int 1)))
                  (Logic.int 1)
            | At_most | Exactly ->
                if spent = Costs.zero then Costs.zero
                else Charges.declare_unknown_amount after_count counter)
  in
  State.assumes after_count
    (lift_bound_assumptions idx_var ~in_bounds
       ~nonempty:(Logic.less (Logic.int 0) total_count)
       iter_assumptions);
  let result_term =
    match quantifier with
    | Language.Quantifier.Forall ->
        Logic.forall ([ (idx_var, Logic.Int) ], Logic.( ==> ) in_bounds holds)
    | Exists -> Logic.Exists ([ (idx_var, Logic.Int) ], Logic.( &&& ) in_bounds holds)
  in
  let scoped_facts = List.filter (fun fact -> Logic.mentions [ idx_var ] fact) iter_assumptions in
  if scoped_facts <> [] then
    State.note after_count (Check.Quantifier_facts (result_term, scoped_facts));
  State.continue_with (State.bind after_count decides_key decides_ty result_term)

let split_at_lend lent statements =
  let rec scan prefix = function
    | [] -> (List.rev prefix, [])
    | ({ kind = Basic (Lend { part; _ }); _ } as stmt : Mir.statement) :: rest when part = lent ->
        (List.rev (stmt :: prefix), rest)
    | stmt :: rest -> scan (stmt :: prefix) rest
  in
  scan [] statements

let build_range_prefix_facts (frame : visited_frame) ~elements ~part_at ~element_prefix
    (head_state : State.t) =
  let env = head_state.env and symbols = State.symbols head_state in
  match elements with
  | None ->
      [
        make_prefix_equal_axiom "range.visited" ~trigger:frame.head_visited frame.visited_elem_ty
          frame.head_visited frame.head_len part_at;
      ]
  | Some { Mir.collection; element; _ } -> (
      try
        let col_ty =
          Encoding.compute_place_type env head_state.substitution head_state.infos collection
        in
        let col_term = Places.read_place_pure head_state collection in
        match Sequences.model_of env col_ty col_term with
        | Some (elem, model) ->
            [
              make_prefix_equal_axiom "range.visited" ~trigger:frame.head_visited elem
                frame.head_visited frame.head_len (Sequences.make_at elem model);
              Sequence_theory.make_extensionality symbols elem frame.head_visited model;
            ]
        | None ->
            let lent_facts =
              match element with
              | Lent_by_call lent when head_state.infos.(lent).kind <> Lent Mut ->
                  let pos_var = Symbols.fresh_name symbols "range.pos" in
                  let pos = Logic.Symbol pos_var in
                  let pos_in_bounds = Logic.(less_equal (int 0) pos &&& less pos frame.head_len) in
                  let pos_part = part_at pos in
                  let pos_state =
                    State.note_valid
                      (State.bind
                         {
                           head_state with
                           condition = Logic.Boolean true;
                           is_ghost = true;
                           charges = None;
                           bound_vars = pos_var :: head_state.bound_vars;
                         }
                         frame.part_key frame.part_ty pos_part)
                      frame.part_ty pos_part
                  in
                  let lent_assumes, _, lent_term_opt =
                    Symbols.with_binders symbols
                      [ (pos_var, Logic.Int) ]
                      (fun () ->
                        State.collect pos_state ~assume_asserts:false (fun local_state ->
                            Option.bind
                              (State.lower_statements local_state element_prefix).fallthrough
                              (fun after ->
                                Locals.find_opt (Locals.make_key head_state.infos lent) after.locals)))
                  in
                  let lifted =
                    lift_bound_assumptions pos_var ~in_bounds:pos_in_bounds
                      ~nonempty:(Logic.less (Logic.int 0) frame.head_len)
                      lent_assumes
                  in
                  Option.fold ~none:lifted
                    ~some:(fun lent_term ->
                      Logic.forall
                        ( [ (pos_var, Logic.Int) ],
                          Logic.( ==> ) pos_in_bounds
                            (Logic.equal
                               (Sequences.make_at frame.visited_elem_ty frame.head_visited pos)
                               lent_term) )
                      :: lifted)
                    lent_term_opt
              | _ -> []
            in
            let ext_facts =
              match
                Sequence_theory.find_model_function env symbols col_ty ~model:frame.visited_ty
              with
              | Some model_fn ->
                  [
                    Sequence_theory.make_extensionality symbols frame.visited_elem_ty
                      frame.head_visited (model_fn col_term);
                  ]
              | None -> []
            in
            lent_facts @ ext_facts
      with Env.Unsupported _ -> [])

let lower_range_for (state : State.t) (frame : visited_frame) ~(loop : Mir.loop) ~elements
    ~(bindings : Mir.block) ~(body : Mir.block) ~start ~stop ~inclusive : State.outcome =
  let pre_loop_mark = State.mark state in
  let after_count, _, stop_term, total_count, part_at =
    read_range_bounds state ~part_ty:frame.part_ty ~elements ~start ~stop ~inclusive
  in
  State.assumes after_count frame.entry_visited_facts;
  let element_prefix, loop_body_stmts =
    match elements with
    | Some { Mir.element = Lent_by_call lent; _ } ->
        let prefix, rest = split_at_lend lent body.statements in
        (bindings.statements @ prefix, rest)
    | _ -> (bindings.statements, body.statements)
  in
  let bind_index (base_state : State.t) idx =
    let part_term = part_at idx in
    let bound =
      State.note_valid
        (State.bind base_state frame.part_key frame.part_ty part_term)
        frame.part_ty part_term
    in
    if elements <> None then bound
    else
      let _, _, out =
        State.collect bound ~assume_asserts:false (fun local_state ->
            State.lower_statements local_state bindings.statements)
      in
      Option.fold ~none:bound
        ~some:(fun after -> { after with condition = base_state.condition })
        out.fallthrough
  in
  let collection_is_modified =
    match elements with
    | Some { Mir.collection; _ } ->
        let roots = List.map fst frame.modified_parts in
        List.exists
          (fun (_, (resolved : Mir.place)) ->
            match resolved.root with
            | Local local -> List.mem (Locals.make_key state.infos local) roots
            | _ -> false)
          (Places.resolve_aliases state collection)
    | None -> false
  in
  let started =
    start_loop ~cost_state:after_count
      ~entry_state:
        (bind_index (State.with_visited after_count (Some frame.empty_visited)) (Logic.int 0))
      ~loop ~invariants:frame.invariants ~modified_parts:frame.modified_parts
      (fun havoced loop_costs ->
        let head_state = State.with_visited havoced (Some frame.head_visited) in
        let col_facts =
          build_range_prefix_facts frame ~elements ~part_at ~element_prefix head_state
        in
        let head_count_assumes =
          match elements with
          | Some { count; _ } when collection_is_modified -> (
              let count_assumes, _, count_out =
                State.collect head_state ~assume_asserts:true (fun count_state ->
                    State.lower_block count_state count)
              in
              match count_out.value with
              | Some (_, head_stop) -> count_assumes @ [ Logic.equal head_stop stop_term ]
              | None -> [])
          | _ -> []
        in
        State.assumes head_state
          ([
             frame.head_len_fact;
             Logic.(less_equal (int 0) frame.head_len &&& less_equal frame.head_len total_count);
           ]
          @ col_facts @ head_count_assumes);
        ( head_state,
          bind_index head_state frame.head_len,
          Option.map (fun _ -> frame.head_len) loop_costs,
          () ))
  in
  let loop_facts = State.facts_since state pre_loop_mark in
  let current_part = part_at frame.head_len and has_more = Logic.less frame.head_len total_count in
  let iter_base = State.restrict started.head_state has_more
  and normal_exit = State.restrict started.head_state (Logic.not_ has_more) in
  State.assume iter_base (Encoding.make_in_range frame.part_ty current_part);
  let iter_state =
    Charges.spend_step
      (State.note_valid
         (State.bind iter_base frame.part_key frame.part_ty current_part)
         frame.part_ty current_part)
  in
  let advance_for_invariants target_state =
    bind_index target_state (Logic.add frame.head_len (Logic.int 1))
  in
  let advance_for_decreases target_state =
    ( Logic.less (Logic.add frame.head_len (Logic.int 1)) total_count,
      advance_for_invariants target_state )
  in
  let count_unchanged_check next_state =
    match elements with
    | Some { count; _ } when collection_is_modified ->
        Option.iter
          (fun (after_count_state, after_stop) ->
            State.assert_ after_count_state
              (Check.make frame.loop_location Element_count_changes
                 (Logic.equal after_stop stop_term)))
          (State.lower_block next_state count).value
    | _ -> ()
  in
  let body_out, appended_item_opt =
    run_iteration_body iter_state ~bindings:element_prefix
      ~prepare:(fun after_bind ->
        let appended_item =
          match elements with
          | Some { element = Lent_by_call local; _ } ->
              Locals.find_opt (Locals.make_key state.infos local) after_bind.locals
          | Some { element = Sequence_element { place; _ }; _ } ->
              Some (Places.read_place_pure after_bind place)
          | None -> Some current_part
        in
        let measure =
          match frame.decreases with
          | Some formulas -> Explicit (formulas, eval_measures after_bind formulas)
          | None -> Terminating
        in
        ( appended_item,
          make_back_edge frame ~preserved:started.preserved ~extra_check:count_unchanged_check
            ~appended_item ~advance_for_invariants ~advance_for_decreases measure ))
      loop_body_stmts
  in
  let appended_item = Option.join appended_item_opt in
  if Option.is_some started.loop_costs_opt then
    emit_step_visited iter_base frame ~next_visited:frame.next_visited_for_cost appended_item;
  finish_loop ~loop started ~iteration_bounds:[ total_count ]
    ~leave_mode:(Counted { total_count; head_count = frame.head_len; loop_facts })
    ~iter_condition:iter_base.condition ~body_out ~normal_exit:(Some normal_exit)
    ~advance_for_cost:(fun target_state ->
      advance_for_invariants (State.with_visited target_state (Some frame.next_visited_for_cost)))
    ~restore_visited:frame.restore_visited

let lower_for (state : State.t) ~(loop : Mir.loop) ~(iteration : Mir.iteration) ~(part : Mir.local)
    ~(elements : Mir.elements option) ~(bindings : Mir.block) ~(body : Mir.block) : State.outcome =
  let env = state.env and symbols = State.symbols state in
  let part_ty = Encoding.substitute_type env state.substitution state.infos.(part).type_ in
  let part_key = Locals.make_key state.infos part in
  match (iteration, loop.quantified) with
  | Range { start; stop; inclusive }, Some { quantifier; decides } ->
      lower_quantified_range state ~quantifier ~decides ~part_key ~part_ty ~elements ~start ~stop
        ~inclusive ~bindings ~body
  | _ -> (
      let invariants, decreases = extract_clauses state loop in
      let visited_elem_ty =
        match elements with
        | Some { element = Lent_by_call local; _ } ->
            Encoding.substitute_type env state.substitution state.infos.(local).type_
        | Some { element = Sequence_element { place; _ }; _ } ->
            Encoding.compute_place_type env state.substitution state.infos place
        | None -> part_ty
      in
      let visited_ty = Encoding.make_sequence_type visited_elem_ty in
      let visited_sort = Encoding.sort_of visited_ty in
      let empty_visited = Symbols.fresh symbols "visited.empty" visited_sort in
      let head_visited = Symbols.fresh symbols "visited.head" visited_sort in
      let head_len = Symbols.fresh symbols "visited.index" Logic.Int in
      let extra_modified =
        match iteration with
        | Pull { cursor; _ } ->
            List.filter_map
              (fun (_, (resolved : Mir.place)) ->
                match resolved.root with
                | Local local ->
                    Some
                      ( Locals.make_key state.infos local,
                        Mir.list_leading_fields resolved.projections )
                | Constant _ | Literal _ -> None)
              (Places.resolve_aliases state cursor)
        | Range _ -> []
      in
      let frame : visited_frame =
        {
          loop_location = Env.locate env state.source loop.origin;
          invariants;
          decreases;
          allows_forever = allows_run_forever state;
          part_key;
          part_ty;
          visited_elem_ty;
          visited_ty;
          visited_sort;
          empty_visited;
          entry_visited_facts =
            [
              Logic.equal (Sequences.make_length visited_elem_ty empty_visited) (Logic.int 0);
              Sequences.make_empty_sum_axiom symbols visited_elem_ty empty_visited;
            ];
          head_visited;
          head_len;
          head_len_fact = Logic.equal (Sequences.make_length visited_elem_ty head_visited) head_len;
          next_visited_for_cost = Symbols.fresh symbols "visited.step" visited_sort;
          modified_parts =
            ((part_key, []) :: extra_modified)
            @ Places.collect_modified_parts state [ bindings; body ];
          restore_visited = (fun target_state -> State.with_visited target_state state.visited);
        }
      in
      match iteration with
      | Range { start; stop; inclusive } ->
          lower_range_for state frame ~loop ~elements ~bindings ~body ~start ~stop ~inclusive
      | Pull { cursor; next; next_origin } ->
          lower_pull_for state frame ~loop ~bindings ~body ~cursor ~next ~next_origin)
