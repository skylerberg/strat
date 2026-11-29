let close_check_under_binder binder sort guard (check : Vc.check) =
  { check with goal = Logic.forall ([ (binder, sort) ], Logic.( ==> ) guard check.goal) }

let lift_quantified_assumptions binder sort domain match_term match_assumes body_assumes =
  let guard = Logic.( &&& ) domain match_term in
  let lift cond assumption =
    if Logic.mentions [ binder ] assumption then
      let trigger =
        match assumption with
        | Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) ->
            [ Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args) ]
        | _ -> []
      in
      Logic.forall ~trigger ([ (binder, sort) ], Logic.( ==> ) cond assumption)
    else assumption
  in
  List.map (lift domain) match_assumes @ List.map (lift guard) body_assumes

let with_spec_sort (ctx : Places.context) expected_sort =
  match ctx.spec with
  | Some spec -> { ctx with spec = Some { spec with expected_sort } }
  | None -> ctx

let with_path (ctx : Places.context) guard =
  if guard = Logic.Boolean true then ctx else { ctx with path = guard :: ctx.path }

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
          | Some op -> Places.read_operand vc ctx next_store op
          | None -> Logic.Apply (Logic.Symbol.Unit, [])
        in
        (next_store, term))
      out.fallthrough
  in
  { value; breaks = out.breaks; cancels = out.cancels }

and merge_two_arms vc ~condition (then_vc, (then_out : Places.block_outcome))
    (else_vc, (else_out : Places.block_outcome)) : Places.block_outcome =
  let not_cond = Logic.not_ condition in
  Vc.emit_branch vc
    [ { guard = condition; body = then_vc }; { guard = not_cond; body = else_vc } ];
  let breaks = Places.guard_exits condition then_out.breaks @ Places.guard_exits not_cond else_out.breaks
  and cancels =
    Places.guard_cancels condition then_out.cancels @ Places.guard_cancels not_cond else_out.cancels
  in
  let value =
    match (then_out.value, else_out.value) with
    | Some (s1, v1), Some (s2, v2) ->
        Some (Store.merge ~condition s1 s2, if v1 = v2 then v1 else Logic.ite condition v1 v2)
    | Some (s1, v1), None ->
        Vc.emit_guard vc condition;
        Some (s1, v1)
    | None, Some (s2, v2) ->
        Vc.emit_guard vc not_cond;
        Some (s2, v2)
    | None, None -> None
  in
  { value; breaks; cancels }

and lower_choice vc (ctx : Places.context) (store : Store.t) (choice : Mir.choice) :
    Places.block_outcome =
  match choice with
  | Conditional { condition; then_; else_ } -> (
      let cond_out = lower_block vc ctx store condition in
      match cond_out.value with
      | None -> { Places.empty_block_outcome with breaks = cond_out.breaks; cancels = cond_out.cancels }
      | Some (after_cond, cond_term) ->
          let not_cond = Logic.not_ cond_term in
          let then_arm =
            Vc.build (fun b -> lower_block b (with_path ctx cond_term) after_cond then_)
          in
          let else_arm =
            Vc.build (fun b -> lower_block b (with_path ctx not_cond) after_cond else_)
          in
          let merged = merge_two_arms vc ~condition:cond_term then_arm else_arm in
          {
            merged with
            breaks = cond_out.breaks @ merged.breaks;
            cancels = cond_out.cancels @ merged.cancels;
          })
  | Connective { connective; left; right } -> (
      let left_out = lower_block vc ctx store left in
      match left_out.value with
      | None -> { Places.empty_block_outcome with breaks = left_out.breaks; cancels = left_out.cancels }
      | Some (after_left, left_term) ->
          let eval_right_on =
            match connective with
            | Language.Connective.And | Implies -> left_term
            | Or -> Logic.not_ left_term
          in
          let short_value = Logic.Boolean (connective <> And) in
          let right_vc, right_out =
            Vc.build (fun b -> lower_block b (with_path ctx eval_right_on) after_left right)
          in
          let short_arm = ([], { Places.empty_block_outcome with value = Some (after_left, short_value) }) in
          let merged =
            match connective with
            | And | Implies -> merge_two_arms vc ~condition:left_term (right_vc, right_out) short_arm
            | Or -> merge_two_arms vc ~condition:left_term short_arm (right_vc, right_out)
          in
          let value =
            match (merged.value, right_out.value) with
            | Some (s, _), Some (_, right_term) ->
                let combined =
                  match connective with
                  | And -> Logic.( &&& ) left_term right_term
                  | Or -> Logic.( ||| ) left_term right_term
                  | Implies -> Logic.( ==> ) left_term right_term
                in
                Some (s, combined)
            | other, _ -> other
          in
          {
            value;
            breaks = left_out.breaks @ merged.breaks;
            cancels = left_out.cancels @ merged.cancels;
          })
  | Cases cases ->
      let rec lower_cases vc ctx s = function
        | [] ->
            Vc.emit_assume vc (Logic.Boolean false);
            Places.empty_block_outcome
        | [ { Mir.tests; guard = None; value } ] -> (
            let test_out = lower_block vc ctx s tests in
            match test_out.value with
            | None -> { Places.empty_block_outcome with breaks = test_out.breaks; cancels = test_out.cancels }
            | Some (after_test, test_term) ->
                Vc.emit_assume vc test_term;
                let val_out = lower_block vc ctx after_test value in
                {
                  val_out with
                  breaks = test_out.breaks @ val_out.breaks;
                  cancels = test_out.cancels @ val_out.cancels;
                })
        | { Mir.tests; guard; value } :: rest -> (
            let test_out = lower_block vc ctx s tests in
            match test_out.value with
            | None -> { Places.empty_block_outcome with breaks = test_out.breaks; cancels = test_out.cancels }
            | Some (after_test, test_term) ->
                let not_test = Logic.not_ test_term in
                let matched_arm =
                  Vc.build (fun b ->
                      let inner_ctx = with_path ctx test_term in
                      match guard with
                      | None -> lower_block b inner_ctx after_test value
                      | Some guard_block -> (
                          let g_out = lower_block b inner_ctx after_test guard_block in
                          match g_out.value with
                          | None -> { Places.empty_block_outcome with breaks = g_out.breaks; cancels = g_out.cancels }
                          | Some (after_guard, guard_term) ->
                              let val_arm =
                                Vc.build (fun vb ->
                                    lower_block vb (with_path inner_ctx guard_term) after_guard value)
                              in
                              let fall_arm =
                                Vc.build (fun fb ->
                                    lower_cases fb (with_path inner_ctx (Logic.not_ guard_term)) after_guard rest)
                              in
                              let merged = merge_two_arms b ~condition:guard_term val_arm fall_arm in
                              {
                                merged with
                                breaks = g_out.breaks @ merged.breaks;
                                cancels = g_out.cancels @ merged.cancels;
                              }))
                and unmatched_arm =
                  Vc.build (fun b -> lower_cases b (with_path ctx not_test) after_test rest)
                in
                let merged = merge_two_arms vc ~condition:test_term matched_arm unmatched_arm in
                {
                  merged with
                  breaks = test_out.breaks @ merged.breaks;
                  cancels = test_out.cancels @ merged.cancels;
                })
      in
      lower_cases vc ctx store cases

