let is_test (env : Env.t) = match env.current with Path.Test _ -> true | _ -> false

let close_check_under_binder binder sort guard (check : Check.t) =
  { check with goal = Logic.forall ([ (binder, sort) ], Logic.( ==> ) guard check.goal) }

let rec is_trigger_arg binder = function
  | Logic.Symbol _ | Integer _ | Boolean _ | Bits _ -> true
  | Apply ((Can_call _ | Valid _ | Rank _), _) -> false
  | Apply (_, args) -> List.for_all (is_trigger_arg binder) args
  | (Operation _ | Is _ | Forall _ | Exists _) as term ->
      (not (Logic.mentions [ binder ] term)) && Logic.is_matchable term

let has_binder_application binder term =
  Logic.exists_subterm
    (function
      | Logic.Apply ((Can_call _ | Valid _ | Rank _), _) -> false
      | Logic.Apply (_, args) as app ->
          List.exists (Logic.mentions [ binder ]) args && is_trigger_arg binder app
      | _ -> false)
    term

let lift_quantified_assumptions binder sort domain match_term match_assumes body_assumes =
  let guard = Logic.( &&& ) domain match_term in
  let lift cond assumption =
    if not (Logic.mentions [ binder ] assumption) then
      match assumption with
      | Logic.Forall _ -> Some assumption
      | _ when cond = Logic.Boolean true && assumption <> Logic.Boolean false -> Some assumption
      | _ -> None
    else
      match assumption with
      | Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) ->
          let fn_term = Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args) in
          if is_trigger_arg binder fn_term then
            Some
              (Logic.forall ~trigger:[ fn_term ]
                 ([ (binder, sort) ], Logic.( ==> ) cond assumption))
          else None
      | Logic.Operation (Implies, [ _; conclusion ]) when not (Logic.mentions [ binder ] conclusion)
        ->
          None
      | _ when has_binder_application binder assumption ->
          Some (Logic.forall ([ (binder, sort) ], Logic.( ==> ) cond assumption))
      | _ -> None
  in
  List.filter_map (lift domain) match_assumes @ List.filter_map (lift guard) body_assumes

let havoc_places (state : State.t) places =
  let env = state.env and symbols = State.symbols state in
  List.fold_left
    (fun current place ->
      let ty = Encoding.compute_place_type env state.substitution state.infos place in
      let fresh = Symbols.fresh symbols "provided.mut" (Encoding.sort_of ty) in
      State.assume current (Validity_theory.make_valid_term env ty fresh);
      State.note_valid (Places.write_place current place fresh) ty fresh)
    state places

let havoc_provided_mut (state : State.t) = havoc_places state state.provided_mut

let list_outcome_states (out : State.outcome) =
  out.exits.breaks @ out.exits.continues
  @ List.map (fun (ret : State.return_exit) -> ret.state) out.exits.returns
  @ List.map (fun (yld : State.yield_exit) -> yld.state) out.exits.yields
  @ List.map (fun (cnl : State.cancel_exit) -> cnl.state) out.exits.cancels

let bind_or_write (state : State.t) target ty term =
  match (target, State.is_spec state) with
  | { Mir.root = Local local; projections = [] }, true ->
      State.bind state (Locals.make_key state.infos local) ty term
  | _ -> Places.write_place state target term

let emit_bit_vector_check (state : State.t) ~location ~origin ?(holds_when = []) ?(assumed = [])
    ~named eval_isolated =
  let env = state.env and symbols = State.symbols state in
  if not (is_test env) then
    let iso_sink =
      Obligations.create_collector ~assume_asserts:false env symbols (Obligations.axioms state.sink)
    in
    let iso_base =
      State.create ~sink:iso_sink ~hooks:state.hooks ~lambda_costs:state.lambda_costs
        ~source:state.source ~substitution:state.substitution ~infos:state.infos
        ~lambdas:state.lambdas ~is_ghost:true ()
    in
    let iso_state, range_facts =
      List.fold_left
        (fun (current, facts) (local, declared_ty) ->
          let ty = Encoding.substitute_type env state.substitution declared_ty in
          let sym = Symbols.fresh symbols "asserted" (Encoding.sort_of ty) in
          let bound = State.bind current (Locals.Core_local local) ty sym in
          ({ bound with old_locals = bound.locals }, Encoding.make_in_range ty sym :: facts))
        (iso_base, []) named
    in
    let iso_goal = eval_isolated iso_state in
    let iso_facts = List.rev range_facts @ Obligations.collected_assumptions iso_sink in
    let cited =
      if not (Env.is_home env state.source) then Some (state.source.key, origin) else None
    in
    State.assert_ state
      (Check.make ?cited ~assumed ~is_bit_vector:true ~isolated:iso_facts ~holds_when location
         (Bit_vector_assertion_may_fail { clause = Env.quote state.source origin })
         iso_goal)

let rec lower_statements (state : State.t) (stmts : Mir.statement list) : State.outcome =
  match stmts with
  | [] -> State.continue_with state
  | stmt :: rest -> (
      let out = lower_statement state stmt in
      match out.fallthrough with
      | None -> out
      | Some next_state ->
          let rest_out = lower_statements next_state rest in
          {
            fallthrough = rest_out.fallthrough;
            exits = State.append_exits out.exits rest_out.exits;
          })

and lower_block (state : State.t) (block : Mir.block) : State.block_outcome =
  let out = lower_statements state block.statements in
  let value =
    Option.map
      (fun next_state ->
        let term =
          match block.value with
          | Some op -> Places.read_operand next_state op
          | None -> Logic.Apply (Logic.Symbol.Unit, [])
        in
        (next_state, term))
      out.fallthrough
  in
  { value; exits = out.exits }

