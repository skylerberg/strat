let with_path (ctx : Places.context) guard =
  if guard = Logic.Boolean true then ctx else { ctx with path = guard :: ctx.path }

let prepend_exits (outer : Places.block_outcome) (inner : Places.block_outcome) :
    Places.block_outcome =
  {
    value = inner.value;
    breaks = outer.breaks @ inner.breaks;
    cancels = outer.cancels @ inner.cancels;
  }

let rec lower_statements vc (ctx : Places.context) (store : Store.t) (stmts : Mir.statement list) :
    Places.outcome =
  let rec step store breaks cancels = function
    | [] -> { Places.fallthrough = Some store; breaks; cancels }
    | stmt :: rest -> (
        let out = lower_statement vc ctx store stmt in
        let breaks = breaks @ out.breaks and cancels = cancels @ out.cancels in
        match out.fallthrough with
        | Some next_store -> step next_store breaks cancels rest
        | None -> { Places.fallthrough = None; breaks; cancels })
  in
  step store [] [] stmts

and lower_block vc (ctx : Places.context) (store : Store.t) (block : Mir.block) :
    Places.block_outcome =
  let out = lower_statements vc ctx store block.statements in
  let value =
    Option.map
      (fun next_store ->
        let term =
          match block.value with
          | Some op ->
              let term = Places.read_operand vc ctx next_store op in
              (if Option.is_none ctx.spec then
                 let ty =
                   Encoding.substitute_type ctx.runner.env ctx.substitution
                     (Mir.extract_operand_type op)
                 in
                 Callbacks.check_escaping_callback vc ctx next_store ~term ~fn_ty:ty);
              term
          | None -> Logic.Apply (Logic.Symbol.Unit, [])
        in
        (next_store, term))
      out.fallthrough
  in
  { value; breaks = out.breaks; cancels = out.cancels }

and merge_two_arms vc (ctx : Places.context) ~condition (then_vc, (then_out : Places.block_outcome))
    (else_vc, (else_out : Places.block_outcome)) : Places.block_outcome =
  let not_cond = Logic.not_ condition in
  Vc.emit_branch vc [ { guard = condition; body = then_vc }; { guard = not_cond; body = else_vc } ];
  let breaks =
    Places.guard_exits condition then_out.breaks @ Places.guard_exits not_cond else_out.breaks
  and cancels =
    Places.guard_cancels condition then_out.cancels @ Places.guard_cancels not_cond else_out.cancels
  in
  let value =
    match (then_out.value, else_out.value) with
    | Some (left_store, left_val), Some (right_store, right_val) ->
        let merged_store =
          if Option.is_none ctx.spec && ctx.bound_vars = [] then
            Store.merge ~vc ~symbols:ctx.runner.symbols ~condition left_store right_store
          else Store.merge ~condition left_store right_store
        in
        Some
          ( merged_store,
            if left_val = right_val then left_val else Logic.ite condition left_val right_val )
    | Some (left_store, left_val), None ->
        Vc.emit_guard vc condition;
        Some (left_store, left_val)
    | None, Some (right_store, right_val) ->
        Vc.emit_guard vc not_cond;
        Some (right_store, right_val)
    | None, None -> None
  in
  { value; breaks; cancels }