and eval_yielded vc (ctx : Places.context) (store : Store.t) (yielded : Mir.yielded) =
  let env = ctx.runner.env in
  match yielded with
  | Part operand -> Places.read_operand vc ctx store operand
  | Built { variant; fields; type_ } -> (
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      let field_terms = List.map (fun (n, sub) -> (n, eval_yielded vc ctx store sub)) fields in
      match Encoding.find_constructors env ty with
      | Some shape ->
          let shaped = Option.value (List.assoc_opt variant shape) ~default:[] in
          let args =
            List.map
              (fun (n, _) ->
                match List.assoc_opt n field_terms with
                | Some t -> t
                | None -> Env.raise_bug "a yielded construction of %s without field %s" (Types.show ty) n)
              shaped
          in
          Logic.Apply (Encoding.make_constructor_symbol ty variant, args)
      | None -> Logic.Symbol (Symbols.fresh ctx.runner.symbols "yielded" (Encoding.sort_of ty)))

and havoc_provided_mut vc (ctx : Places.context) (store : Store.t) =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  List.fold_left
    (fun store place ->
      let ty = Encoding.compute_place_type env ctx.substitution ctx.infos place in
      let fresh = Logic.Symbol (Symbols.fresh symbols "provided.mut" (Encoding.sort_of ty)) in
      Vc.emit_assume vc (Validity_theory.make_valid_term env ty fresh);
      Store.note_valid (Places.write_place vc ctx store place fresh) ty fresh)
    store ctx.provided_mut

and prepare_call vc (ctx : Places.context) (store : Store.t) ~lends (call : Mir.call) =
  let env = ctx.runner.env and is_spec = Option.is_some ctx.spec in
  let callee = Callee.resolve env ctx.substitution call.callee.target ~lends ~uses:call.callee.uses in
  let is_recursive =
    match callee.target with
    | Callee.Definition def -> Env.is_in_recursion_group env def.path
    | Function_value | Intrinsic _ -> false
  in
  let store, passed_args =
    List.fold_left
      (fun (s, acc) (position, (arg : Mir.argument)) ->
        let term = Places.read_operand vc ctx s arg.value in
        let s = if is_spec then s else Places.record_operand_accesses vc ctx s arg.value in
        let declared_type =
          Encoding.substitute_declared_type env ctx.substitution (Mir.extract_operand_type arg.value)
        in
        let type_ = Types.erase_views declared_type in
        let place =
          match arg.value with
          | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> Some place
          | Immediate _ -> None
        in
        (s, { Store.position; mode = arg.mode; place; type_; declared_type; term } :: acc))
      (store, [])
      (List.mapi (fun i a -> (i, a)) call.arguments)
  in
  let passed_args = List.rev passed_args in
  let arg_origins = List.map (fun (a : Mir.argument) -> Places.find_operand_origin a.value) call.arguments in
  (store, callee, is_recursive, passed_args, arg_origins)