and merge_two_arms ~(outer : State.t) ~condition
    ((entered_then : State.t), (then_out : State.block_outcome))
    ((entered_else : State.t), (else_out : State.block_outcome)) : State.block_outcome =
  let exits = State.append_exits then_out.exits else_out.exits in
  let value =
    match (then_out.value, else_out.value) with
    | Some (left_state, left_val), Some (right_state, right_val) ->
        let merged_condition =
          if
            left_state.condition == entered_then.condition
            && right_state.condition == entered_else.condition
          then Some outer.condition
          else None
        in
        let merged_state = State.merge ?merged_condition ~condition left_state right_state in
        Some
          ( merged_state,
            if left_val = right_val then left_val else Logic.ite condition left_val right_val )
    | Some (left_state, left_val), None -> Some (left_state, left_val)
    | None, Some (right_state, right_val) -> Some (right_state, right_val)
    | None, None -> None
  in
  { value; exits }

and lower_choice (state : State.t) (choice : Mir.choice) : State.block_outcome =
  let bind_block current_state block next =
    let out = lower_block current_state block in
    match out.value with
    | None -> { State.empty_block_outcome with exits = out.exits }
    | Some (after, term) ->
        let next_out : State.block_outcome = next after term in
        { State.value = next_out.value; exits = State.append_exits out.exits next_out.exits }
  in
  match choice with
  | Conditional { condition; then_; else_ } ->
      bind_block state condition (fun after_cond cond_term ->
          let entered_then = State.restrict after_cond cond_term
          and entered_else = State.restrict after_cond (Logic.not_ cond_term) in
          let then_out = lower_block entered_then then_
          and else_out = lower_block entered_else else_ in
          merge_two_arms ~outer:after_cond ~condition:cond_term (entered_then, then_out)
            (entered_else, else_out))
  | Connective { connective; left; right } ->
      bind_block state left (fun after_left left_term ->
          let short_guard = if connective = Or then left_term else Logic.not_ left_term in
          let right_guard = if connective = Or then Logic.not_ left_term else left_term in
          let short_state = State.restrict after_left short_guard
          and right_entered = State.restrict after_left right_guard in
          let short_out =
            {
              State.empty_block_outcome with
              value = Some (short_state, Logic.Boolean (connective <> And));
            }
          in
          let right_out = lower_block right_entered right in
          let merged =
            match connective with
            | And | Implies ->
                merge_two_arms ~outer:after_left ~condition:left_term (right_entered, right_out)
                  (short_state, short_out)
            | Or ->
                merge_two_arms ~outer:after_left ~condition:left_term (short_state, short_out)
                  (right_entered, right_out)
          in
          let value =
            match (merged.value, right_out.value) with
            | Some (after_state, _), Some (_, right_term) ->
                let combined =
                  match connective with
                  | And -> Logic.( &&& ) left_term right_term
                  | Or -> Logic.( ||| ) left_term right_term
                  | Implies -> Logic.( ==> ) left_term right_term
                in
                Some (after_state, combined)
            | other, _ -> other
          in
          { merged with value })
  | Cases cases ->
      let rec lower_cases current_state = function
        | [] ->
            State.assume current_state (Logic.Boolean false);
            State.empty_block_outcome
        | [ { Mir.tests; guard = None; value } ] ->
            bind_block current_state tests (fun after_test test_term ->
                State.assume after_test test_term;
                let entered = State.restrict after_test test_term in
                let out = lower_block entered value in
                let value =
                  Option.map
                    (fun (after, term) ->
                      ( (if after.State.condition == entered.condition then
                           { after with condition = after_test.condition }
                         else after),
                        term ))
                    out.value
                in
                { out with value })
        | { Mir.tests; guard; value } :: rest ->
            bind_block current_state tests (fun after_test test_term ->
                let matched_state = State.restrict after_test test_term in
                let unmatched_state = State.restrict after_test (Logic.not_ test_term) in
                let matched_out =
                  match guard with
                  | None -> lower_block matched_state value
                  | Some guard_block ->
                      bind_block matched_state guard_block (fun after_guard guard_term ->
                          let val_entered = State.restrict after_guard guard_term
                          and fall_entered = State.restrict after_guard (Logic.not_ guard_term) in
                          let val_out = lower_block val_entered value
                          and fall_out = lower_cases fall_entered rest in
                          merge_two_arms ~outer:after_guard ~condition:guard_term
                            (val_entered, val_out) (fall_entered, fall_out))
                and unmatched_out = lower_cases unmatched_state rest in
                merge_two_arms ~outer:after_test ~condition:test_term (matched_state, matched_out)
                  (unmatched_state, unmatched_out))
      in
      lower_cases state cases

and eval_spec_block (state : State.t) ~expected_sort (block : Mir.block) =
  let assumes, checks, out =
    State.collect state ~assume_asserts:false (fun local_state ->
        lower_block (State.with_spec_sort local_state expected_sort) block)
  in
  let after, term =
    match out.value with
    | Some (after_state, term) -> (after_state, term)
    | None -> (state, Symbols.fresh (State.symbols state) "spec.none" expected_sort)
  in
  (after, term, assumes, checks)