and lower_choice vc (ctx : Places.context) (store : Store.t) (choice : Mir.choice) :
    Places.block_outcome =
  let bind_block vc ctx current_store block next =
    let out = lower_block vc ctx current_store block in
    match out.value with
    | None -> { Places.empty_block_outcome with breaks = out.breaks; cancels = out.cancels }
    | Some (after, term) -> prepend_exits out (next after term)
  in
  match choice with
  | Conditional { condition; then_; else_ } ->
      bind_block vc ctx store condition (fun after_cond cond_term ->
          let then_arm =
            Vc.build (fun builder -> lower_block builder (with_path ctx cond_term) after_cond then_)
          and else_arm =
            Vc.build (fun builder ->
                lower_block builder (with_path ctx (Logic.not_ cond_term)) after_cond else_)
          in
          merge_two_arms vc ctx ~condition:cond_term then_arm else_arm)
  | Connective { connective; left; right } ->
      bind_block vc ctx store left (fun after_left left_term ->
          let eval_right_on =
            match connective with
            | Language.Connective.And | Implies -> left_term
            | Or -> Logic.not_ left_term
          in
          let short_arm =
            ( [],
              {
                Places.empty_block_outcome with
                value = Some (after_left, Logic.Boolean (connective <> And));
              } )
          in
          let right_vc, right_out =
            Vc.build (fun builder ->
                lower_block builder (with_path ctx eval_right_on) after_left right)
          in
          let merged =
            match connective with
            | And | Implies ->
                merge_two_arms vc ctx ~condition:left_term (right_vc, right_out) short_arm
            | Or -> merge_two_arms vc ctx ~condition:left_term short_arm (right_vc, right_out)
          in
          let value =
            match (merged.value, right_out.value) with
            | Some (after_store, _), Some (_, right_term) ->
                let combined =
                  match connective with
                  | And -> Logic.( &&& ) left_term right_term
                  | Or -> Logic.( ||| ) left_term right_term
                  | Implies -> Logic.( ==> ) left_term right_term
                in
                Some (after_store, combined)
            | other, _ -> other
          in
          { merged with value })
  | Cases cases ->
      let rec lower_cases vc ctx current_store = function
        | [] ->
            Vc.emit_assume vc (Logic.Boolean false);
            Places.empty_block_outcome
        | [ { Mir.tests; guard = None; value } ] ->
            bind_block vc ctx current_store tests (fun after_test test_term ->
                Vc.emit_assume vc test_term;
                lower_block vc ctx after_test value)
        | { Mir.tests; guard; value } :: rest ->
            bind_block vc ctx current_store tests (fun after_test test_term ->
                let matched_arm =
                  Vc.build (fun builder ->
                      let inner_ctx = with_path ctx test_term in
                      match guard with
                      | None -> lower_block builder inner_ctx after_test value
                      | Some guard_block ->
                          bind_block builder inner_ctx after_test guard_block
                            (fun after_guard guard_term ->
                              let val_arm =
                                Vc.build (fun vb ->
                                    lower_block vb (with_path inner_ctx guard_term) after_guard
                                      value)
                              and fall_arm =
                                Vc.build (fun fb ->
                                    lower_cases fb
                                      (with_path inner_ctx (Logic.not_ guard_term))
                                      after_guard rest)
                              in
                              merge_two_arms builder inner_ctx ~condition:guard_term val_arm
                                fall_arm))
                and unmatched_arm =
                  Vc.build (fun builder ->
                      lower_cases builder (with_path ctx (Logic.not_ test_term)) after_test rest)
                in
                merge_two_arms vc ctx ~condition:test_term matched_arm unmatched_arm)
      in
      lower_cases vc ctx store cases

and eval_yielded vc (ctx : Places.context) (store : Store.t) (yielded : Mir.yielded) =
  let env = ctx.runner.env in
  match yielded with
  | Part operand -> Places.read_operand vc ctx store operand
  | Built { variant; fields; type_ } -> (
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      let field_terms =
        List.map (fun (name, sub) -> (name, eval_yielded vc ctx store sub)) fields
      in
      match Encoding.find_constructors env ty with
      | Some shape ->
          let shaped = Option.value (List.assoc_opt variant shape) ~default:[] in
          let args =
            List.map
              (fun (name, _) ->
                match List.assoc_opt name field_terms with
                | Some term -> term
                | None ->
                    Env.raise_bug "a yielded construction of %s without field %s" (Types.show ty)
                      name)
              shaped
          in
          Logic.Apply (Encoding.make_constructor_symbol ty variant, args)
      | None -> Logic.Symbol (Symbols.fresh ctx.runner.symbols "yielded" (Encoding.sort_of ty)))

and havoc_places vc (ctx : Places.context) (store : Store.t) places =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  List.fold_left
    (fun store place ->
      let ty = Encoding.compute_place_type env ctx.substitution ctx.infos place in
      let fresh = Logic.Symbol (Symbols.fresh symbols "provided.mut" (Encoding.sort_of ty)) in
      Vc.emit_assume vc (Validity_theory.make_valid_term env ty fresh);
      Store.note_valid (Places.write_place vc ctx store place fresh) ty fresh)
    store places

and havoc_provided_mut vc (ctx : Places.context) (store : Store.t) =
  havoc_places vc ctx store ctx.provided_mut

