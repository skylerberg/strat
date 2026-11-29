let read_range_bounds ~lower_block vc (ctx : Places.context) (store : Store.t) ~part_ty ~elements
    ~start ~stop ~inclusive =
  let after_count, count_value =
    match elements with
    | Some { Mir.count; _ } -> (
        match (lower_block vc ctx store count : Places.block_outcome).value with
        | Some (after, term) -> (after, Some term)
        | None -> (store, None))
    | None -> (store, None)
  in
  let start_term = Places.read_operand vc ctx after_count start in
  let stop_term = Option.value count_value ~default:(Places.read_operand vc ctx after_count stop) in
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

let lower_quantified_range ~lower_statements ~lower_block vc (ctx : Places.context)
    (store : Store.t) ~quantifier ~decides ~part_key ~part_ty ~elements ~start ~stop ~inclusive
    ~(bindings : Mir.block) ~(body : Mir.block) : Places.outcome =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let after_count, start_term, stop_term, total_count, _ =
    read_range_bounds ~lower_block vc ctx store ~part_ty ~elements ~start ~stop ~inclusive
  in
  let mark = Symbols.mark symbols in
  let idx_var = Symbols.fresh symbols "q_idx" Logic.Int in
  let idx = Logic.Symbol idx_var in
  let in_bounds = Encoding.make_in_values part_ty idx ~low:start_term ~high:stop_term ~inclusive in
  let q_store = Store.note_valid (Store.bind after_count part_key part_ty idx) part_ty idx in
  let decides_key = Locals.make_key ctx.infos decides in
  let decides_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(decides).type_ in
  let default_holds = Logic.Boolean (quantifier = Language.Quantifier.Forall) in
  let q_ctx = { ctx with bound_vars = idx_var :: ctx.bound_vars } in
  let iter_vc, (holds, q_after_store) =
    Vc.build (fun builder ->
        match
          (lower_statements builder q_ctx q_store bindings.statements : Places.outcome).fallthrough
        with
        | Some after_bind -> (
            match
              (lower_statements builder q_ctx after_bind body.statements : Places.outcome)
                .fallthrough
            with
            | Some after_body ->
                ( Option.value (Locals.find_opt decides_key after_body.locals) ~default:default_holds,
                  after_body )
            | None -> (default_holds, after_bind))
        | None -> (default_holds, q_store))
  in
  Vc.emit_scope vc (fun inner ->
      Vc.emit_guard inner in_bounds;
      Vc.emit_assume inner (Encoding.make_in_range part_ty idx);
      Vc.emit_block inner iter_vc);
  let after_count =
    if after_count.costs.spent = [] || ctx.is_ghost then after_count
    else
      Store.spend after_count (fun counter ->
          let spent =
            Costs.since
              ~start:(Store.lookup_spent after_count counter)
              (Store.lookup_spent q_after_store counter)
          in
          if Symbols.mentions_fresh_since mark spent || Logic.mentions [ idx_var ] spent then
            Charges.declare_unknown_amount vc symbols counter
          else
            match counter.counting with
            | Units ->
                Logic.add
                  (Logic.multiply (Logic.at_least_zero total_count) (Logic.add spent (Logic.int 1)))
                  (Logic.int 1)
            | At_most | Exactly ->
                if spent = Costs.zero then Costs.zero
                else Charges.declare_unknown_amount vc symbols counter)
  in
  Vc.emit_assumes vc
    (Loops.lift_bound_assumptions idx_var ~in_bounds
       ~nonempty:(Logic.less (Logic.int 0) total_count)
       (Vc.collect_assumptions iter_vc));
  let result_term =
    match quantifier with
    | Language.Quantifier.Forall ->
        Logic.forall ([ (idx_var, Logic.Int) ], Logic.( ==> ) in_bounds holds)
    | Exists -> Logic.Exists ([ (idx_var, Logic.Int) ], Logic.( &&& ) in_bounds holds)
  in
  Places.continue_with (Store.bind after_count decides_key decides_ty result_term)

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
        fun builder read_store ->
          let arg : Store.passed_arg =
            {
              position = 0;
              mode = Read;
              place = None;
              type_ = cursor_ty;
              declared_type = cursor_ty;
              term = Places.read_place builder ctx read_store cursor;
            }
          in
          snd
            (Calls.apply builder
               { ctx with is_ghost = true; charges = None }
               read_store ~origin:next_origin ~result_type:visited_ty
               ~declared_result_type:visited_ty model_callee [ arg ]))
      (Encoding.find_impl env model_trait cursor_ty)

