let is_test (env : Env.t) = match env.current with Path.Test _ -> true | _ -> false

let emit_bit_vector_check vc (ctx : Places.context) ~location ~origin ?(holds_when = []) ~named
    eval_isolated =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  if not (is_test env) then
    let iso_store, range_facts =
      List.fold_left
        (fun (iso_store, facts) (local, declared_ty) ->
          let ty = Encoding.substitute_type env ctx.substitution declared_ty in
          let sym = Logic.Symbol (Symbols.fresh symbols "asserted" (Encoding.sort_of ty)) in
          let bound = Store.bind iso_store (Locals.Core_local local) ty sym in
          ({ bound with old_locals = bound.locals }, Encoding.make_in_range ty sym :: facts))
        (Store.empty, []) named
    in
    let iso_vc, iso_goal = Vc.build (fun b -> eval_isolated b iso_store) in
    let iso_facts = List.rev range_facts @ Vc.collect_assumptions iso_vc in
    let cited = if not (Env.is_home env ctx.source) then Some (ctx.source.key, origin) else None in
    Vc.emit_assert vc
      (Vc.make_check ?cited ~is_bit_vector:true ~isolated:iso_facts ~holds_when location
         (Bit_vector_assertion_may_fail { clause = Env.quote ctx.source origin })
         iso_goal)

let close_check_under_binder binder sort guard (check : Vc.check) =
  { check with goal = Logic.forall ([ (binder, sort) ], Logic.( ==> ) guard check.goal) }

let has_binder_application binder term =
  Logic.exists_subterm
    (function Logic.Apply (_, args) -> List.exists (Logic.mentions [ binder ]) args | _ -> false)
    term

let lift_quantified_assumptions binder sort domain match_term match_assumes body_assumes =
  let guard = Logic.( &&& ) domain match_term in
  let lift cond assumption =
    if not (Logic.mentions [ binder ] assumption) then Some assumption
    else
      match assumption with
      | Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) ->
          let trigger = [ Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args) ] in
          Some (Logic.forall ~trigger ([ (binder, sort) ], Logic.( ==> ) cond assumption))
      | Logic.Operation (Implies, [ _; conclusion ]) when not (Logic.mentions [ binder ] conclusion) ->
          None
      | _ when has_binder_application binder assumption ->
          Some (Logic.forall ([ (binder, sort) ], Logic.( ==> ) cond assumption))
      | _ -> None
  in
  List.filter_map (lift domain) match_assumes @ List.filter_map (lift guard) body_assumes

let with_spec_sort (ctx : Places.context) expected_sort =
  match ctx.spec with
  | Some spec -> { ctx with spec = Some { spec with expected_sort } }
  | None -> ctx

let with_path (ctx : Places.context) guard =
  if guard = Logic.Boolean true then ctx else { ctx with path = guard :: ctx.path }

let prepend_exits (outer : Places.block_outcome) (inner : Places.block_outcome) :
    Places.block_outcome =
  {
    value = inner.value;
    breaks = outer.breaks @ inner.breaks;
    cancels = outer.cancels @ inner.cancels;
  }