and prepare_call vc (ctx : Places.context) (store : Store.t) ~lends (call : Mir.call) =
  let env = ctx.runner.env and is_spec = Option.is_some ctx.spec in
  let callee =
    Callee.resolve env ctx.substitution call.callee.target ~lends ~uses:call.callee.uses
  in
  let is_recursive =
    match callee.target with
    | Callee.Definition def -> Env.is_in_recursion_group env def.path
    | Function_value | Intrinsic _ -> false
  in
  let store, passed_args =
    List.fold_left
      (fun (current_store, acc) (position, (arg : Mir.argument)) ->
        let current_store, term =
          if is_spec then (current_store, Places.read_operand vc ctx current_store arg.value)
          else Places.read_operand_recording vc ctx current_store arg.value
        in
        let declared_type =
          Encoding.substitute_declared_type env ctx.substitution
            (Mir.extract_operand_type arg.value)
        in
        let type_ = Types.erase_views declared_type in
        let place =
          match arg.value with
          | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> Some place
          | Immediate _ -> None
        in
        ( current_store,
          { Store.position; mode = arg.mode; place; type_; declared_type; term } :: acc ))
      (store, [])
      (List.mapi (fun i arg -> (i, arg)) call.arguments)
  in
  let arg_origins =
    List.map (fun (arg : Mir.argument) -> Places.find_operand_origin arg.value) call.arguments
  in
  (store, callee, is_recursive, List.rev passed_args, arg_origins)

and check_pre_call vc (ctx : Places.context) (store : Store.t) ~origin callee passed_args
    arg_origins =
  Option.iter
    (fun term ->
      let entries =
        List.map (fun (arg : Store.passed_arg) -> (arg.position, arg.term)) passed_args
      in
      Vc.emit_block vc (Termination.check_call term ~origin callee entries))
    ctx.termination;
  Lambdas.verify_callback_arguments ~lower_statements vc ctx store callee passed_args ~arg_origins
    ~call_origin:origin

and bind_or_write vc ctx ~is_spec store target ty term =
  match (target, is_spec) with
  | { Mir.root = Local local; projections = [] }, true ->
      Store.bind store (Locals.make_key ctx.Places.infos local) ty term
  | _ -> Places.write_place vc ctx store target term