and eval_quantifier (state : State.t) ~quantifier ~param_local ~domain ~prefix_assumes
    ~prefix_checks ~run_match ~run_body =
  let env = state.env and symbols = State.symbols state in
  let spec = Option.value state.spec ~default:(State.empty_spec_mode Logic.Bool) in
  let param_ty = Encoding.substitute_type env state.substitution state.infos.(param_local).type_ in
  let sort = Encoding.sort_of param_ty in
  let binder_label =
    if (not spec.in_axiom) && Env.is_home env state.source then "written.quant" else "axiom.quant"
  in
  let binder = Symbols.fresh_name symbols binder_label in
  let binder_term = Logic.Symbol binder in
  let domain_term = domain param_ty binder_term in
  let inner_state =
    State.bind
      {
        state with
        condition = Logic.Boolean true;
        spec = Some { spec with binders = (binder, sort, domain_term) :: spec.binders };
      }
      (Locals.make_key state.infos param_local)
      param_ty binder_term
  in
  let (match_term, match_assumes, match_checks), (body_term_inner, body_assumes, body_checks) =
    Symbols.with_binders symbols
      [ (binder, sort) ]
      (fun () ->
        let after_match, match_term, match_assumes, match_checks = run_match inner_state in
        let body_res = run_body { after_match with State.condition = Logic.Boolean true } in
        ((match_term, match_assumes, match_checks), body_res))
  in
  let body_term =
    match quantifier with
    | Language.Quantifier.Forall ->
        Logic.( ==> ) (Logic.( &&& ) domain_term match_term) body_term_inner
    | Exists -> Logic.( &&& ) (Logic.( &&& ) domain_term match_term) body_term_inner
  in
  let formula =
    match quantifier with
    | Forall -> Logic.forall ([ (binder, sort) ], body_term)
    | Exists -> Logic.Exists ([ (binder, sort) ], body_term)
  in
  let scoped_facts =
    List.filter
      (fun fact -> Logic.mentions [ binder ] fact)
      (match_assumes @ List.map (fun fact -> Logic.( ==> ) match_term fact) body_assumes)
  in
  if scoped_facts <> [] then State.note state (Check.Quantifier_facts (formula, scoped_facts));
  let closed_checks =
    prefix_checks
    @ List.map
        (close_check_under_binder binder sort
           (Logic.conjunction (prefix_assumes @ [ domain_term ])))
        match_checks
    @ List.map
        (close_check_under_binder binder sort
           (Logic.conjunction (prefix_assumes @ (domain_term :: match_term :: match_assumes))))
        body_checks
  in
  if closed_checks <> [] then
    State.scoped state (fun scoped_state -> State.asserts scoped_state closed_checks);
  State.assumes state
    (prefix_assumes
    @ lift_quantified_assumptions binder sort domain_term match_term match_assumes body_assumes);
  formula

and lower_quantified_assign (state : State.t) ~target_local ~quantifier ~range ~parameter ~matches
    ~body =
  let env = state.env in
  let domain param_ty binder_term =
    match range with
    | Mir.Over_type ty ->
        let sub_ty = Encoding.substitute_type env state.substitution ty in
        Logic.( &&& )
          (Encoding.make_in_range sub_ty binder_term)
          (Validity_theory.make_valid_term env sub_ty binder_term)
    | Mir.Over_range { start; stop; inclusive } ->
        Encoding.make_in_values param_ty binder_term ~low:(Places.read_operand state start)
          ~high:(Places.read_operand state stop) ~inclusive
  in
  let formula =
    eval_quantifier state ~quantifier ~param_local:parameter ~domain ~prefix_assumes:[]
      ~prefix_checks:[]
      ~run_match:(fun inner_state -> eval_spec_block inner_state ~expected_sort:Logic.Bool matches)
      ~run_body:(fun after_match ->
        let _, term, assumes, checks = eval_spec_block after_match ~expected_sort:Logic.Bool body in
        (term, assumes, checks))
  in
  State.continue_with
    (State.bind state (Locals.make_key state.infos target_local) Types.bool formula)

and lower_spec_for_quantifier (state : State.t) ~quantifier ~decides ~start ~stop ~inclusive ~part
    ~elements ~(bindings : Mir.block) ~(body : Mir.block) =
  let start_term = Places.read_operand state start in
  let stop_term, prefix_assumes, prefix_checks =
    match elements with
    | Some { Mir.count; _ } ->
        let _, term, assumes, checks =
          eval_spec_block
            { state with condition = Logic.Boolean true }
            ~expected_sort:Logic.Int count
        in
        (term, assumes, checks)
    | None -> (Places.read_operand state stop, [], [])
  in
  let decides_key = Locals.make_key state.infos decides in
  let formula =
    eval_quantifier state ~quantifier ~param_local:part
      ~domain:(fun part_ty binder_term ->
        Encoding.make_in_values part_ty binder_term ~low:start_term ~high:stop_term ~inclusive)
      ~prefix_assumes ~prefix_checks
      ~run_match:(fun inner_state ->
        let assumes, checks, bind_out =
          State.collect inner_state ~assume_asserts:false (fun local_state ->
              lower_statements local_state bindings.statements)
        in
        (Option.value bind_out.fallthrough ~default:inner_state, Logic.Boolean true, assumes, checks))
      ~run_body:(fun after_bind ->
        let assumes, checks, body_out =
          State.collect after_bind ~assume_asserts:false (fun local_state ->
              lower_statements local_state body.statements)
        in
        let holds =
          match body_out.fallthrough with
          | Some after_body ->
              Option.value
                (Locals.find_opt decides_key after_body.locals)
                ~default:(Logic.Boolean (quantifier = Forall))
          | None -> Symbols.fresh (State.symbols state) "diverged" Logic.Bool
        in
        (holds, assumes, checks))
  in
  State.continue_with (State.bind state decides_key Types.bool formula)

and lower_ghost_assert (state : State.t) ~location ~(condition : Mir.formula) ~by_bit_vector =
  let in_axiom = State.is_in_axiom state in
  let eval_state = State.in_spec ~holds_when:condition.holds_when state in
  let term = eval_formula eval_state ~emit_checks:(not in_axiom) ~in_axiom condition in
  if not in_axiom then
    if by_bit_vector then
      let named =
        List.filter_map
          (fun parameter ->
            match condition.locals.(parameter) with
            | { kind = Source { local; _ }; type_; _ } -> Some (local, type_)
            | { kind = Temporary | Lent _; _ } -> None)
          condition.parameters
      in
      emit_bit_vector_check state ~location ~origin:condition.origin
        ~holds_when:condition.holds_when ~assumed:[ term ] ~named (fun iso_state ->
          eval_formula
            (State.in_spec ~holds_when:condition.holds_when iso_state)
            ~emit_checks:false condition)
    else if not (is_test state.env) then
      State.assert_ state
        (Check.make ~holds_when:condition.holds_when location
           (Assertion_may_fail { clause = Env.quote state.source condition.origin })
           term);
  State.continue_with state