let split_at_lend lent statements =
  let rec scan prefix = function
    | [] -> (List.rev prefix, [])
    | ({ kind = Basic (Lend { part; _ }); _ } as stmt : Mir.statement) :: rest when part = lent ->
        (List.rev (stmt :: prefix), rest)
    | stmt :: rest -> scan (stmt :: prefix) rest
  in
  scan [] statements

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
      let invariants, decreases = Loops.extract_clauses vc ctx loop in
      let allows_forever = Loops.allows_run_forever ctx in
      let visited_elem_ty =
        match elements with
        | Some { element = Lent_by_call local; _ } ->
            Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_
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
              (fun (_, (resolved : Mir.place)) ->
                match resolved.root with
                | Local local ->
                    Some
                      ( Locals.make_key ctx.infos local,
                        Places.extract_field_prefix resolved.projections )
                | Constant _ | Literal _ -> None)
              (Places.resolve_aliases ctx store cursor)
        | Range _ -> []
      in
      let modified_parts =
        ((part_key, []) :: extra_modified)
        @ Places.collect_modified_parts ctx store [ bindings; body ]
      in
      let head_visited = Logic.Symbol (Symbols.fresh symbols "visited.head" visited_sort) in
      let head_len = Logic.Symbol (Symbols.fresh symbols "visited.index" Logic.Int) in
      let head_len_fact = Logic.equal (seq_len head_visited) head_len in
      let step_visited_vc ~next_visited = function
        | Some item ->
            Vc.assume_all
              (Sequences.make_append_axioms symbols visited_elem_ty head_visited next_visited item)
        | None -> Vc.assume (Logic.equal (seq_len next_visited) (Logic.add head_len (Logic.int 1)))
      in
      let make_back_edge ~preserved ?(extra_check = fun _ _ -> ()) ~appended_item
          ~advance_for_invariants ~advance_for_decreases measure inner next_store =
        let next_visited = Logic.Symbol (Symbols.fresh symbols "visited.next" visited_sort) in
        let next_store = Store.with_visited next_store (Some next_visited) in
        Vc.emit_block inner (step_visited_vc ~next_visited appended_item);
        Loops.assert_invariants inner ctx
          (advance_for_invariants next_store)
          After_iteration invariants;
        Places.assert_preserved_invariants inner ctx loop_location next_store preserved;
        extra_check inner next_store;
        Loops.check_termination_step inner ~lower_statements ctx ~loop_location ~allows_forever
          ~advance_for_decreases measure next_store
      in
      let restore_visited target_store = Store.with_visited target_store store.visited in
      let next_visited_for_cost =
        Logic.Symbol (Symbols.fresh symbols "visited.step" visited_sort)
      in
      match iteration with
      | Range { start; stop; inclusive } ->
          let bounds_vc, (after_count, _, stop_term, total_count, part_at) =
            Vc.build (fun builder ->
                read_range_bounds ~lower_block builder ctx store ~part_ty ~elements ~start ~stop
                  ~inclusive)
          in
          let element_prefix, loop_body_stmts =
            match elements with
            | Some { element = Lent_by_call lent; _ } ->
                let prefix, rest = split_at_lend lent body.statements in
                (bindings.statements @ prefix, rest)
            | _ -> (bindings.statements, body.statements)
          in
          let bind_index base_store idx =
            let part_term = part_at idx in
            let bound =
              Store.note_valid (Store.bind base_store part_key part_ty part_term) part_ty part_term
            in
            if elements <> None then bound
            else
              Option.value
                (snd
                   (Vc.build (fun builder -> lower_statements builder ctx bound bindings.statements)))
                  .Places.fallthrough
                ~default:bound
          in
          let collection_is_modified =
            match elements with
            | Some { collection; _ } ->
                let roots = List.map fst modified_parts in
                List.exists
                  (fun (_, (resolved : Mir.place)) ->
                    match resolved.root with
                    | Local local -> List.mem (Locals.make_key ctx.infos local) roots
                    | _ -> false)
                  (Places.resolve_aliases ctx store collection)
            | None -> false
          in
          let build_range_prefix_facts builder head_store =
            match elements with
            | None ->
                [
                  Loops.make_prefix_equal_axiom "range.visited" ~trigger:head_visited
                    visited_elem_ty head_visited head_len part_at;
                ]
            | Some { collection; element; _ } -> (
                try
                  let col_ty =
                    Encoding.compute_place_type env ctx.substitution ctx.infos collection
                  in
                  let _, col_term =
                    Vc.build (fun cb -> Places.read_place cb ctx head_store collection)
                  in
                  match Sequences.model_of env col_ty col_term with
                  | Some (elem, model) ->
                      [
                        Loops.make_prefix_equal_axiom "range.visited" ~trigger:head_visited elem
                          head_visited head_len (Sequences.make_at elem model);
                        Sequence_theory.make_extensionality symbols elem head_visited model;
                      ]
                  | None ->
                      let lent_facts =
                        match element with
                        | Lent_by_call lent when ctx.infos.(lent).kind <> Lent Mut ->
                            let pos_var = Symbols.fresh_name symbols "range.pos" in
                            let pos = Logic.Symbol pos_var in
                            let pos_in_bounds =
                              Logic.(less_equal (int 0) pos &&& less pos head_len)
                            in
                            let pos_part = part_at pos in
                            let pos_store =
                              Store.note_valid
                                (Store.bind head_store part_key part_ty pos_part)
                                part_ty pos_part
                            in
                            let ghost_ctx =
                              {
                                ctx with
                                is_ghost = true;
                                charges = None;
                                bound_vars = pos_var :: ctx.bound_vars;
                              }
                            in
                            let lent_vc, lent_term_opt =
                              Vc.build (fun lb ->
                                  Option.bind
                                    (lower_statements lb ghost_ctx pos_store element_prefix
                                      : Places.outcome)
                                      .fallthrough (fun after ->
                                      Locals.find_opt (Locals.make_key ctx.infos lent) after.locals))
                            in
                            List.iter
                              (function Vc.Note note -> Vc.emit_note builder note | _ -> ())
                              lent_vc;
                            let lifted =
                              Loops.lift_bound_assumptions pos_var ~in_bounds:pos_in_bounds
                                ~nonempty:(Logic.less (Logic.int 0) head_len)
                                (Vc.collect_assumptions lent_vc)
                            in
                            Option.fold ~none:lifted
                              ~some:(fun lent_term ->
                                Logic.forall
                                  ~trigger:[ Sequences.make_at visited_elem_ty head_visited pos ]
                                  ( [ (pos_var, Logic.Int) ],
                                    Logic.( ==> ) pos_in_bounds
                                      (Logic.equal
                                         (Sequences.make_at visited_elem_ty head_visited pos)
                                         lent_term) )
                                :: lifted)
                              lent_term_opt
                        | _ -> []
                      in
                      let ext_facts =
                        match
                          Sequence_theory.find_model_function env symbols col_ty ~model:visited_ty
                        with
                        | Some model_fn ->
                            [
                              Sequence_theory.make_extensionality symbols visited_elem_ty
                                head_visited (model_fn col_term);
                            ]
                        | None -> []
                      in
                      lent_facts @ ext_facts
                with Env.Unsupported _ -> [])
          in
          let started =
            Loops.start_loop ctx ~cost_store:after_count
              ~entry_store:
                (bind_index (Store.with_visited after_count (Some empty_visited)) (Logic.int 0))
              ~loop ~invariants ~modified_parts ~extra_before_vc:(bounds_vc @ entry_visited_vc)
              ~prepare_head:(fun builder havoced loop_costs ->
                let head_store = Store.with_visited havoced (Some head_visited) in
                let col_facts = build_range_prefix_facts builder head_store in
                let head_count_assumes =
                  match elements with
                  | Some { count; _ } when collection_is_modified -> (
                      let count_vc, count_out =
                        Vc.build (fun cb -> lower_block cb ctx head_store count)
                      in
                      match count_out.Places.value with
                      | Some (_, head_stop) ->
                          Vc.collect_assumptions count_vc @ [ Logic.equal head_stop stop_term ]
                      | None -> [])
                  | _ -> []
                in
                Vc.emit_assumes builder
                  ([
                     head_len_fact;
                     Logic.(less_equal (int 0) head_len &&& less_equal head_len total_count);
                   ]
                  @ col_facts @ head_count_assumes);
                ( head_store,
                  bind_index head_store head_len,
                  Option.map (fun _ -> head_len) loop_costs,
                  [],
                  () ))
          in
          let current_part = part_at head_len and has_more = Logic.less head_len total_count in
          let iter_store =
            Charges.spend_step
              (Store.note_valid
                 (Store.bind started.head_store part_key part_ty current_part)
                 part_ty current_part)
          in
          let advance_for_invariants target_store =
            bind_index target_store (Logic.add head_len (Logic.int 1))
          in
          let advance_for_decreases target_store =
            ( Logic.less (Logic.add head_len (Logic.int 1)) total_count,
              advance_for_invariants target_store )
          in
          let count_unchanged_check inner next_store =
            match elements with
            | Some { count; _ } when collection_is_modified ->
                Option.iter
                  (fun (_, after_stop) ->
                    Vc.emit_assert inner
                      (Vc.make_check loop_location Element_count_changes
                         (Logic.equal after_stop stop_term)))
                  (lower_block inner ctx next_store count).Places.value
            | _ -> ()
          in
          let body_vc, body_out, continue_exits, prepared_opt, back_edge_vc =
            Loops.run_iteration_body ~lower_statements ctx iter_store ~prefix_vc:[]
              ~bindings:element_prefix
              ~prepare:(fun after_bind ->
                let appended_item =
                  match elements with
                  | Some { element = Lent_by_call local; _ } ->
                      Locals.find_opt (Locals.make_key ctx.infos local) after_bind.locals
                  | Some { element = Sequence_element { place; _ }; _ } ->
                      Some
                        (snd
                           (Vc.build (fun builder -> Places.read_place builder ctx after_bind place)))
                  | None -> Some current_part
                in
                let measure_vc, measure =
                  Vc.build (fun builder ->
                      match decreases with
                      | Some formulas ->
                          Loops.Explicit
                            (formulas, Loops.eval_measures builder ctx after_bind formulas)
                      | None -> Terminating)
                in
                ( (appended_item, measure_vc),
                  make_back_edge ~preserved:started.preserved ~extra_check:count_unchanged_check
                    ~appended_item ~advance_for_invariants ~advance_for_decreases measure ))
              loop_body_stmts
          in
          let appended_item, measure_vc = Option.value prepared_opt ~default:(None, []) in
          let step_cost_vc =
            if started.loop_costs_opt = None then []
            else step_visited_vc ~next_visited:next_visited_for_cost appended_item
          in
          let loop_facts =
            Vc.collect_assumptions (started.before_head_defs_vc @ started.after_head_defs_vc)
          in
          Loops.finish_loop vc ctx ~loop started ~extra_after_head_vc:[]
            ~iteration_bounds:[ total_count ]
            ~leave_mode:(Counted { total_count; head_count = head_len; loop_facts })
            ~has_more
            ~iter_prefix_vc:(Vc.assume (Encoding.make_in_range part_ty current_part) @ measure_vc)
            ~body_vc ~body_out ~continue_exits ~step_cost_vc ~back_edge_vc ~failed_vc:[]
            ~normal_exit:(Some (Logic.not_ has_more, started.head_store))
            ~advance_for_cost:(fun target_store ->
              advance_for_invariants (Store.with_visited target_store (Some next_visited_for_cost)))
            ~restore_visited
      | Pull { cursor; next; next_origin } ->
          let cursor_ty = Encoding.compute_place_type env ctx.substitution ctx.infos cursor in
          let option_ty =
            Types.Named { path = Well_known.make_path Option; arguments = [ Types.Type part_ty ] }
          in
          let init_model_vc, init_model_opt =
            match make_cursor_model_reader ctx ~cursor ~cursor_ty ~visited_ty ~next_origin loop with
            | None -> ([], None)
            | Some read_model ->
                let init_vc, init_model = Vc.build (fun builder -> read_model builder store) in
                (init_vc, Some (read_model, init_model))
          in
          let next_callee =
            Callee.resolve env ctx.substitution next.target ~lends:None ~uses:next.uses
          in
          let holds_parts =
            if states_only_amortized next_callee then modified_parts
            else Places.collect_modified_parts ctx store [ bindings; body ]
          in
          let started =
            Loops.start_loop ctx ~cost_store:store
              ~entry_store:(Store.with_visited store (Some empty_visited))
              ~loop ~invariants ~modified_parts ~holds_parts
              ~extra_before_vc:(init_model_vc @ entry_visited_vc)
              ~prepare_head:(fun builder havoced loop_costs ->
                let head_store = Store.with_visited havoced (Some head_visited) in
                Vc.emit_assumes builder [ head_len_fact; Logic.less_equal (Logic.int 0) head_len ];
                let head_model_vc, head_model_info =
                  match init_model_opt with
                  | None -> ([], None)
                  | Some (read_model, init_model) ->
                      let hvc, head_model = Vc.build (fun hb -> read_model hb head_store) in
                      let init_len = seq_len init_model and head_m_len = seq_len head_model in
                      ( hvc
                        @ Vc.assume_all
                            [
                              Logic.(less_equal (int 0) head_len &&& less_equal head_len init_len);
                              Logic.equal (Logic.add head_len head_m_len) init_len;
                              Loops.make_prefix_equal_axiom "cursor.visited" ~trigger:head_visited
                                visited_elem_ty head_visited head_len
                                (Sequences.make_at visited_elem_ty init_model);
                              Loops.make_prefix_equal_axiom "cursor.remaining" ~trigger:head_model
                                visited_elem_ty head_model head_m_len (fun pos ->
                                  Sequences.make_at visited_elem_ty init_model
                                    (Logic.add head_len pos));
                              Sequence_theory.make_extensionality symbols visited_elem_ty
                                head_visited init_model;
                            ],
                        Some (read_model, init_model, head_model) )
                in
                ( head_store,
                  head_store,
                  Option.map (fun _ -> head_len) loop_costs,
                  head_model_vc,
                  head_model_info ))
          in
          let pre_next_measure_vc, pre_next_measure =
            Vc.build (fun builder ->
                match decreases with
                | Some formulas ->
                    Loops.Explicit
                      (formulas, Loops.eval_measures builder ctx started.head_store formulas)
                | None when Types.may_use (Built_in Run_forever) next_callee.uses -> Unmeasured
                | None -> Terminating)
          in
          let iter_bound_vc, iteration_bounds =
            Vc.build (fun builder ->
                Loops.compute_measure_bounds builder ~lower_statements ctx ~entry_store:store
                  ~iterations:started.iterations pre_next_measure)
          in
          let next_vc, (after_next, option_term) =
            Vc.build (fun builder ->
                let cursor_term = Places.read_place builder ctx started.head_store cursor in
                let arg : Store.passed_arg =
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
                  (fun term ->
                    match
                      Termination.check_call term ~origin:next_origin next_callee
                        [ (0, cursor_term) ]
                    with
                    | [] ->
                        Vc.emit_block builder
                          (Termination.check_call term ~origin:loop.origin next_callee
                             [ (0, cursor_term) ])
                    | term_vc -> Vc.emit_block builder term_vc)
                  ctx.termination;
                Calls.apply builder ctx started.head_store ~origin:next_origin
                  ~result_type:option_ty ~declared_result_type:option_ty next_callee [ arg ])
          in
          let has_more =
            Logic.Is (Encoding.make_constructor_symbol option_ty (Some "Some"), option_term)
          in
          let some_field =
            match
              Option.bind (Encoding.find_constructors env option_ty) (List.assoc_opt (Some "Some"))
            with
            | Some ((field, _) :: _) -> field
            | _ -> "value"
          in
          let pulled_part =
            Encoding.select_field env option_ty (Some "Some") some_field option_term
          in
          let after_next_model_vc =
            match started.extra with
            | None -> []
            | Some (read_model, init_model, head_model) ->
                Vc.build_block (fun builder ->
                    let head_m_len = seq_len head_model in
                    let after_model = read_model builder after_next in
                    let after_m_len = seq_len after_model in
                    let tail_matches =
                      Loops.make_prefix_equal_axiom "cursor.order" ~trigger:after_model
                        visited_elem_ty after_model after_m_len (fun idx ->
                          Sequences.make_at visited_elem_ty head_model (Logic.add idx (Logic.int 1)))
                    in
                    let order_holds =
                      Logic.(
                        has_more
                        ==> (less (int 0) head_m_len
                            &&& equal pulled_part
                                  (Sequences.make_at visited_elem_ty head_model (int 0))
                            &&& equal (add after_m_len (int 1)) head_m_len
                            &&& tail_matches)
                        &&& (not_ has_more ==> equal head_m_len (int 0)))
                    in
                    Vc.emit_assert builder
                      (Vc.make_check loop_location Visited_out_of_order order_holds);
                    Vc.emit_assume builder
                      (Loops.make_prefix_equal_axiom "cursor.done" ~guard:(Logic.not_ has_more)
                         ~trigger:init_model visited_elem_ty head_visited (seq_len init_model)
                         (Sequences.make_at visited_elem_ty init_model)))
          in
          let pulled_valid_vc =
            Vc.assume (Encoding.make_in_range part_ty pulled_part)
            @ Vc.assume (Validity_theory.make_valid_term env part_ty pulled_part)
          in
          let iter_store =
            Charges.spend_step
              (Store.note_valid
                 (Store.bind after_next part_key part_ty pulled_part)
                 part_ty pulled_part)
          in
          let body_vc, body_out, continue_exits, _, back_edge_vc =
            Loops.run_iteration_body ~lower_statements ctx iter_store ~prefix_vc:pulled_valid_vc
              ~bindings:bindings.statements
              ~prepare:(fun _ ->
                ( (),
                  make_back_edge ~preserved:started.preserved ~appended_item:(Some pulled_part)
                    ~advance_for_invariants:Fun.id
                    ~advance_for_decreases:(fun target_store -> (Logic.Boolean true, target_store))
                    pre_next_measure ))
              body.statements
          in
          let step_cost_vc =
            if started.loop_costs_opt = None then []
            else step_visited_vc ~next_visited:next_visited_for_cost (Some pulled_part)
          in
          Loops.finish_loop vc ctx ~loop started
            ~extra_after_head_vc:
              (iter_bound_vc @ pre_next_measure_vc @ next_vc @ after_next_model_vc)
            ~iteration_bounds ~leave_mode:Uncounted ~has_more ~iter_prefix_vc:[] ~body_vc ~body_out
            ~continue_exits ~step_cost_vc ~back_edge_vc ~failed_vc:[]
            ~normal_exit:(Some (Logic.not_ has_more, after_next))
            ~advance_for_cost:(fun target_store ->
              Store.with_visited target_store (Some next_visited_for_cost))
            ~restore_visited)