and lower_statement vc (ctx : Places.context) (store : Store.t) (statement : Mir.statement) :
    Places.outcome =
  let env = ctx.runner.env in
  let is_spec = Option.is_some ctx.spec in
  let location = Env.locate env ctx.source statement.origin in
  match statement.kind with
  | Basic
      (Assign
         {
           target = { root = Local target_local; projections = [] };
           value = Specification (Quantified { quantifier; range; parameter; matches; body });
         }) ->
      Spec_lower.lower_quantified_assign ~lower_block vc ctx store ~target_local ~quantifier ~range
        ~parameter ~matches ~body
  | Basic
      (Assign
         {
           target = { root = Local local; projections = [] };
           value = Operand (Borrow { place; mode = Mut; _ });
         })
    when not is_spec ->
      let store = Places.record_place_accesses vc ctx store place in
      let key = Locals.make_key ctx.infos local in
      let ty = Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_ in
      Places.continue_with
        {
          store with
          aliases = Locals.add key [ (Logic.Boolean true, place) ] store.aliases;
          types = Locals.add key ty store.types;
        }
  | Basic (Assign { target; value = Lambda { body = body_index; captures; is_argument } }) ->
      Spec_lower.lower_lambda_assign ~lower_statements vc ctx store ~target ~body_index ~captures
        ~is_argument ~origin:statement.origin
  | Basic (Assign { target; value = Function_value { path; instantiation; is_argument } as rvalue })
    ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let store, fn_val = Rvalues.lower vc ctx store rvalue ~origin:statement.origin ~result_type in
      let store = Places.write_place vc ctx store target fn_val in
      let store =
        Store.record_callable store fn_val
          (Named_function { path; instantiation; type_ = result_type })
      in
      if (not is_spec) && not is_argument then
        Callbacks.verify_function_ref vc ctx ~path ~instantiation ~fn_ty:result_type ~fn_val
          ~cb_opt:None ~check_escaping:true ~origin:statement.origin;
      Places.continue_with store
  | Basic (Assign { target; value }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let store, term = Rvalues.lower vc ctx store value ~origin:statement.origin ~result_type in
      let is_temp_target =
        match (target, value) with
        | { root = Local local; projections = [] }, (Operand _ | Convert { conversion = Widen; _ })
          -> (
            match ctx.infos.(local).kind with Temporary | Lent _ -> true | Source _ -> false)
        | _ -> false
      in
      if (not is_spec) && not is_temp_target then
        Callbacks.check_escaping_callback vc ctx store ~term ~fn_ty:result_type;
      Places.continue_with (bind_or_write vc ctx ~is_spec store target result_type term)
  | Basic (Call { destination; call }) ->
      let store, callee, is_recursive, passed_args, arg_origins =
        prepare_call vc ctx store ~lends:None call
      in
      let declared_result_type =
        match destination with
        | Some place -> Encoding.compute_declared_place_type env ctx.substitution ctx.infos place
        | None -> Types.unit
      in
      let result_type = Types.erase_views declared_result_type in
      if is_spec then
        Option.iter
          (fun check_call ->
            let args =
              List.map
                (fun (arg : Store.passed_arg) -> (arg.position, arg.type_, arg.term))
                passed_args
            in
            Vc.emit_asserts vc (check_call ~origin:statement.origin callee args))
          ctx.runner.check_spec_call
      else check_pre_call vc ctx store ~origin:statement.origin callee passed_args arg_origins;
      let store, result =
        match call.callee.target with
        | Indirect callee_op ->
            let callee_term = Places.read_operand vc ctx store callee_op in
            let fn_ty =
              Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type callee_op)
            in
            Callbacks.lower_indirect_call vc ctx store ~callee_term ~fn_ty ~values:passed_args
              ~origin:statement.origin ~result_type ~declared_result_type
        | _ ->
            Calls.apply vc ctx ~is_recursive ~arg_origins store ~origin:statement.origin
              ~result_type ~declared_result_type callee passed_args
      in
      let store =
        if (not is_spec) && ctx.provided_mut <> [] && callee.uses <> Types.no_capabilities then
          havoc_provided_mut vc ctx store
        else store
      in
      let store =
        match destination with
        | Some place -> bind_or_write vc ctx ~is_spec store place result_type result
        | None -> store
      in
      Places.continue_with store
  | Basic (Lend { part; call }) ->
      let mode =
        match ctx.infos.(part).kind with
        | Lent mode | Source { mode; _ } -> mode
        | Temporary -> Read
      in
      let store, callee, is_recursive, passed_args, arg_origins =
        prepare_call vc ctx store ~lends:(Some mode) call
      in
      if not is_spec then
        check_pre_call vc ctx store ~origin:statement.origin callee passed_args arg_origins;
      let declared_part_type =
        Encoding.substitute_declared_type env ctx.substitution ctx.infos.(part).type_
      in
      let part_type = Types.erase_views declared_part_type in
      let part_key = Locals.make_key ctx.infos part in
      let store, lent_term =
        if is_spec then
          Calls.apply vc ctx ~is_recursive store ~origin:statement.origin ~result_type:part_type
            ~declared_result_type:declared_part_type callee passed_args
        else
          Calls.apply_lend vc ctx ~is_recursive store ~origin:statement.origin ~part_key ~part_type
            ~declared_part_type ~mode callee passed_args
      in
      Places.continue_with (Store.bind store part_key part_type lent_term)
  | Basic (Loan_start _ | Loan_end _) -> Places.continue_with store
  | Basic (Dead locals) when not is_spec ->
      if not ctx.is_ghost then
        List.iter
          (fun local ->
            if Store.is_changed store local then
              let info = ctx.infos.(local) in
              let moment : Catalog.Prover.invariant_moment option =
                match info.kind with
                | Temporary -> Some Built_here
                | Source { is_var = true; local = core_local; _ } ->
                    Some
                      (At_scope_end
                         (match Mir.find_local_name core_local with
                         | Some name -> Named name
                         | None -> Compiler_local))
                | Source { is_var = false; _ } | Lent _ -> None
              in
              match (moment, Locals.find_opt (Locals.make_key ctx.infos local) store.locals) with
              | Some moment, Some term ->
                  let ty = Encoding.substitute_type env ctx.substitution info.type_ in
                  ignore
                    (Calls.assert_type_invariant ~deep:true vc ctx.runner store
                       ~location:(Env.locate env ctx.source info.origin)
                       ~moment ty term)
              | _ -> ())
          locals;
      let keys = List.map (Locals.make_key ctx.infos) locals in
      let popped, store = Store.pop_lends_for_locals store keys in
      let store = Calls.finish_lends vc ctx store popped in
      Places.continue_with (Store.remove_locals store keys)
  | Basic (Live _ | Dead _ | Echo _) -> Places.continue_with store
  | Basic (Assert operand) when not is_spec ->
      let cond = Places.read_operand vc ctx store operand in
      if (not (Spec_lower.is_test env)) && not (Types.may_use (Built_in Panic) env.available) then
        Vc.emit_assert vc
          (Vc.make_check location
             (Assertion_may_fail { clause = Env.quote ctx.source statement.origin })
             cond);
      Vc.emit_assume vc cond;
      Places.continue_with store
  | Basic (Ghost_assert { condition; by_bit_vector }) when not is_spec ->
      Spec_lower.lower_ghost_assert vc ctx store ~location ~condition ~by_bit_vector
  | Basic (Proof mir) when not is_spec -> Spec_lower.lower_proof ~lower_statements vc ctx store mir
  | Basic (Evaluated_assert code) ->
      Spec_lower.lower_evaluated_assert ~lower_statements vc ctx store ~location
        ~origin:statement.origin code
  | Basic (Assert _ | Ghost_assert _ | Proof _) -> Places.continue_with store
  | Choose { target; choice } -> (
      let target_ty = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let choice_out =
        lower_choice vc (Spec_lower.with_spec_sort ctx (Encoding.sort_of target_ty)) store choice
      in
      match choice_out.value with
      | None ->
          if is_spec then Env.raise_unsupported Whole_definition Nonreturning_specification_call
          else { Places.terminated with breaks = choice_out.breaks; cancels = choice_out.cancels }
      | Some (next_store, term) ->
          let next_store = bind_or_write vc ctx ~is_spec next_store target target_ty term in
          {
            fallthrough = Some next_store;
            breaks = choice_out.breaks;
            cancels = choice_out.cancels;
          })
  | Assert_by_bit_vector { names; condition; code; _ } when not is_spec ->
      Spec_lower.lower_assert_by_bit_vector ~lower_block vc ctx store ~location
        ~origin:statement.origin ~names ~condition ~code
  | For
      {
        loop = { quantified = Some { quantifier; decides }; _ };
        iteration = Range { start; stop; inclusive };
        part;
        elements;
        bindings;
        body;
      }
    when is_spec ->
      Spec_lower.lower_spec_for_quantifier ~lower_statements ~lower_block vc ctx store ~quantifier
        ~decides ~start ~stop ~inclusive ~part ~elements ~bindings ~body
  | While { loop; condition; body; failed; compared } when not is_spec ->
      Loops.lower_while ~lower_statements ~lower_block vc ctx store ~loop ~condition ~body ~failed
        ~compared
  | For { loop; iteration; part; elements; bindings; body } when not is_spec ->
      For_loops.lower_for ~lower_statements ~lower_block vc ctx store ~loop ~iteration ~part
        ~elements ~bindings ~body
  | Fork { concurrent; branches; _ } when not is_spec ->
      Forks.lower_fork ~lower_statements ~havoc_provided_mut vc ctx store ~concurrent ~branches
  | Resume { winner; exits } when not is_spec ->
      Forks.lower_resume ~lower_statements vc ctx store ~winner ~exits
  | Provide { target; provided; body; _ } when not is_spec -> (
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
        let refreshed = havoc_places builder ctx next_store provided_mut in
        { refreshed with provided_blocks = store.provided_blocks }
      in
      let inner_exits : Places.exit_handlers =
        {
          on_return =
            (fun builder path s val_opt orig ->
              ctx.exits.on_return builder path (refresh builder s) val_opt orig);
          on_continue =
            (fun builder path s -> ctx.exits.on_continue builder path (refresh builder s));
          on_yield =
            (fun builder s mode term y orig ->
              ctx.exits.on_yield builder (refresh builder s) mode term y orig);
        }
      in
      let out =
        lower_block vc
          { ctx with provided_mut = provided_mut @ ctx.provided_mut; exits = inner_exits }
          (Store.push_provided store provided)
          body
      in
      let breaks =
        List.map
          (fun (exit_ : Places.exit) -> { exit_ with store = refresh vc exit_.store })
          out.breaks
      and cancels =
        List.map (fun (c : Places.cancel_exit) -> { c with store = refresh vc c.store }) out.cancels
      in
      match out.value with
      | None -> { Places.terminated with breaks; cancels }
      | Some (next_store, term) ->
          let next_store = Places.write_place vc ctx (refresh vc next_store) target term in
          { fallthrough = Some next_store; breaks; cancels })
  | Yield { mode; part } when not is_spec ->
      ctx.exits.on_yield vc store mode (eval_yielded vc ctx store part) part statement.origin;
      Places.terminated
  | Jump (Return returned) ->
      let value =
        match returned with
        | Some op ->
            let term = Places.read_operand vc ctx store op in
            (if not is_spec then
               let ty =
                 Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type op)
               in
               Callbacks.check_escaping_callback vc ctx store ~term ~fn_ty:ty);
            Some term
        | None -> Some (Logic.Apply (Logic.Symbol.Unit, []))
      in
      let popped, store = Store.pop_all_lends store in
      let store = if is_spec then store else Calls.finish_lends vc ctx store popped in
      ctx.exits.on_return vc ctx.path store value statement.origin;
      Places.terminated
  | Jump Break when not is_spec -> { Places.terminated with breaks = [ { path = []; store } ] }
  | Jump Continue when not is_spec ->
      ctx.exits.on_continue vc ctx.path store;
      Places.terminated
  | Jump (Cancel { winner; number; returned; _ }) when not is_spec ->
      Forks.lower_cancel ~havoc_provided_mut vc ctx store ~winner ~number ~returned
  | Jump Unreachable ->
      Vc.emit_assume vc (Logic.Boolean false);
      Places.terminated
  | Jump Written_unreachable ->
      if not is_spec then
        Vc.emit_assert vc (Vc.make_check location Unreachable_reached (Logic.Boolean false));
      Vc.emit_assume vc (Logic.Boolean false);
      Places.terminated
  | Jump Todo ->
      Vc.emit_note vc (Hole (ctx.source.key, Obligation.Node statement.origin));
      Places.terminated
  | _ -> Env.raise_unsupported Whole_definition Nonreturning_specification_call