let empty_spec_state expected_sort : Places.spec_state =
  {
    in_axiom = false;
    result = None;
    final_result = None;
    binders = [];
    holds_when = [];
    evaluating_requires = [];
    limiting = [];
    expected_sort;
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
              if Option.is_none ctx.spec then (
                let ty = Encoding.substitute_type ctx.runner.env ctx.substitution (Mir.extract_operand_type op) in
                Lambdas.check_escaping_callback vc ctx next_store ~term ~fn_ty:ty);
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
  Vc.emit_branch vc
    [ { guard = condition; body = then_vc }; { guard = not_cond; body = else_vc } ];
  let breaks = Places.guard_exits condition then_out.breaks @ Places.guard_exits not_cond else_out.breaks
  and cancels =
    Places.guard_cancels condition then_out.cancels @ Places.guard_cancels not_cond else_out.cancels
  in
  let value =
    match (then_out.value, else_out.value) with
    | Some (s1, v1), Some (s2, v2) ->
        let merged_store =
          if Option.is_none ctx.spec && ctx.bound_vars = [] then
            Store.merge ~vc ~symbols:ctx.runner.symbols ~condition s1 s2
          else Store.merge ~condition s1 s2
        in
        Some (merged_store, if v1 = v2 then v1 else Logic.ite condition v1 v2)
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
  let bind_block vc ctx s block k =
    let out = lower_block vc ctx s block in
    match out.value with
    | None -> { Places.empty_block_outcome with breaks = out.breaks; cancels = out.cancels }
    | Some (after, term) -> prepend_exits out (k after term)
  in
  match choice with
  | Conditional { condition; then_; else_ } ->
      bind_block vc ctx store condition (fun after_cond cond_term ->
          let then_arm = Vc.build (fun b -> lower_block b (with_path ctx cond_term) after_cond then_)
          and else_arm = Vc.build (fun b -> lower_block b (with_path ctx (Logic.not_ cond_term)) after_cond else_) in
          merge_two_arms vc ctx ~condition:cond_term then_arm else_arm)
  | Connective { connective; left; right } ->
      bind_block vc ctx store left (fun after_left left_term ->
          let eval_right_on =
            match connective with Language.Connective.And | Implies -> left_term | Or -> Logic.not_ left_term
          in
          let short_arm =
            ([], { Places.empty_block_outcome with value = Some (after_left, Logic.Boolean (connective <> And)) })
          in
          let right_vc, right_out =
            Vc.build (fun b -> lower_block b (with_path ctx eval_right_on) after_left right)
          in
          let merged =
            match connective with
            | And | Implies -> merge_two_arms vc ctx ~condition:left_term (right_vc, right_out) short_arm
            | Or -> merge_two_arms vc ctx ~condition:left_term short_arm (right_vc, right_out)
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
          { merged with value })
  | Cases cases ->
      let rec lower_cases vc ctx s = function
        | [] ->
            Vc.emit_assume vc (Logic.Boolean false);
            Places.empty_block_outcome
        | [ { Mir.tests; guard = None; value } ] ->
            bind_block vc ctx s tests (fun after_test test_term ->
                Vc.emit_assume vc test_term;
                lower_block vc ctx after_test value)
        | { Mir.tests; guard; value } :: rest ->
            bind_block vc ctx s tests (fun after_test test_term ->
                let matched_arm =
                  Vc.build (fun b ->
                      let inner_ctx = with_path ctx test_term in
                      match guard with
                      | None -> lower_block b inner_ctx after_test value
                      | Some guard_block ->
                          bind_block b inner_ctx after_test guard_block (fun after_guard guard_term ->
                              let val_arm =
                                Vc.build (fun vb -> lower_block vb (with_path inner_ctx guard_term) after_guard value)
                              and fall_arm =
                                Vc.build (fun fb -> lower_cases fb (with_path inner_ctx (Logic.not_ guard_term)) after_guard rest)
                              in
                              merge_two_arms b inner_ctx ~condition:guard_term val_arm fall_arm))
                and unmatched_arm =
                  Vc.build (fun b -> lower_cases b (with_path ctx (Logic.not_ test_term)) after_test rest)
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
  let callee = Callee.resolve env ctx.substitution call.callee.target ~lends ~uses:call.callee.uses in
  let is_recursive =
    match callee.target with
    | Callee.Definition def -> Env.is_in_recursion_group env def.path
    | Function_value | Intrinsic _ -> false
  in
  let store, passed_args =
    List.fold_left
      (fun (s, acc) (position, (arg : Mir.argument)) ->
        let s, term =
          if is_spec then (s, Places.read_operand vc ctx s arg.value)
          else Places.read_operand_recording vc ctx s arg.value
        in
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
      (store, []) (List.mapi (fun i a -> (i, a)) call.arguments)
  in
  let arg_origins = List.map (fun (a : Mir.argument) -> Places.find_operand_origin a.value) call.arguments in
  (store, callee, is_recursive, List.rev passed_args, arg_origins)

and eval_spec_block (ctx : Places.context) (store : Store.t) ~expected_sort (block : Mir.block) :
    Store.t * Vc.evaluated =
  let vc, out = Vc.build (fun b -> lower_block b (with_spec_sort ctx expected_sort) store block) in
  let after, term =
    match out.value with
    | Some (s, t) -> (s, t)
    | None -> (store, Logic.Symbol (Symbols.fresh ctx.runner.symbols "spec.none" expected_sort))
  in
  (after, Vc.flatten_to_evaluated vc term)

and eval_quantifier vc (ctx : Places.context) (store : Store.t) ~quantifier ~param_local ~domain
    ~extra_prefix_ev ~run_match ~run_body =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let spec = Option.value ctx.spec ~default:(empty_spec_state Logic.Bool) in
  let param_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(param_local).type_ in
  let sort = Encoding.sort_of param_ty in
  let binder_label =
    if (not spec.in_axiom) && Env.is_home env ctx.source then "written.quant" else "axiom.quant"
  in
  let binder = Symbols.fresh_name symbols binder_label in
  let binder_term = Logic.Symbol binder in
  let domain_term = domain param_ty binder_term in
  let inner_ctx =
    { ctx with spec = Some { spec with binders = (binder, sort, domain_term) :: spec.binders } }
  in
  let inner_store = Store.bind store (Locals.make_key ctx.infos param_local) param_ty binder_term in
  let after_match, (match_ev : Vc.evaluated) = run_match inner_ctx inner_store in
  let (body_ev : Vc.evaluated) = run_body inner_ctx after_match in
  let prefix_assumes = extra_prefix_ev.Vc.assumptions in
  let body_term =
    match quantifier with
    | Language.Quantifier.Forall -> Logic.( ==> ) (Logic.( &&& ) domain_term match_ev.term) body_ev.term
    | Exists -> Logic.( &&& ) (Logic.( &&& ) domain_term match_ev.term) body_ev.term
  in
  let formula =
    match quantifier with
    | Forall -> Logic.forall ([ (binder, sort) ], body_term)
    | Exists -> Logic.Exists ([ (binder, sort) ], body_term)
  in
  Vc.emit_notes vc (extra_prefix_ev.notes @ match_ev.notes @ body_ev.notes);
  Vc.emit_asserts vc
    (extra_prefix_ev.checks
    @ List.map
        (close_check_under_binder binder sort (Logic.conjunction (prefix_assumes @ [ domain_term ])))
        match_ev.checks
    @ List.map
        (close_check_under_binder binder sort
           (Logic.conjunction (prefix_assumes @ (domain_term :: match_ev.term :: match_ev.assumptions))))
        body_ev.checks);
  Vc.emit_assumes vc
    (prefix_assumes
    @ lift_quantified_assumptions binder sort domain_term match_ev.term match_ev.assumptions
        body_ev.assumptions);
  formula

and build_canonical_lambda (ctx : Places.context) ~(lambda_body : Mir.body) ~captures ~result_type =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let start_mark = Symbols.mark symbols in
  let param_binders =
    List.mapi
      (fun index param_local ->
        let ty = Encoding.substitute_type env ctx.substitution lambda_body.locals.(param_local).type_ in
        ( param_local,
          ty,
          Symbols.fresh_name symbols "lam.arg",
          Symbols.make_variable "lam.arg" ~numbers:[ index ],
          Encoding.sort_of ty ))
      lambda_body.parameters
  in
  let lam_store =
    List.fold_left
      (fun s (cap_local, cap_ty, cap_term) -> Store.bind s (Locals.Core_local cap_local) cap_ty cap_term)
      Store.empty captures
    |> fun base ->
    List.fold_left
      (fun s (param_local, ty, sym, _, _) ->
        Store.bind s (Locals.make_key lambda_body.locals param_local) ty (Logic.Symbol sym))
      base param_binders
  in
  let out_sort =
    match result_type with Types.Function { output; _ } -> Encoding.sort_of output | _ -> Encoding.sort_of result_type
  in
  let own_syms = List.map (fun (_, _, sym, _, _) -> sym) param_binders in
  let returned = ref None in
  let lam_ctx : Places.context =
    {
      ctx with
      is_ghost = true;
      bound_vars = own_syms @ ctx.bound_vars;
      spec =
        Some
          {
            (empty_spec_state out_sort) with
            binders =
              List.map
                (fun (_, ty, sym, _, sort) ->
                  (sym, sort, Validity_theory.make_valid_term env ty (Logic.Symbol sym)))
                param_binders;
          };
      charges = None;
      termination = None;
      infos = lambda_body.locals;
      provided_mut = [];
      path = [];
      exits =
        {
          Places.no_exits with
          on_return = (fun _ _ _ value _ -> Option.iter (fun t -> returned := Some t) value);
        };
    }
  in
  let body_vc, _ = Vc.build (fun b -> lower_statements b lam_ctx lam_store lambda_body.code.statements) in
  match !returned with
  | None -> Env.raise_unsupported Whole_definition Unreadable_function_value
  | Some body_term ->
      let ev = Vc.flatten_to_evaluated body_vc body_term in
      let has_fresh_body_symbol term =
        let result = ref false in
        Logic.iter_subterms
          (fun ~bound -> function
            | Logic.Symbol (Logic.Symbol.Variable { numbers = [ id ]; _ } as sym)
              when id > start_mark && (not (List.mem sym own_syms)) && not (List.mem_assoc sym bound) ->
                result := true
            | Logic.Symbol (Logic.Symbol.Lambda { definition; _ })
              when Symbols.mentions_fresh_since start_mark definition ->
                result := true
            | _ -> ())
          term;
        !result
      in
      if has_fresh_body_symbol body_term || Logic.mentions ctx.bound_vars body_term then
        Env.raise_unsupported Whole_definition Unreadable_function_value;
      let rename_pairs = List.map (fun (_, _, sym, canon, _) -> (sym, Logic.Symbol canon)) param_binders in
      let canonical_def = Logic.substitute rename_pairs body_term in
      let sorts = List.map (fun (_, _, _, _, s) -> s) param_binders @ [ out_sort ] in
      let lam_sym = Logic.Symbol.Lambda { sorts; definition = canonical_def } in
      let mentioned_binders =
        match ctx.spec with
        | Some spec ->
            List.rev
              (List.filter
                 (fun (binder_sym, _, _) -> Logic.mentions [ binder_sym ] canonical_def)
                 spec.binders)
        | None -> []
      in
      let lam_val =
        match mentioned_binders with
        | [] ->
            Symbols.declare symbols (Logic.Constant (lam_sym, Encoding.sort_of result_type));
            Logic.Symbol lam_sym
        | binders ->
            let binder_sorts = List.map (fun (_, s, _) -> s) binders in
            let binder_terms = List.map (fun (sym, _, _) -> Logic.Symbol sym) binders in
            Symbols.declare symbols
              (Logic.Function (lam_sym, binder_sorts, Encoding.sort_of result_type));
            Logic.Apply (lam_sym, binder_terms)
      in
      let def_vc =
        Vc.build_block (fun b ->
            Vc.emit_notes b ev.notes;
            List.iter
              (fun fact ->
                if (not (has_fresh_body_symbol fact)) && not (Logic.mentions own_syms fact) then
                  Vc.emit_assume b fact)
              ev.assumptions;
            let binders = List.map (fun (_, _, sym, _, s) -> (sym, s)) param_binders in
            let arg_terms = List.map (fun (sym, _) -> Logic.Symbol sym) binders in
            let applied = Logic.Apply (Logic.Symbol.Apply sorts, lam_val :: arg_terms) in
            Vc.emit_assume b (Logic.forall ~trigger:[ applied ] (binders, Logic.equal applied body_term));
            match result_type with
            | Types.Function fn_type -> Lambdas.emit_logic_link b symbols fn_type result_type lam_val
            | _ -> ())
      in
      (lam_val, def_vc)

and bind_or_write vc ctx ~is_spec store target ty term =
  match (target, is_spec) with
  | { Mir.root = Local local; projections = [] }, true ->
      Store.bind store (Locals.make_key ctx.Places.infos local) ty term
  | _ -> Places.write_place vc ctx store target term

and lower_statement vc (ctx : Places.context) (store : Store.t) (statement : Mir.statement) :
    Places.outcome =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let is_spec = Option.is_some ctx.spec in
  let location = Env.locate env ctx.source statement.origin in
  match statement.kind with
  | Basic
      (Assign
         {
           target = { root = Local local; projections = [] };
           value = Specification (Quantified { quantifier; range; parameter; matches; body });
         }) ->
      let domain param_ty binder_term =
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
      let formula =
        eval_quantifier vc ctx store ~quantifier ~param_local:parameter ~domain
          ~extra_prefix_ev:(Vc.pure (Logic.Boolean true))
          ~run_match:(fun inner_ctx inner_store ->
            eval_spec_block inner_ctx inner_store ~expected_sort:Logic.Bool matches)
          ~run_body:(fun inner_ctx after_match ->
            snd (eval_spec_block inner_ctx after_match ~expected_sort:Logic.Bool body))
      in
      Places.continue_with (Store.bind store (Locals.make_key ctx.infos local) Types.bool formula)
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
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let eval_captures =
        List.map
          (fun (cap : Mir.capture) ->
            let term = Places.read_place vc ctx store cap.place in
            let ty = Encoding.substitute_type env ctx.substitution cap.type_ in
            (cap.local, ty, term, Store.is_known_valid store ty term))
          captures
      in
      let canonical =
        if body_index < Array.length ctx.lambdas then
          let lambda_body = ctx.lambdas.(body_index) in
          match result_type with
          | Types.Function { uses; inputs; _ }
            when lambda_body.is_functional
                 && uses = Types.no_capabilities
                 && List.for_all (fun (mode, _) -> mode <> Language.Mode.Mut) inputs -> (
              try
                let cap_vals = List.map (fun (l, ty, t, _) -> (l, ty, t)) eval_captures in
                let candidate, def_vc =
                  build_canonical_lambda ctx ~lambda_body ~captures:cap_vals ~result_type
                in
                if
                  (not is_spec) && store.costs.spent <> []
                  && (Option.is_some (Store.find_callable store candidate)
                     || List.exists
                          (fun m -> Option.is_some (Charges.find_lambda_cost ctx.lambda_costs candidate m))
                          [ Language.Metric.Time; Allocations; Allocated_bytes ])
                then None
                else (
                  Vc.emit_block vc def_vc;
                  Some candidate)
              with Env.Unsupported _ -> None)
          | _ -> None
        else None
      in
      let lam_term =
        Option.value canonical
          ~default:(Logic.Symbol (Symbols.fresh symbols "lambda" (Encoding.sort_of result_type)))
      in
      let store = Places.write_place vc ctx store target lam_term in
      let store =
        Store.record_callable store lam_term
          (Lambda_body { body = body_index; captures = eval_captures; type_ = result_type })
      in
      if is_spec && Option.is_none canonical then
        Lambdas.generalize_spec_lambda ~lower_statements vc ctx store ~body_index
          ~captures:eval_captures ~lam_ty:result_type ~lam_term
      else if (not is_spec) && not is_argument then
        Lambdas.verify_lambda ~lower_statements vc ctx store ~body_index ~captures:eval_captures
          ~lam_ty:result_type ~lam_term ~cb_opt:None ~lam_origin:statement.origin;
      Places.continue_with store
  | Basic (Assign { target; value = Function_value { path; instantiation; is_argument } as rvalue }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let store, fn_val = Rvalues.lower vc ctx store rvalue ~origin:statement.origin ~result_type in
      let store = Places.write_place vc ctx store target fn_val in
      let store =
        Store.record_callable store fn_val (Named_function { path; instantiation; type_ = result_type })
      in
      if (not is_spec) && not is_argument then
        Lambdas.verify_function_ref vc ctx ~path ~instantiation ~fn_ty:result_type ~fn_val
          ~cb_opt:None ~check_escaping:true ~origin:statement.origin;
      Places.continue_with store
  | Basic (Assign { target; value }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let store, term = Rvalues.lower vc ctx store value ~origin:statement.origin ~result_type in
      let is_temp_target =
        match (target, value) with
        | { root = Local l; projections = [] }, (Operand _ | Convert { conversion = Widen; _ }) -> (
            match ctx.infos.(l).kind with Temporary | Lent _ -> true | Source _ -> false)
        | _ -> false
      in
      if (not is_spec) && not is_temp_target then
        Lambdas.check_escaping_callback vc ctx store ~term ~fn_ty:result_type;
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
            Lambdas.lower_indirect_call vc ctx store ~callee_term ~fn_ty ~values:passed_args
              ~origin:statement.origin ~result_type ~declared_result_type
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
        | Some place -> bind_or_write vc ctx ~is_spec store place result_type result
        | None -> store
      in
      Places.continue_with store
  | Basic (Lend { part; call }) ->
      let mode =
        match ctx.infos.(part).kind with Lent m | Source { mode = m; _ } -> m | Temporary -> Read
      in
      let store, callee, is_recursive, passed_args, arg_origins =
        prepare_call vc ctx store ~lends:(Some mode) call
      in
      if not is_spec then (
        Option.iter
          (fun term ->
            let entries = List.map (fun (a : Store.passed_arg) -> (a.position, a.term)) passed_args in
            Vc.emit_block vc (Termination.check_call term ~origin:statement.origin callee entries))
          ctx.termination;
        Lambdas.verify_callback_arguments ~lower_statements vc ctx store callee passed_args
          ~arg_origins ~call_origin:statement.origin);
      let declared_part_type = Encoding.substitute_declared_type env ctx.substitution ctx.infos.(part).type_ in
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
      if (not (is_test env)) && not (Types.may_use (Built_in Panic) env.available) then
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
      if by_bit_vector then
        let named =
          List.filter_map
            (fun parameter ->
              match condition.locals.(parameter) with
              | { kind = Source { local; _ }; type_; _ } -> Some (local, type_)
              | { kind = Temporary | Lent _; _ } -> None)
            condition.parameters
        in
        emit_bit_vector_check vc ctx ~location ~origin:condition.origin
          ~holds_when:condition.holds_when ~named (fun b iso_store ->
            let iso_ev =
              Spec.eval
                (Store.to_spec_context ctx.runner ~source:ctx.source ~substitution:ctx.substitution
                   ~holds_when:condition.holds_when iso_store)
                condition
            in
            Vc.emit_assumes b iso_ev.assumptions;
            Vc.emit_notes b iso_ev.notes;
            iso_ev.term)
      else if not (is_test env) then
        Vc.emit_assert vc
          (Vc.make_check ~holds_when:condition.holds_when location
             (Assertion_may_fail { clause = Env.quote ctx.source condition.origin })
             ev.term);
      Vc.emit_assume vc ev.term;
      Places.continue_with store
  | Basic (Proof mir) when not is_spec ->
      let reached_return = ref [] in
      let proof_vc =
        Vc.build_block (fun inner ->
            let proof_ctx =
              {
                ctx with
                is_ghost = true;
                charges = None;
                termination = None;
                infos = mir.body.locals;
                lambdas = mir.lambdas;
                path = [];
                exits =
                  {
                    Places.no_exits with
                    on_return = (fun _ ret_path _ _ _ -> reached_return := Logic.conjunction ret_path :: !reached_return);
                  };
              }
            in
            let out = lower_statements inner proof_ctx store mir.body.code.statements in
            Option.iter (fun _ -> reached_return := Logic.Boolean true :: !reached_return) out.fallthrough)
      in
      Vc.emit_block vc proof_vc;
      let has_hole =
        List.exists (function Vc.Note (Hole _) -> true | _ -> false) proof_vc
      in
      if has_hole && !reached_return = [] then (
        Vc.emit_assume vc (Logic.Boolean false);
        Places.terminated)
      else Places.continue_with store
  | Basic (Evaluated_assert code) ->
      let eval_sym =
        Logic.Symbol.Evaluated
          (Assertion { definition = ctx.source.key.path; condition = Source.locate_origin statement.origin })
      in
      Symbols.declare symbols (Logic.Constant (eval_sym, Logic.Bool));
      let holds_ref = ref None in
      let ghost_ctx =
        {
          ctx with
          is_ghost = true;
          charges = None;
          infos = code.body.locals;
          lambdas = code.lambdas;
          path = [];
          exits =
            {
              Places.no_exits with
              on_return = (fun _ _ _ v _ -> Option.iter (fun t -> holds_ref := Some t) v);
            };
        }
      in
      ignore (lower_statements vc ghost_ctx store code.body.code.statements);
      let holds = Option.value !holds_ref ~default:(Logic.Symbol eval_sym) in
      Vc.emit_assume vc (Logic.equal (Logic.Symbol eval_sym) holds);
      let obligation : Catalog.Prover.obligation =
        match statement.origin with
        | Written _ -> Assertion_may_fail { clause = Env.quote ctx.source statement.origin }
        | Desugared _ ->
            Desugared_assertion_may_fail
              {
                call =
                  {
                    at = location;
                    callee =
                      List.find_map
                        (fun (s : Mir.statement) ->
                          match s.kind with
                          | Basic (Call { call; _ }) ->
                              (Mir.Call_edges.resolve_callee env.lookups.interface ctx.substitution
                                 call.callee.target)
                                .target
                          | _ -> None)
                        (List.rev code.body.code.statements);
                  };
              }
      in
      Vc.emit_assert vc (Vc.make_check ~is_proven_by_evaluation:true location obligation holds);
      Vc.emit_assume vc holds;
      Places.continue_with store
  | Basic (Assert _ | Ghost_assert _ | Proof _) -> Places.continue_with store
  | Choose { target; choice } -> (
      let target_ty = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let choice_out = lower_choice vc (with_spec_sort ctx (Encoding.sort_of target_ty)) store choice in
      match choice_out.value with
      | None ->
          if is_spec then Env.raise_unsupported Whole_definition Nonreturning_specification_call
          else { Places.terminated with breaks = choice_out.breaks; cancels = choice_out.cancels }
      | Some (next_store, term) ->
          let next_store = bind_or_write vc ctx ~is_spec next_store target target_ty term in
          { fallthrough = Some next_store; breaks = choice_out.breaks; cancels = choice_out.cancels })
  | Assert_by_bit_vector { names; condition; code; _ } when not is_spec ->
      let out = lower_block vc ctx store code in
      let named =
        List.filter_map
          (fun local ->
            match ctx.infos.(local) with
            | { kind = Source { local; _ }; type_; _ } -> Some (local, type_)
            | { kind = Temporary | Lent _; _ } -> None)
          names
      in
      Option.iter
        (fun (s, _) ->
          let cond = Places.read_operand vc ctx s condition in
          emit_bit_vector_check vc ctx ~location ~origin:statement.origin ~named (fun b iso_store ->
              let iso_ctx = { ctx with is_ghost = true; charges = None; termination = None } in
              let iso_out = lower_block b iso_ctx iso_store code in
              match iso_out.value with
              | Some (iso_s, _) -> Places.read_operand b iso_ctx iso_s condition
              | None -> Logic.Boolean true);
          Vc.emit_assume vc cond)
        out.value;
      { fallthrough = Option.map fst out.value; breaks = out.breaks; cancels = out.cancels }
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
      let start_term = Places.read_operand vc ctx store start in
      let stop_ev =
        match elements with
        | Some { count; _ } -> snd (eval_spec_block ctx store ~expected_sort:Logic.Int count)
        | None -> Vc.pure (Places.read_operand vc ctx store stop)
      in
      let decides_key = Locals.make_key ctx.infos decides in
      let formula =
        eval_quantifier vc ctx store ~quantifier ~param_local:part
          ~domain:(fun part_ty binder_term ->
            Encoding.make_in_values part_ty binder_term ~low:start_term ~high:stop_ev.term ~inclusive)
          ~extra_prefix_ev:stop_ev
          ~run_match:(fun inner_ctx inner_store ->
            let bind_vc, bind_out = Vc.build (fun b -> lower_statements b inner_ctx inner_store bindings.statements) in
            ( Option.value bind_out.fallthrough ~default:inner_store,
              Vc.flatten_to_evaluated bind_vc (Logic.Boolean true) ))
          ~run_body:(fun inner_ctx after_bind ->
            let body_vc, body_out = Vc.build (fun b -> lower_statements b inner_ctx after_bind body.statements) in
            let after_body = Option.value body_out.fallthrough ~default:after_bind in
            let holds =
              Option.value (Locals.find_opt decides_key after_body.locals)
                ~default:(Logic.Boolean (quantifier = Forall))
            in
            Vc.flatten_to_evaluated body_vc holds)
      in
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
              match p.value with
              | Borrow { place; _ } | Use { place; _ } | Take { place; _ } ->
                  Some { place with Mir.projections = [] }
              | Immediate _ -> None
            else None)
          provided
      in
      let refresh b next_store =
        let refreshed = havoc_places b ctx next_store provided_mut in
        { refreshed with provided_blocks = store.provided_blocks }
      in
      let inner_exits : Places.exit_handlers =
        {
          on_return = (fun b p s v o -> ctx.exits.on_return b p (refresh b s) v o);
          on_continue = (fun b p s -> ctx.exits.on_continue b p (refresh b s));
          on_yield = (fun b s m t y o -> ctx.exits.on_yield b (refresh b s) m t y o);
        }
      in
      let out =
        lower_block vc
          { ctx with provided_mut = provided_mut @ ctx.provided_mut; exits = inner_exits }
          (Store.push_provided store provided) body
      in
      let breaks =
        List.map (fun (e : Places.exit) -> { e with store = refresh vc e.store }) out.breaks
      in
      let cancels =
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
            if not is_spec then (
              let ty = Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type op) in
              Lambdas.check_escaping_callback vc ctx store ~term ~fn_ty:ty);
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
      ~exits:{ Places.no_exits with on_return = (fun _ _ _ v _ -> Option.iter (fun t -> returned := Some t) v) }
      ~source:spec_ctx.source ~substitution:spec_ctx.substitution ~infos:formula.locals
  in
  let vc, out = Vc.build (fun b -> lower_block b ctx store formula.value) in
  let term =
    match (out.value, !returned) with
    | Some (_, t), _ | None, Some t -> t
    | None, None ->
        if expected_sort = Logic.Bool then Logic.Boolean true
        else Logic.Symbol (Symbols.fresh spec_ctx.runner.symbols "spec.none" expected_sort)
  in
  Vc.flatten_to_evaluated vc term

let make_runner ?induction_bound ?find_induction_premise ?check_spec_call env symbols : Spec.runner =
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
      Vc.build_block (fun b ->
          lower_body b init_runner ~lambda_costs:(Charges.create_lambda_costs ()) ~source ~substitution
            ~is_ghost:false ~lambdas:code.lambdas ~termination:None
            ~exits:
              { Places.no_exits with on_return = (fun _ _ _ v _ -> Option.iter (fun t -> returned := Some t) v) }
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
        if List.length bounded = List.length args then Some (Logic.Operation (op, bounded)) else None
    | Logic.Operation (Ite, [ _; left; right ]) -> (
        match (drop_parameter_branches parameter_symbols left, drop_parameter_branches parameter_symbols right) with
        | Some l, Some r -> Some (Logic.larger l r)
        | _ -> None)
    | _ -> None

let eval_body_cost (runner : Spec.runner) metric path (signature : Types.signature) ~substitution
    ~self_type:_ =
  let env = runner.env in
  let has_mut =
    (match signature.receiver with Some (Language.Mode.Mut, _) -> true | _ -> false)
    || List.exists (fun (p : Types.parameter_info) -> p.mode = Language.Mode.Mut) signature.parameters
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
          Charges.create_tracker runner ~lambda_costs ~substitution ~locals:store.locals ~promises:[]
            ~body:(Some code.body)
        in
        let spents = ref [] in
        let body_vc =
          Vc.build_block (fun b ->
              Locals.iter
                (fun key term ->
                  Option.iter
                    (fun ty -> Vc.emit_assume b (Validity_theory.make_valid_term env ty term))
                    (Locals.find_opt key store.types))
                store.locals;
              lower_body b runner ~lambda_costs ~source ~substitution ~is_ghost:false
                ~lambdas:code.lambdas ~charges:tracker ~termination:None
                ~exits:
                  {
                    Places.no_exits with
                    on_return =
                      (fun _ _ s result_opt _ ->
                        let raw = Store.lookup_spent s counter in
                        let spent =
                          match (metric, result_opt) with
                          | Language.Metric.Time, Some res ->
                              Logic.add raw (Potentials.compute_potential env runner.symbols result_type res)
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
                  match counter.counting with Units -> Costs.reduce_constants bound | At_most | Exactly -> bound
                in
                Vc.flatten_to_evaluated body_vc bound)
              (drop_parameter_branches param_syms most)
      with Env.Unsupported _ -> None)
  | _ -> None