and lower_assert_by_bit_vector (state : State.t) ~location ~origin ~names ~condition ~code =
  let out = lower_block state code in
  let named =
    List.filter_map
      (fun local ->
        match state.infos.(local) with
        | { kind = Source { local; _ }; type_; _ } -> Some (local, type_)
        | { kind = Temporary | Lent _; _ } -> None)
      names
  in
  Option.iter
    (fun (after_state, _) ->
      let cond = Places.read_operand after_state condition in
      emit_bit_vector_check after_state ~location ~origin ~assumed:[ cond ] ~named (fun iso_state ->
          let iso_state =
            State.enter_pure
              {
                iso_state with
                is_ghost = true;
                charges = None;
                termination = None;
                provided_mut = [];
              }
          in
          match (lower_block iso_state code).value with
          | Some (iso_after, _) -> Places.read_operand iso_after condition
          | None -> Symbols.fresh (State.symbols state) "diverged" Logic.Bool))
    out.value;
  { State.fallthrough = Option.map fst out.value; exits = out.exits }

and lower_proof (state : State.t) (mir : Mir.t) =
  let proof_state = State.enter_ghost_block state ~infos:mir.body.locals ~lambdas:mir.lambdas in
  let saw_hole, out =
    Obligations.with_hole_check state.sink (fun () ->
        lower_statements proof_state mir.body.code.statements)
  in
  let has_exit = Option.is_some out.fallthrough || out.exits.returns <> [] in
  if saw_hole && not has_exit then (
    State.assume state (Logic.Boolean false);
    State.terminated)
  else State.continue_with state

and lower_evaluated_assert (state : State.t) ~location ~origin (code : Mir.t) =
  let env = state.env and symbols = State.symbols state in
  let eval_sym =
    Logic.Symbol.Evaluated
      (Assertion { definition = state.source.key.path; condition = Source.locate_origin origin })
  in
  Symbols.declare symbols (Logic.Constant (eval_sym, Logic.Bool));
  let ghost_state =
    State.enter_ghost_block ?termination:state.termination state ~infos:code.body.locals
      ~lambdas:code.lambdas
  in
  let out = lower_statements ghost_state code.body.code.statements in
  let holds =
    Option.value (State.merge_return_values out.exits.returns) ~default:(Logic.Symbol eval_sym)
  in
  State.assume state (Logic.equal (Logic.Symbol eval_sym) holds);
  let obligation : Catalog.Prover.obligation =
    match origin with
    | Written _ -> Assertion_may_fail { clause = Env.quote state.source origin }
    | Desugared _ ->
        Desugared_assertion_may_fail
          {
            call =
              {
                at = location;
                callee =
                  List.find_map
                    (fun (stmt : Mir.statement) ->
                      match stmt.kind with
                      | Basic (Call { call; _ }) ->
                          (Mir.Call_edges.resolve_callee env.lookups.interface state.substitution
                             call.callee.target)
                            .target
                      | _ -> None)
                    (List.rev code.body.code.statements);
              };
          }
  in
  State.assert_ state (Check.make ~is_proven_by_evaluation:true location obligation holds);
  State.continue_with state

