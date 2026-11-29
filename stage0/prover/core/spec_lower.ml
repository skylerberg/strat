let is_test (env : Env.t) = match env.current with Path.Test _ -> true | _ -> false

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

let with_spec_sort (ctx : Places.context) expected_sort =
  match ctx.spec with
  | Some spec -> { ctx with spec = Some { spec with expected_sort } }
  | None -> ctx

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
    let iso_vc, iso_goal = Vc.build (fun builder -> eval_isolated builder iso_store) in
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
      | Logic.Operation (Implies, [ _; conclusion ]) when not (Logic.mentions [ binder ] conclusion)
        ->
          None
      | _ when has_binder_application binder assumption ->
          Some (Logic.forall ([ (binder, sort) ], Logic.( ==> ) cond assumption))
      | _ -> None
  in
  List.filter_map (lift domain) match_assumes @ List.filter_map (lift guard) body_assumes

let eval_spec_block ~lower_block (ctx : Places.context) (store : Store.t) ~expected_sort
    (block : Mir.block) : Store.t * Vc.evaluated =
  let vc, out =
    Vc.build (fun builder -> lower_block builder (with_spec_sort ctx expected_sort) store block)
  in
  let after, term =
    match (out : Places.block_outcome).value with
    | Some (after_store, term) -> (after_store, term)
    | None -> (store, Logic.Symbol (Symbols.fresh ctx.runner.symbols "spec.none" expected_sort))
  in
  (after, Vc.flatten_to_evaluated vc term)

let eval_quantifier vc (ctx : Places.context) (store : Store.t) ~quantifier ~param_local ~domain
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
    | Language.Quantifier.Forall ->
        Logic.( ==> ) (Logic.( &&& ) domain_term match_ev.term) body_ev.term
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
        (close_check_under_binder binder sort
           (Logic.conjunction (prefix_assumes @ [ domain_term ])))
        match_ev.checks
    @ List.map
        (close_check_under_binder binder sort
           (Logic.conjunction
              (prefix_assumes @ (domain_term :: match_ev.term :: match_ev.assumptions))))
        body_ev.checks);
  Vc.emit_assumes vc
    (prefix_assumes
    @ lift_quantified_assumptions binder sort domain_term match_ev.term match_ev.assumptions
        body_ev.assumptions);
  formula

let lower_quantified_assign ~lower_block vc (ctx : Places.context) (store : Store.t) ~target_local
    ~quantifier ~range ~parameter ~matches ~body =
  let env = ctx.runner.env in
  let domain param_ty binder_term =
    match range with
    | Mir.Over_type ty ->
        let sub_ty = Encoding.substitute_type env ctx.substitution ty in
        Logic.( &&& )
          (Encoding.make_in_range sub_ty binder_term)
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
        eval_spec_block ~lower_block inner_ctx inner_store ~expected_sort:Logic.Bool matches)
      ~run_body:(fun inner_ctx after_match ->
        snd (eval_spec_block ~lower_block inner_ctx after_match ~expected_sort:Logic.Bool body))
  in
  Places.continue_with
    (Store.bind store (Locals.make_key ctx.infos target_local) Types.bool formula)

let lower_spec_for_quantifier ~lower_statements ~lower_block vc (ctx : Places.context)
    (store : Store.t) ~quantifier ~decides ~start ~stop ~inclusive ~part ~elements
    ~(bindings : Mir.block) ~(body : Mir.block) =
  let start_term = Places.read_operand vc ctx store start in
  let stop_ev =
    match elements with
    | Some { Mir.count; _ } ->
        snd (eval_spec_block ~lower_block ctx store ~expected_sort:Logic.Int count)
    | None -> Vc.pure (Places.read_operand vc ctx store stop)
  in
  let decides_key = Locals.make_key ctx.infos decides in
  let formula =
    eval_quantifier vc ctx store ~quantifier ~param_local:part
      ~domain:(fun part_ty binder_term ->
        Encoding.make_in_values part_ty binder_term ~low:start_term ~high:stop_ev.term ~inclusive)
      ~extra_prefix_ev:stop_ev
      ~run_match:(fun inner_ctx inner_store ->
        let bind_vc, (bind_out : Places.outcome) =
          Vc.build (fun builder ->
              lower_statements builder inner_ctx inner_store bindings.statements)
        in
        ( Option.value bind_out.fallthrough ~default:inner_store,
          Vc.flatten_to_evaluated bind_vc (Logic.Boolean true) ))
      ~run_body:(fun inner_ctx after_bind ->
        let body_vc, (body_out : Places.outcome) =
          Vc.build (fun builder -> lower_statements builder inner_ctx after_bind body.statements)
        in
        let after_body = Option.value body_out.fallthrough ~default:after_bind in
        let holds =
          Option.value
            (Locals.find_opt decides_key after_body.locals)
            ~default:(Logic.Boolean (quantifier = Forall))
        in
        Vc.flatten_to_evaluated body_vc holds)
  in
  Places.continue_with (Store.bind store decides_key Types.bool formula)