and eval_spec_block (ctx : Places.context) (store : Store.t) ~expected_sort (block : Mir.block) :
    Vc.evaluated =
  let vc, out = Vc.build (fun b -> lower_block b (with_spec_sort ctx expected_sort) store block) in
  let term =
    match out.value with
    | Some (_, t) -> t
    | None -> Logic.Symbol (Symbols.fresh ctx.runner.symbols "spec.none" expected_sort)
  in
  Vc.flatten_to_evaluated vc term

and eval_quantifier vc (ctx : Places.context) (store : Store.t) (spec : Places.spec_state)
    ~quantifier ~range ~parameter ~matches ~body =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let param_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(parameter).type_ in
  let sort = Encoding.sort_of param_ty in
  let binder_label =
    if (not spec.in_axiom) && Env.is_home env ctx.source then "written.quant" else "axiom.quant"
  in
  let binder = Symbols.fresh_name symbols binder_label in
  let binder_term = Logic.Symbol binder in
  let domain =
    match range with
    | Mir.Over_type ty ->
        let sub_ty = Encoding.substitute_type env ctx.substitution ty in
        Logic.( &&& ) (Encoding.make_in_range sub_ty binder_term)
          (Validity_theory.make_valid_term env sub_ty binder_term)
    | Mir.Over_range { start; stop; inclusive } ->
        Encoding.make_in_values param_ty binder_term
          ~low:(Places.read_operand vc ctx store start)
          ~high:(Places.read_operand vc ctx store stop)
          ~inclusive
  in
  let inner_ctx =
    { ctx with spec = Some { spec with binders = (binder, sort, domain) :: spec.binders } }
  in
  let inner_store = Store.bind store (Locals.make_key ctx.infos parameter) param_ty binder_term in
  let match_ev = eval_spec_block inner_ctx inner_store ~expected_sort:Logic.Bool matches in
  let body_ev = eval_spec_block inner_ctx inner_store ~expected_sort:Logic.Bool body in
  let body_term =
    match quantifier with
    | Language.Quantifier.Forall -> Logic.( ==> ) (Logic.( &&& ) domain match_ev.term) body_ev.term
    | Exists -> Logic.( &&& ) (Logic.( &&& ) domain match_ev.term) body_ev.term
  in
  let formula =
    match quantifier with
    | Forall -> Logic.forall ([ (binder, sort) ], body_term)
    | Exists -> Logic.Exists ([ (binder, sort) ], body_term)
  in
  Vc.emit_notes vc (match_ev.notes @ body_ev.notes);
  Vc.emit_asserts vc
    (List.map (close_check_under_binder binder sort domain) match_ev.checks
    @ List.map
        (close_check_under_binder binder sort
           (Logic.conjunction (domain :: match_ev.term :: match_ev.assumptions)))
        body_ev.checks);
  Vc.emit_assumes vc
    (lift_quantified_assumptions binder sort domain match_ev.term match_ev.assumptions
       body_ev.assumptions);
  formula

and build_canonical_lambda vc (ctx : Places.context) ~(lambda_body : Mir.body) ~captures ~result_type
    =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let param_binders =
    List.mapi
      (fun index param_local ->
        let ty = Encoding.substitute_type env ctx.substitution lambda_body.locals.(param_local).type_ in
        (param_local, ty, Symbols.make_variable "lam.arg" ~numbers:[ index ], Encoding.sort_of ty))
      lambda_body.parameters
  in
  let lam_store =
    List.fold_left
      (fun s (cap_local, cap_ty, cap_term) -> Store.bind s (Locals.Core_local cap_local) cap_ty cap_term)
      Store.empty captures
  in
  let lam_store =
    List.fold_left
      (fun s (param_local, ty, sym, _) ->
        Store.bind s (Locals.make_key lambda_body.locals param_local) ty (Logic.Symbol sym))
      lam_store param_binders
  in
  let out_sort =
    match result_type with
    | Types.Function { output; _ } -> Encoding.sort_of output
    | _ -> Encoding.sort_of result_type
  in
  let returned = ref None in
  let lam_ctx : Places.context =
    {
      ctx with
      is_ghost = true;
      spec =
        Some
          {
            in_axiom = false;
            result = None;
            final_result = None;
            binders =
              List.map
                (fun (_, ty, sym, sort) ->
                  (sym, sort, Validity_theory.make_valid_term env ty (Logic.Symbol sym)))
                param_binders;
            holds_when = [];
            evaluating_requires = [];
            limiting = [];
            expected_sort = out_sort;
          };
      charges = None;
      termination = None;
      infos = lambda_body.locals;
      provided_mut = [];
      path = [];
      exits =
        {
          Places.no_exits with
          on_return = (fun _ _ value _ -> Option.iter (fun t -> returned := Some t) value);
        };
    }
  in
  let body_vc, _ = Vc.build (fun b -> lower_statements b lam_ctx lam_store lambda_body.code.statements) in
  match !returned with
  | None -> Env.raise_unsupported Whole_definition Unreadable_function_value
  | Some body_term ->
      let ev = Vc.flatten_to_evaluated body_vc body_term in
      Vc.emit_notes vc ev.notes;
      let sorts = List.map (fun (_, _, _, s) -> s) param_binders @ [ out_sort ] in
      let lam_sym = Logic.Symbol.Lambda { sorts; definition = body_term } in
      Symbols.declare symbols (Logic.Constant (lam_sym, Encoding.sort_of result_type));
      let lam_val = Logic.Symbol lam_sym in
      let binders = List.map (fun (_, _, sym, s) -> (sym, s)) param_binders in
      let arg_terms = List.map (fun (sym, _) -> Logic.Symbol sym) binders in
      let applied = Logic.Apply (Logic.Symbol.Apply sorts, lam_val :: arg_terms) in
      Vc.emit_assume vc (Logic.forall ~trigger:[ applied ] (binders, Logic.equal applied body_term));
      lam_val