let eval_spec ~in_axiom (spec_ctx : Spec.context) (formula : Mir.formula) : Vc.evaluated =
  let env = spec_ctx.runner.env in
  let expected_sort =
    Encoding.sort_of (Encoding.substitute_type env spec_ctx.substitution formula.type_)
  in
  let store : Store.t =
    {
      Store.empty with
      locals = spec_ctx.locals;
      types = spec_ctx.types;
      old_locals = spec_ctx.old_locals;
      visited = spec_ctx.visited;
    }
  in
  let returned = ref None in
  let ctx =
    Places.make_context spec_ctx.runner ~is_ghost:true
      ~spec:
        {
          in_axiom;
          result = spec_ctx.result;
          final_result = spec_ctx.final_result;
          binders = spec_ctx.binders;
          holds_when = spec_ctx.holds_when;
          evaluating_requires = spec_ctx.evaluating_requires;
          limiting = spec_ctx.limiting;
          expected_sort;
        }
      ~lambdas:(if Array.length formula.lambdas > 0 then formula.lambdas else spec_ctx.lambdas)
      ~exits:
        {
          Places.no_exits with
          on_return = (fun _ _ _ v _ -> Option.iter (fun term -> returned := Some term) v);
        }
      ~source:spec_ctx.source ~substitution:spec_ctx.substitution ~infos:formula.locals
  in
  let vc, out = Vc.build (fun builder -> lower_block builder ctx store formula.value) in
  let term =
    match (out.value, !returned) with
    | Some (_, term), _ | None, Some term -> term
    | None, None ->
        if expected_sort = Logic.Bool then Logic.Boolean true
        else Logic.Symbol (Symbols.fresh spec_ctx.runner.symbols "spec.none" expected_sort)
  in
  Vc.flatten_to_evaluated vc term