and lower_provide (state : State.t) ~target ~provided ~body : State.outcome =
  let env = state.env and symbols = State.symbols state in
  let provider_potential =
    lazy
      (List.fold_left
         (fun total (item : Mir.provided) ->
           let term = Places.read_operand_pure state item.value in
           Logic.add total
             (Potentials.compute_potential env symbols
                (Encoding.substitute_type env state.substitution item.type_)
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
  let refresh next_state =
    let refreshed =
      Charges.spend_provided (havoc_places next_state provided_mut) provider_potential
    in
    { refreshed with provided_blocks = state.provided_blocks; provided_mut = state.provided_mut }
  in
  let out =
    lower_block
      (State.push_provided { state with provided_mut = provided_mut @ state.provided_mut } provided)
      body
  in
  let exits = State.map_exit_states refresh out.exits in
  match out.value with
  | None -> { State.terminated with exits }
  | Some (next_state, term) ->
      let next_state = Places.write_place (refresh next_state) target term in
      { fallthrough = Some next_state; exits }

and lower_resume (state : State.t) ~winner ~exits : State.outcome =
  let env = state.env and symbols = State.symbols state in
  let winner_term = Places.read_place state { root = Local winner; projections = [] } in
  let arm_outcomes =
    List.mapi
      (fun index (exit : Mir.early_exit) ->
        let arm_state = State.restrict state (Logic.equal winner_term (Logic.int (index + 1))) in
        let arm_state =
          match exit.returned with
          | Some ret_local ->
              let key = Locals.make_key state.infos ret_local in
              if Locals.mem key arm_state.locals then arm_state
              else
                let ty =
                  Encoding.substitute_type env state.substitution state.infos.(ret_local).type_
                in
                let fresh = Symbols.fresh symbols "resume.ret" (Encoding.sort_of ty) in
                State.assume arm_state (Encoding.make_in_range ty fresh);
                State.assume arm_state (Validity_theory.make_valid_term env ty fresh);
                State.note_valid (State.bind arm_state key ty fresh) ty fresh
          | None -> arm_state
        in
        lower_statements arm_state exit.resumed.statements)
      exits
  in
  let normal_state = State.restrict state (Logic.equal winner_term (Logic.int 0)) in
  let live_states =
    normal_state :: List.filter_map (fun (out : State.outcome) -> out.fallthrough) arm_outcomes
  in
  let all_exits =
    List.fold_left
      (fun acc (out : State.outcome) -> State.append_exits acc out.exits)
      State.empty_exits arm_outcomes
  in
  { fallthrough = State.join live_states; exits = all_exits }

and lower_cancel (state : State.t) ~winner ~number ~returned : State.outcome =
  let env = state.env in
  let returned_key, cancel_state =
    match returned with
    | Some (op, target_local) ->
        let term = Places.read_operand state op in
        let ty = Encoding.substitute_type env state.substitution state.infos.(target_local).type_ in
        let key = Locals.make_key state.infos target_local in
        let bound = State.bind state key ty term in
        let bound =
          if State.is_known_valid state ty term then State.note_valid bound ty term else bound
        in
        (Some key, bound)
    | None -> (None, state)
  in
  let winner_ty = Encoding.substitute_type env state.substitution state.infos.(winner).type_ in
  let cancel_state =
    havoc_provided_mut
      (State.bind cancel_state (Locals.make_key state.infos winner) winner_ty (Logic.int number))
  in
  {
    State.terminated with
    exits =
      {
        State.empty_exits with
        cancels = [ { state = cancel_state; winner; number; returned_key } ];
      };
  }

and lower_fork (state : State.t) ~concurrent ~branches ~exits : State.outcome =
  let env = state.env and symbols = State.symbols state in
  let own_winner = if concurrent then Option.map fst exits else None in
  let is_own (exit_ : State.cancel_exit) = own_winner = Some exit_.winner in
  let branch_results =
    List.mapi
      (fun index (branch : Mir.block) ->
        let out, branch_facts =
          State.scoped_under state (fun scoped_state ->
              let branch_mark = State.mark scoped_state in
              let out =
                lower_statements { scoped_state with element_accesses = [] } branch.statements
              in
              (out, State.facts_since scoped_state branch_mark))
        in
        let modified_parts = Places.collect_modified_parts state [ branch ] in
        (index, branch_facts, out, modified_parts))
      branches
  in
  let branch_assumes = Array.of_list (List.map (fun (_, facts, _, _) -> facts) branch_results) in
  let emit_branch_assumes guard branch_idx =
    State.assumes { state with condition = guard } branch_assumes.(branch_idx)
  in
  let all_accesses =
    List.concat_map
      (fun (_, _, (out : State.outcome), _) ->
        let ft = Option.fold ~none:[] ~some:(fun s -> s.State.element_accesses) out.fallthrough in
        let exit_accesses =
          List.concat_map (fun (s : State.t) -> s.element_accesses) (list_outcome_states out)
        in
        ft @ exit_accesses)
      branch_results
  in
  let checked_access_state =
    State.scoped state (fun access_state ->
        Array.iter (State.assumes access_state) branch_assumes;
        List.fold_left
          (fun current (access : State.element_access) ->
            State.note_element_access current ~node:access.node ~origin:access.origin
              ~guard:access.guard access.region)
          access_state (List.rev all_accesses))
  in
  let max_branch_spend counter (out : State.outcome) =
    let states = Option.to_list out.fallthrough @ list_outcome_states out in
    match states with
    | [] -> None
    | first :: rest ->
        let start = State.lookup_spent state counter in
        let delta s = Costs.since ~start (State.lookup_spent s counter) in
        Some (List.fold_left (fun acc s -> Logic.larger acc (delta s)) (delta first) rest)
  in
  let havoc_and_charge_siblings ~branch_idx ~is_excluded (exit_state : State.t) =
    let exit_state =
      { exit_state with condition = Check.conjoin state.condition exit_state.condition }
    in
    let sibling_parts =
      List.concat_map
        (fun (other_idx, _, _, other_parts) ->
          if other_idx = branch_idx then []
          else List.filter (fun (key, _) -> not (is_excluded key)) other_parts)
        branch_results
    in
    let havoced = State.havoc_parts exit_state sibling_parts in
    let sibling_typed =
      List.filter_map
        (fun key -> Option.map (fun ty -> (key, ty)) (Locals.find_opt key state.types))
        (List.sort_uniq compare (List.map fst sibling_parts))
    in
    let havoced = Charges.spend_forgotten sibling_typed ~before:state ~after:havoced in
    if state.is_ghost || havoced.costs.spent = [] then havoced
    else
      List.fold_left
        (fun acc (other_idx, _, other_out, _) ->
          if other_idx = branch_idx then acc
          else
            State.spend acc (fun counter ->
                match max_branch_spend counter other_out with
                | Some amount when amount = Costs.zero -> Costs.zero
                | Some amount ->
                    if counter.counting = Exactly then Charges.declare_bounded_amount acc amount
                    else amount
                | None -> Charges.declare_unknown_amount acc counter))
        havoced branch_results
  in
  let indexed_cancels =
    List.concat_map
      (fun (idx, _, (out : State.outcome), _) ->
        List.filter_map (fun cnl -> if is_own cnl then Some (idx, cnl) else None) out.exits.cancels)
      branch_results
  and outer_exits =
    List.fold_left
      (fun acc (idx, _, (out : State.outcome), _) ->
        let branch_outer =
          { out.exits with cancels = List.filter (fun cnl -> not (is_own cnl)) out.exits.cancels }
        in
        if not (State.has_exits branch_outer) then acc
        else (
          List.iter
            (fun (exit_s : State.t) ->
              emit_branch_assumes (Check.conjoin state.condition exit_s.condition) idx)
            (list_outcome_states { fallthrough = None; exits = branch_outer });
          let adjusted =
            State.map_exit_states
              (havoc_and_charge_siblings ~branch_idx:idx ~is_excluded:(fun _ -> false))
              branch_outer
          in
          State.append_exits acc adjusted))
      State.empty_exits branch_results
  in
  let normal_result_opt =
    if
      not
        (List.for_all
           (fun (_, _, (out : State.outcome), _) -> Option.is_some out.fallthrough)
           branch_results)
    then None
    else
      let seq_assumes, _, seq_opt =
        State.collect { state with element_accesses = []; termination = None } ~assume_asserts:true
          (fun seq_start ->
            List.fold_left
              (fun acc (branch : Mir.block) ->
                Option.bind acc (fun current ->
                    (lower_statements current branch.statements).fallthrough))
              (Some seq_start) branches)
      in
      Option.map
        (fun (seq_state : State.t) ->
          ({ seq_state with termination = state.termination }, seq_assumes))
        seq_opt
  in
  let outcome_state_opt =
    match indexed_cancels with
    | [] ->
        Option.map
          (fun (normal_state, seq_assumes) ->
            List.iter (State.assume_raw state) seq_assumes;
            normal_state)
          normal_result_opt
    | (_, ({ winner = winner_local; _ } : State.cancel_exit)) :: _ ->
        let winner_key = Locals.make_key state.infos winner_local in
        let winner_ty =
          Encoding.substitute_type env state.substitution state.infos.(winner_local).type_
        in
        let winner_sym = Symbols.fresh symbols "fork.winner" (Encoding.sort_of winner_ty) in
        let cancel_outcomes =
          List.map
            (fun ( branch_idx,
                   ({ state = cancel_state; number; returned_key; _ } : State.cancel_exit) ) ->
              let is_excluded key =
                key = winner_key || Option.fold ~none:false ~some:(( = ) key) returned_key
              in
              let havoced = havoc_and_charge_siblings ~branch_idx ~is_excluded cancel_state in
              let cond =
                Check.conjoin (Logic.equal winner_sym (Logic.int number)) havoced.condition
              in
              emit_branch_assumes cond branch_idx;
              ( number,
                cancel_state.condition,
                { (State.bind havoced winner_key winner_ty winner_sym) with condition = cond } ))
            indexed_cancels
        in
        let paths_by_number =
          List.fold_left
            (fun acc (number, path_term, _) ->
              match List.assoc_opt number acc with
              | Some existing -> (number, path_term :: existing) :: List.remove_assoc number acc
              | None -> (number, [ path_term ]) :: acc)
            [] cancel_outcomes
        in
        List.iter
          (fun (number, paths) ->
            State.assume state
              (Logic.( ==> ) (Logic.equal winner_sym (Logic.int number)) (Logic.disjunction paths)))
          paths_by_number;
        let all_outcomes =
          let cancels = List.map (fun (_, _, s) -> s) cancel_outcomes in
          match normal_result_opt with
          | Some (normal_state, seq_assumes) ->
              let is_winner_zero = Logic.equal winner_sym (Logic.int 0) in
              let normal_cond = Check.conjoin is_winner_zero normal_state.condition in
              State.assumes { state with condition = is_winner_zero } seq_assumes;
              {
                (State.bind normal_state winner_key winner_ty winner_sym) with
                condition = normal_cond;
              }
              :: cancels
          | None ->
              State.assume state
                (Logic.disjunction
                   (List.map
                      (fun (number, _) -> Logic.equal winner_sym (Logic.int number))
                      paths_by_number));
              cancels
        in
        State.join all_outcomes
  in
  match outcome_state_opt with
  | None -> { State.terminated with exits = outer_exits }
  | Some joined -> (
      let joined = { joined with element_accesses = checked_access_state.element_accesses } in
      let joined = if concurrent then Charges.spend_wait_for_tasks joined else joined in
      let joined = if state.provided_mut <> [] then havoc_provided_mut joined else joined in
      match exits with
      | Some (winner, resume_exits) ->
          let res = lower_resume joined ~winner ~exits:resume_exits in
          { res with exits = State.append_exits outer_exits res.exits }
      | None -> { State.fallthrough = Some joined; exits = outer_exits })

and prepare_call (state : State.t) ~lends (call : Mir.call) =
  let env = state.env and is_spec = State.is_spec state in
  let callee =
    Callee.resolve env state.substitution call.callee.target ~lends ~uses:call.callee.uses
  in
  let is_recursive =
    match callee.target with
    | Callee.Definition def -> Env.is_in_recursion_group env def.path
    | Function_value | Intrinsic _ -> false
  in
  let state, passed_args =
    List.fold_left
      (fun (current_state, acc) (position, (arg : Mir.argument)) ->
        let current_state, term =
          if is_spec then (current_state, Places.read_operand current_state arg.value)
          else Places.read_operand_recording ~allow_callback:true current_state arg.value
        in
        let declared_type =
          Encoding.substitute_declared_type env state.substitution
            (Mir.extract_operand_type arg.value)
        in
        let type_ = Types.erase_views declared_type in
        let place =
          match arg.value with
          | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> Some place
          | Immediate _ -> None
        in
        ( current_state,
          { State.position; mode = arg.mode; place; type_; declared_type; term } :: acc ))
      (state, [])
      (List.mapi (fun i arg -> (i, arg)) call.arguments)
  in
  let arg_origins =
    List.map (fun (arg : Mir.argument) -> Places.find_operand_origin arg.value) call.arguments
  in
  (state, callee, is_recursive, List.rev passed_args, arg_origins)

and check_pre_call (state : State.t) ~origin callee passed_args arg_origins =
  if not (State.is_in_axiom state) then
    Option.iter
      (fun (term : State.termination_hooks) ->
        let entries =
          List.map (fun (arg : State.passed_arg) -> (arg.position, arg.term)) passed_args
        in
        term.check_call state ~origin callee entries)
      state.termination;
  if not (State.is_spec state) then
    Callbacks.verify_callback_arguments state callee passed_args ~arg_origins ~call_origin:origin

and lower_statement (state : State.t) (statement : Mir.statement) : State.outcome =
  let env = state.env in
  let is_spec = State.is_spec state in
  let is_in_axiom = State.is_in_axiom state in
  let location = Env.locate env state.source statement.origin in
  match statement.kind with
  | Basic
      (Assign
         {
           target = { root = Local target_local; projections = [] };
           value = Specification (Quantified { quantifier; range; parameter; matches; body });
         }) ->
      lower_quantified_assign state ~target_local ~quantifier ~range ~parameter ~matches ~body
  | Basic
      (Assign
         {
           target = { root = Local local; projections = [] };
           value = Operand (Borrow { place; mode = Mut; _ });
         })
    when not is_spec ->
      let state = Places.record_place_accesses state place in
      let key = Locals.make_key state.infos local in
      let ty = Encoding.substitute_type env state.substitution state.infos.(local).type_ in
      State.continue_with
        {
          state with
          aliases = Locals.add key [ (Logic.Boolean true, place) ] state.aliases;
          types = Locals.add key ty state.types;
        }
  | Basic (Assign { target; value = Lambda { body = body_index; captures; is_argument } }) ->
      Callbacks.lower_lambda_assign state ~target ~body_index ~captures ~is_argument
        ~origin:statement.origin
  | Basic (Assign { target; value = Function_value { path; instantiation; is_argument } as rvalue })
    ->
      Callbacks.lower_function_value_assign state ~target ~path ~instantiation ~is_argument ~rvalue
        ~origin:statement.origin
  | Basic (Assign { target; value }) ->
      let result_type = Encoding.compute_place_type env state.substitution state.infos target in
      let is_temp_target =
        match (target, value) with
        | { root = Local local; projections = [] }, (Operand _ | Convert { conversion = Widen; _ })
          -> (
            match state.infos.(local).kind with Temporary | Lent _ -> true | Source _ -> false)
        | _ -> false
      in
      let state, term =
        Places.lower_rvalue ~allow_callback:is_temp_target state value ~origin:statement.origin
          ~result_type
      in
      let copied_callable =
        match (target, value) with
        | ( { root = Local dst; projections = [] },
            ( Operand (Use { place = src; _ } | Borrow { place = src; _ } | Take { place = src; _ })
            | Convert
                {
                  conversion = Widen;
                  value =
                    Use { place = src; _ } | Borrow { place = src; _ } | Take { place = src; _ };
                  _;
                } ) ) ->
            Option.map
              (fun knowledge -> (Locals.make_key state.infos dst, knowledge))
              (State.find_callable_for_place state (Some src) term)
        | _ -> None
      in
      let state = bind_or_write state target result_type term in
      let state =
        match copied_callable with
        | Some (key, knowledge) -> State.record_local_callable state key knowledge
        | None -> state
      in
      State.continue_with state
  | Basic (Call { destination; call }) ->
      let state, callee, is_recursive, passed_args, arg_origins =
        prepare_call state ~lends:None call
      in
      let declared_result_type =
        match destination with
        | Some place ->
            Encoding.compute_declared_place_type env state.substitution state.infos place
        | None -> Types.unit
      in
      let result_type = Types.erase_views declared_result_type in
      check_pre_call state ~origin:statement.origin callee passed_args arg_origins;
      let state, result =
        match call.callee.target with
        | Indirect callee_op ->
            let callee_place =
              match callee_op with
              | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> Some place
              | Immediate _ -> None
            in
            let callee_term = Places.read_operand ~allow_callback:true state callee_op in
            let fn_ty =
              Encoding.substitute_type env state.substitution (Mir.extract_operand_type callee_op)
            in
            Callbacks.apply_indirect state ~callee_place ~callee_term ~fn_ty ~values:passed_args
              ~origin:statement.origin ~result_type ~declared_result_type
        | _ ->
            Calls.apply state ~is_recursive ~arg_origins ~origin:statement.origin ~result_type
              ~declared_result_type callee passed_args
      in
      let state =
        if (not is_spec) && state.provided_mut <> [] && callee.uses <> Types.no_capabilities then
          havoc_provided_mut state
        else state
      in
      let state =
        match destination with
        | Some place -> bind_or_write state place result_type result
        | None -> state
      in
      State.continue_with state
  | Basic (Lend { part; call }) ->
      let mode =
        match state.infos.(part).kind with
        | Lent mode | Source { mode; _ } -> mode
        | Temporary -> Read
      in
      let state, callee, is_recursive, passed_args, arg_origins =
        prepare_call state ~lends:(Some mode) call
      in
      if not is_spec then
        check_pre_call state ~origin:statement.origin callee passed_args arg_origins;
      let declared_part_type =
        Encoding.substitute_declared_type env state.substitution state.infos.(part).type_
      in
      let part_type = Types.erase_views declared_part_type in
      let part_key = Locals.make_key state.infos part in
      let state, lent_term =
        if is_spec then
          Calls.apply state ~is_recursive ~origin:statement.origin ~result_type:part_type
            ~declared_result_type:declared_part_type callee passed_args
        else
          Calls.apply_lend state ~is_recursive ~origin:statement.origin ~part_key ~part_type
            ~declared_part_type ~mode callee passed_args
      in
      State.continue_with (State.bind state part_key part_type lent_term)
  | Basic (Loan_start _ | Loan_end _) -> State.continue_with state
  | Basic (Dead locals) when not is_spec ->
      State.continue_with (Calls.lower_dead_locals state locals)
  | Basic (Live _ | Dead _ | Echo _) -> State.continue_with state
  | Basic (Assert operand) ->
      let cond = Places.read_operand state operand in
      if not is_in_axiom then
        if is_test env || ((not is_spec) && Capabilities.allows_panic env) then
          State.assume state cond
        else
          State.assert_ state
            (Capabilities.make_panic_check location
               (Assertion_may_fail { clause = Env.quote state.source statement.origin })
               cond);
      State.continue_with state
  | Basic (Ghost_assert { condition; by_bit_vector }) ->
      lower_ghost_assert state ~location ~condition ~by_bit_vector
  | Basic (Proof mir) when not is_in_axiom -> lower_proof state mir
  | Basic (Evaluated_assert code) ->
      lower_evaluated_assert state ~location ~origin:statement.origin code
  | Basic (Proof _) -> State.continue_with state
  | Choose { target; choice } -> (
      let target_ty = Encoding.compute_place_type env state.substitution state.infos target in
      let choice_out =
        lower_choice (State.with_spec_sort state (Encoding.sort_of target_ty)) choice
      in
      match choice_out.value with
      | None ->
          if is_spec then Env.raise_unsupported Whole_definition Nonreturning_specification_call
          else { State.terminated with exits = choice_out.exits }
      | Some (next_state, term) ->
          let next_state = bind_or_write next_state target target_ty term in
          { fallthrough = Some next_state; exits = choice_out.exits })
  | Assert_by_bit_vector { names; condition; code; _ } when not is_spec ->
      lower_assert_by_bit_vector state ~location ~origin:statement.origin ~names ~condition ~code
  | For
      {
        loop = { quantified = Some { quantifier; decides }; _ };
        iteration = Range { start; stop; inclusive };
        part;
        elements;
        bindings;
        body;
        _;
      }
    when is_spec ->
      lower_spec_for_quantifier state ~quantifier ~decides ~start ~stop ~inclusive ~part ~elements
        ~bindings ~body
  | While { loop; condition; body; failed; compared } when not is_spec ->
      Loops.lower_while state ~loop ~condition ~body ~failed ~compared
  | For { loop; iteration; part; elements; bindings; body; exits } when not is_spec -> (
      let out = Loops.lower_for state ~loop ~iteration ~part ~elements ~bindings ~body in
      match (out.fallthrough, exits) with
      | Some next, Some (winner, resume_exits) ->
          let res = lower_resume next ~winner ~exits:resume_exits in
          { res with exits = State.append_exits out.exits res.exits }
      | _ -> out)
  | Fork { concurrent; branches; exits; _ } when not is_spec ->
      lower_fork state ~concurrent ~branches ~exits
  | Provide { target; provided; body; _ } when not is_spec ->
      lower_provide state ~target ~provided ~body
  | Yield { mode; part } when not is_spec ->
      let value = Calls.eval_yielded state part in
      {
        State.terminated with
        exits =
          {
            State.empty_exits with
            yields = [ { state; mode; value; yielded = part; origin = statement.origin } ];
          };
      }
  | Jump (Return returned) ->
      let value =
        match returned with
        | Some op -> Some (Places.read_operand state op)
        | None -> Some (Logic.Apply (Logic.Symbol.Unit, []))
      in
      let popped, state = State.pop_all_lends state in
      let state = if is_spec then state else Calls.finish_lends state popped in
      {
        State.terminated with
        exits = { State.empty_exits with returns = [ { state; value; origin = statement.origin } ] };
      }
  | Jump Break when not is_spec ->
      { State.terminated with exits = { State.empty_exits with breaks = [ state ] } }
  | Jump Continue when not is_spec ->
      { State.terminated with exits = { State.empty_exits with continues = [ state ] } }
  | Jump (Cancel { winner; number; returned; _ }) when not is_spec ->
      lower_cancel state ~winner ~number ~returned
  | Jump Unreachable ->
      State.assume state (Logic.Boolean false);
      State.terminated
  | Jump Written_unreachable ->
      if not is_in_axiom then
        State.assert_ state
          (Check.make ~assumed:[ Logic.Boolean false ] location Unreachable_reached
             (Logic.Boolean false));
      State.terminated
  | Jump Todo ->
      State.note state (Check.Hole (state.source.key, Obligation.Node statement.origin));
      State.terminated
  | _ -> Env.raise_unsupported Whole_definition Nonreturning_specification_call

and run_formula_block (state : State.t) ~in_axiom (formula : Mir.formula) =
  let symbols = State.symbols state in
  let expected_sort =
    Encoding.sort_of (Encoding.substitute_type state.env state.substitution formula.type_)
  in
  let base_spec = Option.value state.spec ~default:(State.empty_spec_mode expected_sort) in
  let spec_state =
    State.enter_pure
      {
        state with
        is_ghost = true;
        infos = formula.locals;
        lambdas = (if Array.length formula.lambdas > 0 then formula.lambdas else state.lambdas);
        charges = None;
        termination = (if in_axiom then None else state.termination);
        provided_mut = [];
        spec = Some { base_spec with in_axiom; expected_sort };
      }
  in
  let binder_sorts = List.map (fun (sym, sort, _) -> (sym, sort)) base_spec.binders in
  let saw_hole, out =
    Obligations.with_hole_check spec_state.sink (fun () ->
        Symbols.with_binders symbols binder_sorts (fun () -> lower_block spec_state formula.value))
  in
  match (out.value, State.merge_return_values out.exits.returns) with
  | Some (_, term), _ | None, Some term -> term
  | None, None ->
      if expected_sort = Logic.Bool && saw_hole then Logic.Boolean true
      else
        Symbols.with_binders symbols binder_sorts (fun () ->
            Symbols.fresh symbols "spec.none" expected_sort)

and eval_formula (state : State.t) ~emit_checks ?(in_axiom = false) (formula : Mir.formula) =
  if emit_checks && not in_axiom then run_formula_block state ~in_axiom formula
  else
    let assumptions, _, term =
      State.collect { state with condition = Logic.Boolean true } ~assume_asserts:false
        (fun collected -> run_formula_block collected ~in_axiom formula)
    in
    State.assumes state assumptions;
    term

let hooks : State.lower_hooks =
  {
    statements = lower_statements;
    block = lower_block;
    eval_formula;
    check_escaping_callback = Callbacks.check_escaping_callback;
  }

let lower_body (state : State.t) (body : Mir.body) : State.outcome =
  lower_statements { state with infos = body.locals } body.code.statements

let eval_formula_for_axiom ~axioms ~lambda_costs (env : Env.t) (symbols : Symbols.t)
    ?(in_axiom = true) ?(limiting = []) ~source ~substitution ~self ~locals ~result ~binders
    (formula : Mir.formula) =
  let sink = Obligations.create_collector ~assume_asserts:false env symbols axioms in
  let all_locals =
    match self with
    | Some (ty, term) -> (Locals.Core_local Self, ty, term) :: locals
    | None -> locals
  in
  let local_map =
    List.fold_left (fun map (key, _, term) -> Locals.add key term map) Locals.empty all_locals
  and type_map =
    List.fold_left (fun map (key, ty, _) -> Locals.add key ty map) Locals.empty all_locals
  in
  let expected_sort = Encoding.sort_of (Encoding.substitute_type env substitution formula.type_) in
  let state =
    {
      (State.create ~sink ~hooks ~lambda_costs ~source ~substitution ~infos:formula.locals
         ~lambdas:formula.lambdas ~is_ghost:true
         ~spec:
           {
             in_axiom;
             result;
             final_result = None;
             binders;
             holds_when = formula.holds_when;
             evaluating_requires = [];
             limiting;
             expected_sort;
           }
         ())
      with
      locals = local_map;
      types = type_map;
      old_locals = local_map;
    }
  in
  let term = run_formula_block state ~in_axiom formula in
  (term, Obligations.collected_assumptions sink)