and lower_statement vc (ctx : Places.context) (store : Store.t) (statement : Mir.statement) :
    Places.outcome =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let is_spec = Option.is_some ctx.spec in
  let location = Env.locate env ctx.source statement.origin in
  let store =
    if is_spec || ctx.is_ghost then store
    else
      match statement.kind with
      | Basic (Assign _ | Call _ | Lend _ | Assert _ | Echo _)
      | Choose _ | While _ | For _ | Fork _ | Provide _ | Resume _ | Yield _ | Jump _ ->
          Charges.spend_step store
      | Basic (Live _ | Dead _ | Loan_start _ | Loan_end _ | Ghost_assert _ | Proof _ | Evaluated_assert _)
      | Assert_by_bit_vector _ ->
          store
  in
  match statement.kind with
  | Basic (Assign { target = { root = Local local; projections = [] }; value = Specification (Quantified { quantifier; range; parameter; matches; body }) })
    when is_spec ->
      let formula =
        eval_quantifier vc ctx store (Option.get ctx.spec) ~quantifier ~range ~parameter ~matches
          ~body
      in
      Places.continue_with (Store.bind store (Locals.make_key ctx.infos local) Types.bool formula)
  | Basic (Assign { target = { root = Local local; projections = [] }; value = Operand (Borrow { place; mode = Mut; _ }) })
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
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let eval_captures =
        List.map
          (fun (cap : Mir.capture) ->
            let term = Places.read_place vc ctx store cap.place in
            let ty = Encoding.substitute_type env ctx.substitution cap.type_ in
            (cap.local, ty, term, Store.is_known_valid store ty term))
          captures
      in
      let lam_term =
        let canonical =
          if body_index < Array.length ctx.lambdas then
            let lambda_body = ctx.lambdas.(body_index) in
            match result_type with
            | Types.Function { uses; inputs; _ }
              when lambda_body.is_functional
                   && Env.remove_panic uses = Types.no_capabilities
                   && List.for_all (fun (mode, _) -> mode <> Language.Mode.Mut) inputs -> (
                try
                  let cap_vals = List.map (fun (l, ty, t, _) -> (l, ty, t)) eval_captures in
                  Some (build_canonical_lambda vc ctx ~lambda_body ~captures:cap_vals ~result_type)
                with Env.Unsupported _ -> None)
            | _ -> None
          else None
        in
        match canonical with
        | Some t -> t
        | None -> Logic.Symbol (Symbols.fresh symbols "lambda" (Encoding.sort_of result_type))
      in
      let store = Places.write_place vc ctx store target lam_term in
      let store =
        match target with
        | { root = Local local; projections = [] } ->
            Store.record_callable store (Locals.make_key ctx.infos local)
              (Lambda_body { body = body_index; captures = eval_captures; type_ = result_type })
        | _ -> store
      in
      if (not is_spec) && not is_argument then
        Lambdas.verify_lambda ~lower_statements vc ctx store ~body_index ~captures:eval_captures
          ~lam_ty:result_type ~lam_term ~cb_opt:None ~lam_origin:statement.origin;
      Places.continue_with store
  | Basic (Assign { target; value = Function_value { path; instantiation; is_argument } as rvalue }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let store, fn_val = Places.lower_rvalue vc ctx store rvalue ~origin:statement.origin ~result_type in
      let store = Places.write_place vc ctx store target fn_val in
      let store =
        match target with
        | { root = Local local; projections = [] } ->
            Store.record_callable store (Locals.make_key ctx.infos local)
              (Named_function { path; instantiation; type_ = result_type })
        | _ -> store
      in
      if (not is_spec) && not is_argument then
        Lambdas.verify_function_ref vc ctx ~path ~instantiation ~fn_ty:result_type ~fn_val
          ~cb_opt:None ~origin:statement.origin;
      Places.continue_with store
  | Basic (Assign { target; value }) ->
      let from = if is_spec then Some ctx.source.definition else None in
      let result_type = Encoding.compute_place_type ?from env ctx.substitution ctx.infos target in
      let store, term = Places.lower_rvalue vc ctx store value ~origin:statement.origin ~result_type in
      let store =
        match (target, is_spec) with
        | { root = Local local; projections = [] }, true ->
            Store.bind store (Locals.make_key ctx.infos local) result_type term
        | _ -> Places.write_place vc ctx store target term
      in
      Places.continue_with store
  | Basic (Call { destination; call }) ->
      let store, callee, is_recursive, passed_args, arg_origins =
        prepare_call vc ctx store ~lends:None call
      in
      let from = if is_spec then Some ctx.source.definition else None in
      let declared_result_type =
        match destination with
        | Some place -> Encoding.compute_place_type ?from env ctx.substitution ctx.infos place
        | None -> Types.unit
      in
      let result_type = Types.erase_views declared_result_type in
      if is_spec then
        Option.iter
          (fun check_call ->
            let args = List.map (fun (a : Store.passed_arg) -> (a.position, a.type_, a.term)) passed_args in
            Vc.emit_asserts vc (check_call ~origin:statement.origin callee args))
          ctx.runner.check_spec_call
      else (
        Option.iter
          (fun term ->
            let entries = List.map (fun (a : Store.passed_arg) -> (a.position, a.term)) passed_args in
            Vc.emit_block vc (Termination.check_call term ~origin:statement.origin callee entries))
          ctx.termination;
        Lambdas.verify_callback_arguments ~lower_statements vc ctx store callee passed_args
          ~arg_origins ~call_origin:statement.origin);
      let store, result =
        match call.callee.target with
        | Indirect callee_op ->
            let callee_term = Places.read_operand vc ctx store callee_op in
            let fn_ty = Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type callee_op) in
            let callee_place =
              match callee_op with
              | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> Some place
              | Immediate _ -> None
            in
            Lambdas.lower_indirect_call vc ctx store ~callee ~callee_place ~callee_term ~fn_ty
              ~values:passed_args ~origin:statement.origin ~result_type ~declared_result_type
        | _ ->
            Calls.apply vc ctx ~is_recursive ~arg_origins store ~origin:statement.origin ~result_type
              ~declared_result_type callee passed_args
      in
      let store =
        if (not is_spec) && ctx.provided_mut <> [] && callee.uses <> Types.no_capabilities then
          havoc_provided_mut vc ctx store
        else store
      in
      let store =
        match destination with
        | Some { root = Local local; projections = [] } when is_spec ->
            Store.bind store (Locals.make_key ctx.infos local) result_type result
        | Some place -> Places.write_place vc ctx store place result
        | None -> store
      in
      Places.continue_with store
  | Basic (Lend { part; call }) ->
      let mode =
        match ctx.infos.(part).kind with Lent m | Source { mode = m; _ } -> m | Temporary -> Read
      in
      let store, callee, is_recursive, passed_args, _ =
        prepare_call vc ctx store ~lends:(Some mode) call
      in
      if not is_spec then
        Option.iter
          (fun term ->
            let entries = List.map (fun (a : Store.passed_arg) -> (a.position, a.term)) passed_args in
            Vc.emit_block vc (Termination.check_call term ~origin:statement.origin callee entries))
          ctx.termination;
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
  | Basic (Loan_start { loan; borrowed; _ }) ->
      let store =
        match borrowed with
        | Use { place = { root = Local local; projections = [] }; _ }
        | Borrow { place = { root = Local local; projections = [] }; _ }
        | Take { place = { root = Local local; projections = [] }; _ } ->
            Store.attach_loan store loan (Locals.make_key ctx.infos local)
        | _ -> store
      in
      Places.continue_with store
  | Basic (Loan_end loans) ->
      let popped, store = Store.pop_lends_for_loans store loans in
      Places.continue_with (Calls.finish_lends vc ctx store popped)
  | Basic (Dead locals) when not is_spec ->
      let keys = List.map (Locals.make_key ctx.infos) locals in
      let popped, store = Store.pop_lends_for_locals store keys in
      let store = Calls.finish_lends vc ctx store popped in
      let forgotten =
        List.filter_map
          (fun local ->
            let key = Locals.make_key ctx.infos local in
            if Locals.mem key store.locals then
              Some (key, Encoding.substitute_declared_type env ctx.substitution ctx.infos.(local).type_)
            else None)
          locals
      in
      let store =
        match ctx.charges with
        | Some tracker when not ctx.is_ghost -> Charges.spend_forgotten tracker forgotten ~before:store ~after:store
        | _ -> store
      in
      Places.continue_with (Store.remove_locals store keys)
  | Basic (Live _ | Dead _ | Echo _) -> Places.continue_with store
  | Basic (Assert operand) when not is_spec ->
      let cond = Places.read_operand vc ctx store operand in
      if not (Types.may_use (Built_in Panic) env.available) then
        Vc.emit_assert vc
          (Vc.make_check location (Assertion_may_fail { clause = Env.quote ctx.source statement.origin }) cond);
      Vc.emit_assume vc cond;
      Places.continue_with store
  | Basic (Ghost_assert { condition; by_bit_vector }) when not is_spec ->
      let ev =
        Spec.eval
          (Store.to_spec_context ctx.runner ~source:ctx.source ~substitution:ctx.substitution
             ~holds_when:condition.holds_when store)
          condition
      in
      Vc.emit_evaluated vc ev;
      Vc.emit_assert vc
        (Vc.make_check ~is_bit_vector:by_bit_vector ~holds_when:condition.holds_when location
           (Assertion_may_fail { clause = Env.quote ctx.source condition.origin })
           ev.term);
      Vc.emit_assume vc ev.term;
      Places.continue_with store
  | Basic (Proof mir) when not is_spec ->
      Vc.emit_scope vc (fun inner ->
          let proof_ctx =
            {
              ctx with
              is_ghost = true;
              charges = None;
              termination = None;
              infos = mir.body.locals;
              lambdas = mir.lambdas;
              exits = Places.no_exits;
            }
          in
          ignore (lower_statements inner proof_ctx store mir.body.code.statements));
      Places.continue_with store
  | Basic (Evaluated_assert mir) when not is_spec ->
      let idx =
        let cond_index = ref 0 in
        ignore (mir, cond_index);
        0
      in
      let eval_sym = Logic.Symbol.Evaluated (Assertion { definition = env.current; condition = idx }) in
      Symbols.declare symbols (Logic.Constant (eval_sym, Logic.Bool));
      let eval_term = Logic.Symbol eval_sym in
      Vc.emit_assert vc
        (Vc.make_check ~is_proven_by_evaluation:true location
           (Assertion_may_fail { clause = Env.quote ctx.source statement.origin })
           eval_term);
      Vc.emit_assume vc eval_term;
      Places.continue_with store
  | Basic (Assert _ | Ghost_assert _ | Proof _ | Evaluated_assert _) -> Places.continue_with store
  | Choose { target; choice } -> (
      let from = if is_spec then Some ctx.source.definition else None in
      let target_ty = Encoding.compute_place_type ?from env ctx.substitution ctx.infos target in
      let choice_out = lower_choice vc (with_spec_sort ctx (Encoding.sort_of target_ty)) store choice in
      match choice_out.value with
      | None ->
          if is_spec then Env.raise_unsupported Whole_definition Nonreturning_specification_call
          else { Places.terminated with breaks = choice_out.breaks; cancels = choice_out.cancels }
      | Some (next_store, term) ->
          let next_store =
            match (target, is_spec) with
            | { root = Local local; projections = [] }, true ->
                Store.bind next_store (Locals.make_key ctx.infos local) target_ty term
            | _ -> Places.write_place vc ctx next_store target term
          in
          { fallthrough = Some next_store; breaks = choice_out.breaks; cancels = choice_out.cancels })
  | Assert_by_bit_vector { condition; code; _ } when not is_spec ->
      let out = lower_block vc ctx store code in
      Option.iter
        (fun (s, _) ->
          let cond = Places.read_operand vc ctx s condition in
          Vc.emit_assert vc
            (Vc.make_check ~is_bit_vector:true location
               (Assertion_may_fail { clause = Env.quote ctx.source statement.origin })
               cond);
          Vc.emit_assume vc cond)
        out.value;
      { fallthrough = Option.map fst out.value; breaks = out.breaks; cancels = out.cancels }
  | For { loop = { quantified = Some { quantifier; decides }; _ }; iteration = Range { start; stop; inclusive }; part; elements; bindings; body }
    when is_spec ->
      let spec = Option.get ctx.spec in
      let start_ev = Vc.flatten_to_evaluated (Vc.build_block (fun _ -> ())) (Places.read_operand vc ctx store start) in
      let stop_ev =
        match elements with
        | Some { count; _ } -> eval_spec_block ctx store ~expected_sort:Logic.Int count
        | None -> Vc.pure (Places.read_operand vc ctx store stop)
      in
      let part_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(part).type_ in
      let binder_label =
        if (not spec.in_axiom) && Env.is_home env ctx.source then "written.quant" else "axiom.quant"
      in
      let binder = Symbols.fresh_name symbols binder_label in
      let sort = Encoding.sort_of part_ty in
      let binder_term = Logic.Symbol binder in
      let domain =
        Encoding.make_in_values part_ty binder_term ~low:start_ev.term ~high:stop_ev.term ~inclusive
      in
      let inner_ctx = { ctx with spec = Some { spec with binders = (binder, sort, domain) :: spec.binders } } in
      let inner_store = Store.bind store (Locals.make_key ctx.infos part) part_ty binder_term in
      let bind_vc, bind_out = Vc.build (fun b -> lower_statements b inner_ctx inner_store bindings.statements) in
      let after_bind = Option.value bind_out.fallthrough ~default:inner_store in
      let body_vc, body_out = Vc.build (fun b -> lower_statements b inner_ctx after_bind body.statements) in
      let after_body = Option.value body_out.fallthrough ~default:after_bind in
      let bind_ev = Vc.flatten_to_evaluated bind_vc (Logic.Boolean true)
      and body_ev = Vc.flatten_to_evaluated body_vc (Logic.Boolean true) in
      let decides_key = Locals.make_key ctx.infos decides in
      let holds =
        Option.value (Locals.find_opt decides_key after_body.locals)
          ~default:(Logic.Boolean (quantifier = Forall))
      in
      let formula =
        match quantifier with
        | Forall -> Logic.forall ([ (binder, sort) ], Logic.( ==> ) domain holds)
        | Exists -> Logic.Exists ([ (binder, sort) ], Logic.( &&& ) domain holds)
      in
      Vc.emit_notes vc (stop_ev.notes @ bind_ev.notes @ body_ev.notes);
      Vc.emit_asserts vc
        (stop_ev.checks
        @ List.map (close_check_under_binder binder sort (Logic.conjunction (stop_ev.assumptions @ [ domain ]))) bind_ev.checks
        @ List.map (close_check_under_binder binder sort (Logic.conjunction (stop_ev.assumptions @ (domain :: bind_ev.assumptions)))) body_ev.checks);
      Vc.emit_assumes vc
        (stop_ev.assumptions
        @ lift_quantified_assumptions binder sort domain (Logic.Boolean true) bind_ev.assumptions body_ev.assumptions);
      Places.continue_with (Store.bind store decides_key Types.bool formula)
  | While { loop; condition; body; failed; compared } when not is_spec ->
      Loops.lower_while ~lower_statements ~lower_block vc ctx store ~loop ~condition ~body ~failed
        ~compared
  | For { loop; iteration; part; elements; bindings; body } when not is_spec ->
      Loops.lower_for ~lower_statements ~lower_block vc ctx store ~loop ~iteration ~part ~elements
        ~bindings ~body
  | Fork { concurrent; branches; _ } when not is_spec ->
      Forks.lower_fork ~lower_statements ~havoc_provided_mut vc ctx store ~concurrent ~branches
  | Resume { winner; exits } when not is_spec ->
      Forks.lower_resume ~lower_statements vc ctx store ~winner ~exits
  | Provide { target; provided; body; _ } when not is_spec -> (
      let provided_mut =
        List.filter_map
          (fun (p : Mir.provided) ->
            if p.mode = Mut then
              match p.value with Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> Some place | Immediate _ -> None
            else None)
          provided
      in
      let inner_ctx = { ctx with provided_mut = provided_mut @ ctx.provided_mut } in
      let out = lower_block vc inner_ctx (Store.push_provided store provided) body in
      match out.value with
      | None -> { Places.terminated with breaks = out.breaks; cancels = out.cancels }
      | Some (next_store, term) ->
          let next_store =
            { next_store with provided_blocks = store.provided_blocks }
          in
          let next_store = Places.write_place vc ctx next_store target term in
          { fallthrough = Some next_store; breaks = out.breaks; cancels = out.cancels })
  | Yield { mode; part } when not is_spec ->
      let yielded_term = eval_yielded vc ctx store part in
      ctx.exits.on_yield vc store mode yielded_term part statement.origin;
      Places.terminated
  | Jump (Return returned) ->
      let value =
        match returned with
        | Some op -> Some (Places.read_operand vc ctx store op)
        | None -> Some (Logic.Apply (Logic.Symbol.Unit, []))
      in
      let popped, store = Store.pop_all_lends store in
      let store = if is_spec then store else Calls.finish_lends vc ctx store popped in
      ctx.exits.on_return vc store value statement.origin;
      Places.terminated
  | Jump Break when not is_spec ->
      { Places.terminated with breaks = [ { path = []; store } ] }
  | Jump Continue when not is_spec ->
      ctx.exits.on_continue vc ctx.path store;
      Places.terminated
  | Jump (Cancel { winner; number; returned; _ }) when not is_spec ->
      Forks.lower_cancel ~havoc_provided_mut vc ctx store ~winner ~number ~returned
  | Jump Unreachable ->
      Vc.emit_assume vc (Logic.Boolean false);
      Places.terminated
  | Jump Written_unreachable ->
      if (not is_spec) && not (Types.may_use (Built_in Panic) env.available) then
        Vc.emit_assert vc (Vc.make_check location Unreachable_reached (Logic.Boolean false));
      Vc.emit_assume vc (Logic.Boolean false);
      Places.terminated
  | Jump Todo ->
      Vc.emit_note vc (Hole (ctx.source.key, Obligation.Node statement.origin));
      Places.terminated
  | _ -> Env.raise_unsupported Whole_definition Nonreturning_specification_call