let build_canonical_lambda ~lower_statements (ctx : Places.context) ~(lambda_body : Mir.body)
    ~captures ~result_type =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let start_mark = Symbols.mark symbols in
  let param_binders =
    List.mapi
      (fun index param_local ->
        let ty =
          Encoding.substitute_type env ctx.substitution lambda_body.locals.(param_local).type_
        in
        ( param_local,
          ty,
          Symbols.fresh_name symbols "lam.arg",
          Symbols.make_variable "lam.arg" ~numbers:[ index ],
          Encoding.sort_of ty ))
      lambda_body.parameters
  in
  let lam_store =
    List.fold_left
      (fun store (cap_local, cap_ty, cap_term) ->
        Store.bind store (Locals.Core_local cap_local) cap_ty cap_term)
      Store.empty captures
    |> fun base ->
    List.fold_left
      (fun store (param_local, ty, sym, _, _) ->
        Store.bind store (Locals.make_key lambda_body.locals param_local) ty (Logic.Symbol sym))
      base param_binders
  in
  let out_sort =
    match result_type with
    | Types.Function { output; _ } -> Encoding.sort_of output
    | _ -> Encoding.sort_of result_type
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
          on_return = (fun _ _ _ value _ -> Option.iter (fun term -> returned := Some term) value);
        };
    }
  in
  let body_vc, _ =
    Vc.build (fun builder -> lower_statements builder lam_ctx lam_store lambda_body.code.statements)
  in
  match !returned with
  | None -> Env.raise_unsupported Whole_definition Unreadable_function_value
  | Some body_term ->
      let ev = Vc.flatten_to_evaluated body_vc body_term in
      let has_fresh_body_symbol term =
        let has_fresh = ref false in
        Logic.iter_subterms
          (fun ~bound -> function
            | Logic.Symbol (Logic.Symbol.Variable { numbers = [ id ]; _ } as sym)
              when id > start_mark
                   && (not (List.mem sym own_syms))
                   && not (List.mem_assoc sym bound) ->
                has_fresh := true
            | Logic.Symbol (Logic.Symbol.Lambda { definition; _ })
              when Symbols.mentions_fresh_since start_mark definition ->
                has_fresh := true
            | _ -> ())
          term;
        !has_fresh
      in
      if has_fresh_body_symbol body_term || Logic.mentions ctx.bound_vars body_term then
        Env.raise_unsupported Whole_definition Unreadable_function_value;
      let rename_pairs =
        List.map (fun (_, _, sym, canon, _) -> (sym, Logic.Symbol canon)) param_binders
      in
      let canonical_def = Logic.substitute rename_pairs body_term in
      let sorts = List.map (fun (_, _, _, _, sort) -> sort) param_binders @ [ out_sort ] in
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
            let binder_sorts = List.map (fun (_, sort, _) -> sort) binders in
            let binder_terms = List.map (fun (sym, _, _) -> Logic.Symbol sym) binders in
            Symbols.declare symbols
              (Logic.Function (lam_sym, binder_sorts, Encoding.sort_of result_type));
            Logic.Apply (lam_sym, binder_terms)
      in
      let def_vc =
        Vc.build_block (fun builder ->
            Vc.emit_notes builder ev.notes;
            List.iter
              (fun fact ->
                if (not (has_fresh_body_symbol fact)) && not (Logic.mentions own_syms fact) then
                  Vc.emit_assume builder fact)
              ev.assumptions;
            let binders = List.map (fun (_, _, sym, _, sort) -> (sym, sort)) param_binders in
            let applied =
              Logic.Apply
                ( Logic.Symbol.Apply sorts,
                  lam_val :: List.map (fun (sym, _) -> Logic.Symbol sym) binders )
            in
            Vc.emit_assume builder
              (Logic.forall ~trigger:[ applied ] (binders, Logic.equal applied body_term));
            match result_type with
            | Types.Function fn_type ->
                Callbacks.emit_logic_link builder symbols fn_type result_type lam_val
            | _ -> ())
      in
      (lam_val, def_vc)