let make_runner ?induction_bound ?find_induction_premise ?check_spec_call env symbols : Spec.runner
    =
  { env; symbols; eval_spec; induction_bound; find_induction_premise; check_spec_call }

let lower_body vc (runner : Spec.runner) ~lambda_costs ~source ~substitution ~is_ghost
    ?(lambdas = [||]) ?charges ?(exits = Places.no_exits) ~termination (store : Store.t)
    (body : Mir.body) =
  let ctx =
    Places.make_context runner ~lambda_costs ~is_ghost ~lambdas ?charges ?termination ~exits ~source
      ~substitution ~infos:body.locals
  in
  ignore (lower_statements vc ctx store body.code.statements)

let eval_initializer (runner : Spec.runner) ~source ~substitution (code : Mir.t) =
  try
    let init_runner =
      { runner with induction_bound = None; find_induction_premise = None; check_spec_call = None }
    in
    let returned = ref None in
    let vc =
      Vc.build_block (fun builder ->
          lower_body builder init_runner ~lambda_costs:(Charges.create_lambda_costs ()) ~source
            ~substitution ~is_ghost:false ~lambdas:code.lambdas ~termination:None
            ~exits:
              {
                Places.no_exits with
                on_return = (fun _ _ _ v _ -> Option.iter (fun term -> returned := Some term) v);
              }
            Store.empty code.body)
    in
    Option.map (fun term -> Vc.flatten_to_evaluated vc term) !returned
  with Env.Unsupported _ -> None