let eval_spec ~in_axiom (spec_ctx : Spec.context) (formula : Mir.formula) : Vc.evaluated =
  let env = spec_ctx.runner.env in
  let expected_sort = Encoding.sort_of (Encoding.substitute_type env spec_ctx.substitution formula.type_) in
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
  let ctx : Places.context =
    {
      runner = spec_ctx.runner;
      lambda_costs = Charges.create_lambda_costs ();
      source = spec_ctx.source;
      substitution = spec_ctx.substitution;
      is_ghost = true;
      spec =
        Some
          {
            in_axiom;
            result = spec_ctx.result;
            final_result = spec_ctx.final_result;
            binders = spec_ctx.binders;
            holds_when = spec_ctx.holds_when;
            evaluating_requires = spec_ctx.evaluating_requires;
            limiting = spec_ctx.limiting;
            expected_sort;
          };
      lambdas = if Array.length formula.lambdas > 0 then formula.lambdas else spec_ctx.lambdas;
      callbacks = [];
      charges = None;
      termination = None;
      infos = formula.locals;
      provided_mut = [];
      path = [];
      exits =
        {
          Places.no_exits with
          on_return = (fun _ _ v _ -> Option.iter (fun t -> returned := Some t) v);
        };
    }
  in
  let vc, out = Vc.build (fun b -> lower_block b ctx store formula.value) in
  let term =
    match (out.value, !returned) with
    | Some (_, t), _ | None, Some t -> t
    | None, None -> Logic.Symbol (Symbols.fresh spec_ctx.runner.symbols "spec.none" expected_sort)
  in
  Vc.flatten_to_evaluated vc term

