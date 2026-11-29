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
  let binder_sorts = List.map (fun (_, _, sym, _, sort) -> (sym, sort)) param_binders in
  let body_vc, _ =
    Symbols.with_binders symbols binder_sorts (fun () ->
        Vc.build (fun builder ->
            lower_statements builder lam_ctx lam_store lambda_body.code.statements))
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
            | Logic.Apply ((Logic.Symbol.Variable { numbers = [ id ]; _ } as sym), _)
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

let lower_assign ~lower_statements vc (ctx : Places.context) (store : Store.t) ~target ~body_index
    ~captures ~is_argument ~origin =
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
    Option.value canonical ~default:(Symbols.fresh symbols "lambda" (Encoding.sort_of result_type))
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