let rec drop_parameter_branches parameter_symbols (term : Logic.term) =
  if not (Logic.mentions parameter_symbols term) then Some term
  else
    match term with
    | Logic.Operation (((Add | Subtract | Multiply | Negate) as op), args) ->
        let bounded = List.filter_map (drop_parameter_branches parameter_symbols) args in
        if List.length bounded = List.length args then Some (Logic.Operation (op, bounded))
        else None
    | Logic.Operation (Ite, [ _; left; right ]) -> (
        match
          ( drop_parameter_branches parameter_symbols left,
            drop_parameter_branches parameter_symbols right )
        with
        | Some left_b, Some right_b -> Some (Logic.larger left_b right_b)
        | _ -> None)
    | _ -> None

let eval_body_cost (runner : Spec.runner) metric path (signature : Types.signature) ~substitution
    ~self_type:_ =
  let env = runner.env in
  let has_mut =
    (match signature.receiver with Some (Language.Mode.Mut, _) -> true | _ -> false)
    || List.exists
         (fun (param : Types.parameter_info) -> param.mode = Language.Mode.Mut)
         signature.parameters
  in
  match
    ( has_mut || env.lookups.list_recursion_group path <> [],
      signature.output,
      Env.find_source env.lookups path,
      Mir.read_code env.lookups.mir path )
  with
  | false, Types.Returns declared_output, Some (source, _, _), Some { form = code; _ } -> (
      try
        let counter = Costs.make_operand_counter metric in
        let lambda_costs = Charges.create_lambda_costs () in
        let result_type = Encoding.substitute_type env substitution declared_output in
        let base_store, param_syms =
          List.fold_left
            (fun (store, syms) param_id ->
              match code.body.locals.(param_id) with
              | { kind = Source { local; _ }; type_; _ } ->
                  let ty = Encoding.substitute_type env substitution type_ in
                  let sym = Symbols.fresh runner.symbols "parameter" (Encoding.sort_of ty) in
                  (Store.bind store (Locals.Core_local local) ty (Logic.Symbol sym), sym :: syms)
              | { kind = Temporary | Lent _; _ } -> (store, syms))
            (Store.init_costs Store.empty [ (counter, []) ], [])
            code.body.parameters
        in
        let store = Store.snapshot_old base_store in
        let tracker =
          Charges.create_tracker runner ~lambda_costs ~substitution ~locals:store.locals
            ~promises:[] ~body:(Some code.body)
        in
        let spents = ref [] in
        let body_vc =
          Vc.build_block (fun builder ->
              Locals.iter
                (fun key term ->
                  Option.iter
                    (fun ty -> Vc.emit_assume builder (Validity_theory.make_valid_term env ty term))
                    (Locals.find_opt key store.types))
                store.locals;
              lower_body builder runner ~lambda_costs ~source ~substitution ~is_ghost:false
                ~lambdas:code.lambdas ~charges:tracker ~termination:None
                ~exits:
                  {
                    Places.no_exits with
                    on_return =
                      (fun _ _ ret_store result_opt _ ->
                        let raw = Store.lookup_spent ret_store counter in
                        let spent =
                          match (metric, result_opt) with
                          | Language.Metric.Time, Some res ->
                              Logic.add raw
                                (Potentials.compute_potential env runner.symbols result_type res)
                          | _ -> raw
                        in
                        spents := spent :: !spents);
                  }
                store code.body)
        in
        match !spents with
        | [] -> None
        | first :: rest ->
            let most = List.fold_left Logic.larger first rest in
            Option.map
              (fun bound ->
                let bound =
                  match counter.counting with
                  | Units -> Costs.reduce_constants bound
                  | At_most | Exactly -> bound
                in
                Vc.flatten_to_evaluated body_vc bound)
              (drop_parameter_branches param_syms most)
      with Env.Unsupported _ -> None)
  | _ -> None