let make_runner ?induction_bound ?find_induction_premise ?check_spec_call env symbols : Spec.runner =
  { env; symbols; eval_spec; induction_bound; find_induction_premise; check_spec_call }

let lower_body vc (runner : Spec.runner) ~lambda_costs ~source ~substitution ~is_ghost
    ?(lambdas = [||]) ?(callbacks = []) ?charges ?(exits = Places.no_exits) ~termination
    (store : Store.t) (body : Mir.body) =
  let ctx : Places.context =
    {
      runner;
      lambda_costs;
      source;
      substitution;
      is_ghost;
      spec = None;
      lambdas;
      callbacks;
      charges;
      termination;
      infos = body.locals;
      provided_mut = [];
      path = [];
      exits;
    }
  in
  ignore (lower_statements vc ctx store body.code.statements)

let eval_initializer (runner : Spec.runner) ~source ~substitution (code : Mir.t) =
  try
    let returned = ref None in
    let vc =
      Vc.build_block (fun b ->
          lower_body b runner ~lambda_costs:(Charges.create_lambda_costs ()) ~source ~substitution
            ~is_ghost:true ~lambdas:code.lambdas ~termination:None
            ~exits:
              {
                Places.no_exits with
                on_return = (fun _ _ v _ -> Option.iter (fun t -> returned := Some t) v);
              }
            Store.empty code.body)
    in
    Option.map (fun term -> (term, Vc.collect_assumptions vc)) !returned
  with Env.Unsupported _ -> None