let lower_lambda_assign ~lower_statements vc (ctx : Places.context) (store : Store.t) ~target
    ~body_index ~captures ~is_argument ~origin =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let is_spec = Option.is_some ctx.spec in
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
        when lambda_body.is_functional && uses = Types.no_capabilities
             && List.for_all (fun (mode, _) -> mode <> Language.Mode.Mut) inputs -> (
          try
            let cap_vals = List.map (fun (local, ty, term, _) -> (local, ty, term)) eval_captures in
            let candidate, def_vc =
              build_canonical_lambda ~lower_statements ctx ~lambda_body ~captures:cap_vals
                ~result_type
            in
            if
              (not is_spec) && store.costs.spent <> []
              && (Option.is_some (Store.find_callable store candidate)
                 || List.exists
                      (fun metric ->
                        Option.is_some (Charges.find_lambda_cost ctx.lambda_costs candidate metric))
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
      ~lam_ty:result_type ~lam_term ~cb_opt:None ~lam_origin:origin;
  Places.continue_with store

let lower_ghost_assert vc (ctx : Places.context) (store : Store.t) ~location
    ~(condition : Mir.formula) ~by_bit_vector =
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
    emit_bit_vector_check vc ctx ~location ~origin:condition.origin ~holds_when:condition.holds_when
      ~named (fun builder iso_store ->
        let iso_ev =
          Spec.eval
            (Store.to_spec_context ctx.runner ~source:ctx.source ~substitution:ctx.substitution
               ~holds_when:condition.holds_when iso_store)
            condition
        in
        Vc.emit_assumes builder iso_ev.assumptions;
        Vc.emit_notes builder iso_ev.notes;
        iso_ev.term)
  else if not (is_test ctx.runner.env) then
    Vc.emit_assert vc
      (Vc.make_check ~holds_when:condition.holds_when location
         (Assertion_may_fail { clause = Env.quote ctx.source condition.origin })
         ev.term);
  Vc.emit_assume vc ev.term;
  Places.continue_with store

let lower_assert_by_bit_vector ~lower_block vc (ctx : Places.context) (store : Store.t) ~location
    ~origin ~names ~condition ~code =
  let out : Places.block_outcome = lower_block vc ctx store code in
  let named =
    List.filter_map
      (fun local ->
        match ctx.infos.(local) with
        | { kind = Source { local; _ }; type_; _ } -> Some (local, type_)
        | { kind = Temporary | Lent _; _ } -> None)
      names
  in
  Option.iter
    (fun (after_store, _) ->
      let cond = Places.read_operand vc ctx after_store condition in
      emit_bit_vector_check vc ctx ~location ~origin ~named (fun builder iso_store ->
          let iso_ctx = { ctx with is_ghost = true; charges = None; termination = None } in
          match (lower_block builder iso_ctx iso_store code : Places.block_outcome).value with
          | Some (iso_after, _) -> Places.read_operand builder iso_ctx iso_after condition
          | None -> Logic.Boolean true);
      Vc.emit_assume vc cond)
    out.value;
  { Places.fallthrough = Option.map fst out.value; breaks = out.breaks; cancels = out.cancels }

let lower_proof ~lower_statements vc (ctx : Places.context) (store : Store.t) (mir : Mir.t) =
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
                on_return =
                  (fun _ ret_path _ _ _ ->
                    reached_return := Logic.conjunction ret_path :: !reached_return);
              };
          }
        in
        let out : Places.outcome =
          lower_statements inner proof_ctx store mir.body.code.statements
        in
        Option.iter
          (fun _ -> reached_return := Logic.Boolean true :: !reached_return)
          out.fallthrough)
  in
  Vc.emit_block vc proof_vc;
  if Vc.has_hole proof_vc && !reached_return = [] then (
    Vc.emit_assume vc (Logic.Boolean false);
    Places.terminated)
  else Places.continue_with store

let lower_evaluated_assert ~lower_statements vc (ctx : Places.context) (store : Store.t) ~location
    ~origin (code : Mir.t) =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let eval_sym =
    Logic.Symbol.Evaluated
      (Assertion { definition = ctx.source.key.path; condition = Source.locate_origin origin })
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
          on_return = (fun _ _ _ value _ -> Option.iter (fun term -> holds_ref := Some term) value);
        };
    }
  in
  ignore (lower_statements vc ghost_ctx store code.body.code.statements);
  let holds = Option.value !holds_ref ~default:(Logic.Symbol eval_sym) in
  Vc.emit_assume vc (Logic.equal (Logic.Symbol eval_sym) holds);
  let obligation : Catalog.Prover.obligation =
    match origin with
    | Written _ -> Assertion_may_fail { clause = Env.quote ctx.source origin }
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