let eval_body_cost (runner : Spec.runner) metric path ~substitution ~self_type =
  let env = runner.env in
  match (Env.find_source env.lookups path, Mir.read_code env.lookups.mir path) with
  | Some (source, _, _), Some { form = code; _ } -> (
      try
        let counter = Costs.make_operand_counter metric in
        let lambda_costs = Charges.create_lambda_costs () in
        let store = Store.init_costs Store.empty [ (counter, []) ] in
        let tracker =
          Charges.create_tracker runner ~lambda_costs ~substitution ~locals:store.locals ~promises:[]
            ~body:(Some code.body)
        in
        let spents = ref [] in
        let mark = Symbols.mark runner.symbols in
        let vc =
          Vc.build_block (fun b ->
              lower_body b runner ~lambda_costs ~source ~substitution ~is_ghost:false
                ~lambdas:code.lambdas ~charges:tracker ~termination:None
                ~exits:
                  {
                    Places.no_exits with
                    on_return = (fun _ s _ _ -> spents := Store.lookup_spent s counter :: !spents);
                  }
                store code.body)
        in
        let _ = self_type in
        match !spents with
        | [] -> None
        | first :: rest ->
            let most = List.fold_left Logic.larger first rest in
            Costs.find_cost_bound ~varies:(Symbols.mentions_fresh_since mark)
              ~facts:(Vc.collect_assumptions vc) most
      with Env.Unsupported _ -> None)
  | _ -> None
