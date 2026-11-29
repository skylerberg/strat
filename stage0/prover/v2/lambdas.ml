let returns_value (fn_type : Types.function_type) = not (Types.equal fn_type.output Types.unit)

let is_in_the_logic (fn_type : Types.function_type) =
  fn_type.uses = Types.no_capabilities
  && List.for_all (fun (mode, _) -> mode <> Language.Mode.Mut) fn_type.inputs

let apply_function (fn_type : Types.function_type) callee args =
  let sorts =
    List.map (fun (_, ty) -> Encoding.sort_of ty) fn_type.inputs @ [ Encoding.sort_of fn_type.output ]
  in
  Logic.Apply (Logic.Symbol.Apply sorts, callee :: args)

let make_callback_ensures_term (fn_type : Types.function_type) callee_term callee_sort
    arg_modes_and_types result_term =
  let interleaved_sorts, interleaved_terms =
    List.fold_right
      (fun (mode, ty, entry, exit_opt) (sorts, terms) ->
        let sort = Encoding.sort_of ty in
        match (mode, exit_opt) with
        | Language.Mode.Mut, Some exit_term -> (sort :: sort :: sorts, entry :: exit_term :: terms)
        | Language.Mode.Mut, None -> (sort :: sort :: sorts, entry :: entry :: terms)
        | (Read | Own), _ -> (sort :: sorts, entry :: terms))
      arg_modes_and_types ([], [])
  in
  let out_sorts, out_terms =
    if returns_value fn_type then ([ Encoding.sort_of fn_type.output ], [ result_term ]) else ([], [])
  in
  Logic.Apply
    ( Logic.Symbol.Callback_ensures (callee_sort :: (interleaved_sorts @ out_sorts)),
      callee_term :: (interleaved_terms @ out_terms) )

let emit_logic_link vc symbols (fn_type : Types.function_type) fn_ty callee_term =
  if is_in_the_logic fn_type && returns_value fn_type then
    let inputs =
      List.mapi
        (fun i (_, ty) ->
          let s = Encoding.sort_of ty in
          (Symbols.fresh_name symbols ("rel_in_" ^ string_of_int i), s, ty))
        fn_type.inputs
    in
    let res_sort = Encoding.sort_of fn_type.output in
    let res_sym = Symbols.fresh_name symbols "rel_res" in
    let entries = List.map (fun (sym, _, _) -> Logic.Symbol sym) inputs in
    let holds =
      make_callback_ensures_term fn_type callee_term (Encoding.sort_of fn_ty)
        (List.map2 (fun (mode, _) (sym, _, ty) -> (mode, ty, Logic.Symbol sym, None)) fn_type.inputs inputs)
        (Logic.Symbol res_sym)
    in
    let binders = List.map (fun (sym, s, _) -> (sym, s)) inputs @ [ (res_sym, res_sort) ] in
    Vc.emit_assume vc
      (Logic.forall ~trigger:[ holds ]
         (binders, Logic.equal holds (Logic.equal (Logic.Symbol res_sym) (apply_function fn_type callee_term entries))))

let bind_callback_inputs (base : Spec.context) (target_inputs : Core.local list)
    (params : (Types.ty * Logic.term * Logic.term option) list) ~use_exit : Spec.context =
  let count = min (List.length target_inputs) (List.length params) in
  let locals, old_locals, types =
    List.fold_left
      (fun (locals, old_locals, types) (cb_local, (ty, entry_term, exit_opt)) ->
        let key = Locals.Core_local cb_local in
        let current = if use_exit then Option.value exit_opt ~default:entry_term else entry_term in
        (Locals.add key current locals, Locals.add key entry_term old_locals, Locals.add key ty types))
      (base.locals, base.old_locals, base.types)
      (List.combine (List.take count target_inputs) (List.take count params))
  in
  { base with locals; old_locals; types }

let make_callback_base runner ~source ~substitution ?(result : Logic.term option) (store : Store.t)
    (inherited : Store.callback_context option) =
  let base =
    match inherited with
    | None ->
        let old_store = { store with locals = store.old_locals } in
        Store.to_spec_context runner ~source ~substitution ?result old_store
    | Some inherited_ctx ->
        let base_store =
          {
            Store.empty with
            locals = inherited_ctx.cb_locals;
            old_locals = inherited_ctx.cb_locals;
            types = inherited_ctx.cb_types;
          }
        in
        Store.to_spec_context runner ~source:inherited_ctx.cb_source
          ~substitution:inherited_ctx.cb_substitution ?result base_store
  in
  let cb_source = match inherited with Some ic -> ic.cb_source | None -> source in
  (cb_source, base)

let assume_formulas vc ctx (formulas : Mir.formula list) =
  List.iter
    (fun (formula : Mir.formula) ->
      let ev = Spec.eval ctx formula in
      Vc.emit_notes vc ev.notes;
      Vc.emit_assumes vc ev.assumptions;
      Vc.emit_assume vc ev.term)
    formulas

let fresh_valid_term vc env symbols label ty =
  let ty = Types.erase_views ty in
  let term = Logic.Symbol (Symbols.fresh symbols label (Encoding.sort_of ty)) in
  Vc.emit_assume vc (Encoding.make_in_range ty term);
  Vc.emit_assume vc (Validity_theory.make_valid_term env ty term);
  (ty, term)

let havoc_callback_mut vc env symbols ~list_modified pos ty entry =
  let fresh_part ~is_elements part_ty old_part =
    let next = Logic.Symbol (Symbols.fresh symbols "cb_out" (Encoding.sort_of part_ty)) in
    if is_elements then
      (match (Sequences.model_of env part_ty old_part, Sequences.model_of env part_ty next) with
      | Some (elem, old_model), Some (_, new_model) ->
          Vc.emit_assume vc
            (Logic.equal (Sequences.make_length elem new_model) (Sequences.make_length elem old_model))
      | _ -> ());
    next
  in
  let exit_term =
    match list_modified pos with
    | Some parts ->
        List.fold_left
          (fun cur (part : Types.modified) ->
            match Encoding.replace_part env ty cur part.field_path (fresh_part ~is_elements:part.is_elements) with
            | Some updated -> updated
            | None -> fresh_part ~is_elements:part.is_elements ty cur)
          entry parts
    | None -> fresh_part ~is_elements:false ty entry
  in
  Vc.emit_assume vc (Encoding.make_in_range ty exit_term);
  Vc.emit_assume vc (Validity_theory.make_valid_term env ty exit_term);
  exit_term

let check_contract_subtyping vc (ctx : Places.context) ~location ~inputs ~output ~expected_cb
    ~list_modified ~check_actual_requires ~assume_actual_ensures ~unpromised =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  Vc.emit_scope vc (fun inner ->
      let fresh_inputs =
        List.mapi
          (fun i (mode, ty) ->
            let ty, term = fresh_valid_term inner env symbols ("cb_in_" ^ string_of_int i) ty in
            (mode, ty, term))
          inputs
      in
      let expected_params = List.map (fun (_, ty, term) -> (ty, term, None)) fresh_inputs in
      Option.iter
        (fun (clauses, sub, outer_entries, (cb : Mir.callback)) ->
          let base =
            Spec.bind_clauses ctx.runner clauses ~substitution:sub ~entries:outer_entries
              ~exits:outer_entries ~result:None ()
          in
          assume_formulas inner (bind_callback_inputs base cb.inputs expected_params ~use_exit:false) cb.requires)
        expected_cb;
      check_actual_requires inner fresh_inputs;
      Option.iter
        (fun (clauses, sub, outer_entries, (cb : Mir.callback)) ->
          if cb.ensures <> [] then (
            let exit_params =
              List.mapi
                (fun pos (mode, ty, entry) ->
                  match mode with
                  | Language.Mode.Mut ->
                      (mode, ty, entry, Some (havoc_callback_mut inner env symbols ~list_modified pos ty entry))
                  | Read | Own -> (mode, ty, entry, None))
                fresh_inputs
            in
            let res_ty, res_term = fresh_valid_term inner env symbols "cb_res" output in
            assume_actual_ensures inner exit_params res_ty res_term;
            let base =
              Spec.bind_clauses ctx.runner clauses ~substitution:sub ~entries:outer_entries
                ~exits:outer_entries ~result:(Some res_term) ()
            in
            let ens_ctx =
              bind_callback_inputs base cb.inputs
                (List.map (fun (_, ty, entry, exit_opt) -> (ty, entry, exit_opt)) exit_params)
                ~use_exit:true
            in
            List.iter
              (fun (ens : Mir.formula) ->
                let ev = Spec.eval ens_ctx ens in
                Vc.emit_evaluated inner ev;
                Vc.emit_assert inner
                  (Vc.make_check ~cited:(clauses.callee.key, ens.origin) location
                     (Callback_promise { promise = Env.quote clauses.callee ens.origin; unpromised })
                     ev.term))
              cb.ensures))
        expected_cb)

let check_impl_contract vc runner ~source ~substitution ~store ~parameter
    ~(function_type : Types.function_type) ~(own : Mir.callback)
    ~(trait : (Store.callback_context * Mir.callback) option) =
  let env = runner.Spec.env and symbols = runner.Spec.symbols in
  let first_origin =
    match own.requires @ own.ensures with
    | first :: _ -> first.origin
    | [] -> Env.raise_bug "a callback contract for `%s` has no clauses" parameter
  in
  let impl_location = Env.locate env source first_origin in
  let list_modified = Types.list_function_modified_parts function_type in
  let own_spec = Some (make_callback_base runner ~source ~substitution store None, own) in
  let trait_spec =
    Option.map (fun (ic, cb) -> (make_callback_base runner ~source ~substitution store (Some ic), cb)) trait
  in
  let eval_clauses spec ~use_exit ~result params select =
    match spec with
    | None -> []
    | Some ((cb_source, base), (cb : Mir.callback)) ->
        let base = { base with Spec.result } in
        let clause_ctx = bind_callback_inputs base cb.inputs params ~use_exit in
        List.map (fun (f : Mir.formula) -> (Env.quote cb_source f.origin, f.origin, Spec.eval clause_ctx f)) (select cb)
  in
  let check_direction ~refined ~by ~locate_requires ~describe_requires ~locate_ensures ~describe_ensures =
    Vc.emit_scope vc (fun inner ->
        let fresh_inputs =
          List.mapi
            (fun i (mode, ty) ->
              let ty, term =
                fresh_valid_term inner env symbols ("impl_cb_in_" ^ string_of_int i)
                  (Encoding.substitute_type env substitution ty)
              in
              (mode, ty, term))
            function_type.inputs
        in
        let entry_params = List.map (fun (_, ty, term) -> (ty, term, None)) fresh_inputs in
        List.iter
          (fun (_, _, ev) -> Vc.emit_notes inner ev.Vc.notes; Vc.emit_assumes inner ev.assumptions; Vc.emit_assume inner ev.term)
          (eval_clauses refined ~use_exit:false ~result:None entry_params (fun cb -> cb.requires));
        let by_reqs = eval_clauses by ~use_exit:false ~result:None entry_params (fun cb -> cb.requires) in
        List.iter
          (fun (clause, origin, ev) ->
            Vc.emit_evaluated inner ev;
            Vc.emit_assert inner (Vc.make_check (locate_requires origin) (describe_requires clause) ev.term);
            Vc.emit_assume inner ev.term)
          by_reqs;
        let refined_has_ensures =
          match refined with Some (_, cb) -> cb.ensures <> [] | None -> false
        in
        if refined_has_ensures then (
          let exit_params =
            List.mapi
              (fun pos (mode, ty, entry) ->
                match mode with
                | Language.Mode.Mut ->
                    (ty, entry, Some (havoc_callback_mut inner env symbols ~list_modified pos ty entry))
                | Read | Own -> (ty, entry, None))
              fresh_inputs
          in
          let _, res_term =
            fresh_valid_term inner env symbols "impl_cb_res"
              (Encoding.substitute_type env substitution function_type.output)
          in
          List.iter
            (fun (_, _, ev) -> Vc.emit_notes inner ev.Vc.notes; Vc.emit_assumes inner ev.assumptions; Vc.emit_assume inner ev.term)
            (eval_clauses by ~use_exit:true ~result:(Some res_term) exit_params (fun cb -> cb.ensures));
          List.iter
            (fun (clause, origin, ev) ->
              Vc.emit_evaluated inner ev;
              Vc.emit_assert inner (Vc.make_check (locate_ensures origin) (describe_ensures clause) ev.term))
            (eval_clauses refined ~use_exit:true ~result:(Some res_term) exit_params (fun cb -> cb.ensures))))
  in
  check_direction ~refined:own_spec ~by:trait_spec
    ~locate_requires:(fun _ -> impl_location)
    ~describe_requires:(fun clause -> Trait_callback_requires { parameter; clause })
    ~locate_ensures:(fun origin -> Env.locate env source origin)
    ~describe_ensures:(fun clause -> Impl_callback_ensures { parameter; clause });
  check_direction ~refined:trait_spec ~by:own_spec
    ~locate_requires:(fun origin -> Env.locate env source origin)
    ~describe_requires:(fun clause -> Impl_callback_requires { parameter; clause })
    ~locate_ensures:(fun _ -> impl_location)
    ~describe_ensures:(fun clause -> Trait_callback_ensures { parameter; clause })

let make_lifting symbols ~start_mark ~end_mark ~start_decl_mark ~param_terms ~bound_params =
  let variables = List.map (fun (sym, _) -> Logic.Symbol sym) bound_params in
  let param_sorts = List.map snd bound_params in
  let replaced = Tables.Symbol_table.create 16 in
  List.iteri
    (fun i term ->
      match term with
      | Logic.Symbol sym -> Tables.Symbol_table.replace replaced sym (List.nth variables i)
      | _ -> ())
    param_terms;
  let lifted_fns = Tables.Symbol_table.create 8 in
  let is_body_symbol sym =
    Symbols.is_fresh_between start_mark end_mark sym
    ||
    match sym with
    | Logic.Symbol.Lambda { definition; _ } -> Symbols.mentions_fresh_since start_mark definition
    | _ -> false
  in
  List.iter
    (function
      | Logic.Constant (sym, sort) when (not (Tables.Symbol_table.mem replaced sym)) && is_body_symbol sym ->
          let lifted = Logic.Symbol.Lifted sym in
          Symbols.declare symbols (Logic.Function (lifted, param_sorts, sort));
          Tables.Symbol_table.replace replaced sym (Logic.Apply (lifted, variables))
      | Logic.Function (sym, inputs, sort)
        when (not (Tables.Symbol_table.mem replaced sym)) && is_body_symbol sym ->
          let lifted = Logic.Symbol.Lifted sym in
          Symbols.declare symbols (Logic.Function (lifted, inputs @ param_sorts, sort));
          Tables.Symbol_table.replace lifted_fns sym lifted
      | _ -> ())
    (Symbols.list_declarations_since symbols start_decl_mark);
  Logic.map_bottom_up (function
    | Logic.Symbol sym as term ->
        Option.value (Tables.Symbol_table.find_opt replaced sym) ~default:term
    | Logic.Apply (sym, args) as term -> (
        match Tables.Symbol_table.find_opt replaced sym with
        | Some replacement -> replacement
        | None -> (
            match Tables.Symbol_table.find_opt lifted_fns sym with
            | Some lifted -> Logic.Apply (lifted, args @ variables)
            | None -> term))
    | term -> term)

let generalize_lambda vc symbols ~(fn_type : Types.function_type) ~lam_ty ~lam_term ~start_mark
    ~end_mark ~start_decl_mark ~param_entries ~premises ~body_facts ~returns ~may_abort =
  let input_binders =
    List.mapi
      (fun i (_, _, ty, _) ->
        (Symbols.fresh_name symbols ("lam_in_" ^ string_of_int i), Encoding.sort_of ty))
      param_entries
  in
  let param_terms = List.map (fun (_, _, _, term) -> term) param_entries in
  let pure_app = is_in_the_logic fn_type && not may_abort in
  if pure_app then (
    let lift = make_lifting symbols ~start_mark ~end_mark ~start_decl_mark ~param_terms ~bound_params:input_binders in
    let premise = lift (Logic.conjunction premises) in
    let applied = apply_function fn_type lam_term (List.map (fun (s, _) -> Logic.Symbol s) input_binders) in
    List.iter
      (fun fact -> Vc.emit_assume vc (Logic.forall (input_binders, Logic.( ==> ) premise (lift fact))))
      body_facts;
    List.iter
      (fun (ret_path, _, ret_val) ->
        Option.iter
          (fun value ->
            let body = Logic.( ==> ) premise (Logic.( ==> ) (lift (Logic.conjunction ret_path)) (Logic.equal applied (lift value))) in
            Vc.emit_assume vc (Logic.forall ~trigger:[ applied ] (input_binders, body)))
          ret_val)
      returns;
    emit_logic_link vc symbols fn_type lam_ty lam_term)
  else (
    let mut_binders =
      List.filter_map
        (fun (i, (key, mode, ty, _)) ->
          if mode = Language.Mode.Mut then
            Some (key, (Symbols.fresh_name symbols ("lam_out_" ^ string_of_int i), Encoding.sort_of ty))
          else None)
        (List.mapi (fun i e -> (i, e)) param_entries)
    in
    let res_binder =
      if returns_value fn_type then
        Some (Symbols.fresh_name symbols "lam_res", Encoding.sort_of fn_type.output)
      else None
    in
    let all_binders =
      input_binders @ List.map snd mut_binders @ Option.to_list res_binder
    in
    let lift = make_lifting symbols ~start_mark ~end_mark ~start_decl_mark ~param_terms ~bound_params:all_binders in
    let premise = lift (Logic.conjunction premises) in
    let arg_specs =
      List.map2
        (fun (key, mode, ty, _) (in_sym, _) ->
          let exit_opt = Option.map (fun (s, _) -> Logic.Symbol s) (List.assoc_opt key mut_binders) in
          (mode, ty, Logic.Symbol in_sym, exit_opt))
        param_entries input_binders
    in
    let res_term =
      match res_binder with Some (s, _) -> Logic.Symbol s | None -> Logic.Apply (Logic.Symbol.Unit, [])
    in
    let holds = make_callback_ensures_term fn_type lam_term (Encoding.sort_of lam_ty) arg_specs res_term in
    let emit_rel stmt =
      Vc.emit_assume vc
        (Logic.forall ~trigger:[ holds ] (all_binders, Logic.( ==> ) holds (Logic.( ==> ) premise stmt)))
    in
    List.iter (fun fact -> emit_rel (lift fact)) body_facts;
    List.iter
      (fun (ret_path, ret_store, ret_val) ->
        let mut_eqs =
          List.filter_map
            (fun (key, (out_sym, _)) ->
              Option.map (fun v -> Logic.equal (Logic.Symbol out_sym) (lift v)) (Locals.find_opt key ret_store.Store.locals))
            mut_binders
        in
        let res_eq =
          match (res_binder, ret_val) with
          | Some (rs, _), Some value -> [ Logic.equal (Logic.Symbol rs) (lift value) ]
          | _ -> []
        in
        emit_rel (Logic.( ==> ) (lift (Logic.conjunction ret_path)) (Logic.conjunction (mut_eqs @ res_eq))))
      returns;
    if returns <> [] then
      emit_rel (Logic.disjunction (List.map (fun (p, _, _) -> lift (Logic.conjunction p)) returns)))

let generalize_spec_lambda ~lower_statements vc (ctx : Places.context) (enclosing_store : Store.t)
    ~body_index ~captures ~lam_ty ~lam_term =
  if body_index >= Array.length ctx.lambdas then ()
  else
    let lambda_body = ctx.lambdas.(body_index) in
    let env = ctx.runner.env and symbols = ctx.runner.symbols in
    match lam_ty with
    | Types.Function fn_type ->
        let body_may_abort =
          Mir.Call_edges.body_may_abort
            { interface = env.lookups.interface; mir = env.lookups.mir }
            ctx.substitution ~lambdas:ctx.lambdas lambda_body ~may_abort:env.lookups.may_abort
        in
        let cap_store =
          List.fold_left
            (fun acc (cap_local, cap_ty, cap_term, is_valid) ->
              let acc = Store.bind acc (Locals.Core_local cap_local) cap_ty cap_term in
              let acc =
                match Store.find_callable enclosing_store cap_term with
                | Some k -> Store.record_callable acc cap_term k
                | None -> acc
              in
              if is_valid then Store.note_valid acc cap_ty cap_term else acc)
            Store.empty captures
        in
        let lam_mark = Symbols.mark symbols and lam_decl_mark = Symbols.decl_mark symbols in
        let pre_vc, (lam_store, param_entries) =
          Vc.build (fun pre ->
              let lam_store, param_entries =
                List.fold_left
                  (fun (s, entries) param_local ->
                    let info = lambda_body.locals.(param_local) in
                    let ty = Encoding.substitute_type env ctx.substitution info.type_ in
                    let key = Locals.make_key lambda_body.locals param_local in
                    let mode =
                      match info.kind with Source { mode; _ } -> mode | Temporary | Lent _ -> Read
                    in
                    let ty, term = fresh_valid_term pre env symbols "lam_param" ty in
                    ( Store.note_valid (Store.bind s key ty term) ty term,
                      entries @ [ (key, mode, ty, term) ] ))
                  (cap_store, []) lambda_body.parameters
              in
              (Store.snapshot_old lam_store, param_entries))
        in
        let param_syms =
          List.filter_map (function _, _, _, Logic.Symbol sym -> Some sym | _ -> None) param_entries
        in
        let recorded_returns = ref [] in
        let on_return _ ret_path ret_store ret_val _ =
          recorded_returns := (ret_path, ret_store, ret_val) :: !recorded_returns
        in
        let lam_ctx : Places.context =
          {
            ctx with
            is_ghost = true;
            bound_vars = param_syms @ ctx.bound_vars;
            charges = None;
            termination = None;
            infos = lambda_body.locals;
            provided_mut = [];
            path = [];
            exits = { Places.no_exits with on_return };
          }
        in
        let body_vc, _ =
          Vc.build (fun b -> lower_statements b lam_ctx lam_store lambda_body.code.statements)
        in
        let lam_end_mark = Symbols.mark symbols in
        let ev = Vc.flatten_to_evaluated body_vc (Logic.Boolean true) in
        Vc.emit_notes vc ev.notes;
        generalize_lambda vc symbols ~fn_type ~lam_ty ~lam_term ~start_mark:lam_mark
          ~end_mark:lam_end_mark ~start_decl_mark:lam_decl_mark ~param_entries
          ~premises:(Vc.collect_assumptions pre_vc)
          ~body_facts:(Vc.collect_assumptions body_vc)
          ~returns:(List.rev !recorded_returns) ~may_abort:body_may_abort
    | _ -> ()

let verify_lambda ~lower_statements vc (ctx : Places.context) (enclosing_store : Store.t)
    ~body_index ~captures ~lam_ty ~lam_term ~cb_opt ~lam_origin =
  if body_index >= Array.length ctx.lambdas then ()
  else
    let lambda_body = ctx.lambdas.(body_index) in
    let env = ctx.runner.env and symbols = ctx.runner.symbols in
    let location = Env.locate env ctx.source lam_origin in
    let fn_type_opt = match lam_ty with Types.Function ft -> Some ft | _ -> None in
    let lam_uses = match fn_type_opt with Some ft -> ft.uses | None -> Types.no_capabilities in
    let lam_available =
      Conditions.decide_available env.lookups ~current:env.current ~condition:env.condition lam_uses
    in
    let lam_runner = Spec.with_available ctx.runner lam_available in
    let lam_env = lam_runner.env in
    let body_may_abort =
      Mir.Call_edges.body_may_abort
        { interface = env.lookups.interface; mir = env.lookups.mir }
        ctx.substitution ~lambdas:ctx.lambdas lambda_body ~may_abort:env.lookups.may_abort
    in
    if
      env.condition = []
      && (match fn_type_opt with Some ft -> Types.states_no_allocation ft.costs | None -> false)
      && body_may_abort
    then
      Vc.emit_assert vc
        (Vc.make_check location (May_not_return_under_no_allocation This_lambda) (Logic.Boolean false));
    let cap_store =
      List.fold_left
        (fun acc (cap_local, cap_ty, cap_term, is_valid) ->
          let acc = Store.bind acc (Locals.Core_local cap_local) cap_ty cap_term in
          let acc =
            match Store.find_callable enclosing_store cap_term with
            | Some k -> Store.record_callable acc cap_term k
            | None -> acc
          in
          if is_valid then Store.note_valid acc cap_ty cap_term else acc)
        Store.empty captures
    in
    let lam_mark = Symbols.mark symbols and lam_decl_mark = Symbols.decl_mark symbols in
    let pre_vc, (lam_store, param_entries) =
      Vc.build (fun pre ->
          let lam_store, param_entries =
            List.fold_left
              (fun (s, entries) param_local ->
                let info = lambda_body.locals.(param_local) in
                let ty = Encoding.substitute_type lam_env ctx.substitution info.type_ in
                let key = Locals.make_key lambda_body.locals param_local in
                let mode =
                  match info.kind with Source { mode; _ } -> mode | Temporary | Lent _ -> Read
                in
                let ty, term = fresh_valid_term pre lam_env symbols "lam_param" ty in
                (Store.note_valid (Store.bind s key ty term) ty term, entries @ [ (key, mode, ty, term) ]))
              (cap_store, []) lambda_body.parameters
          in
          let lam_store = Store.snapshot_old lam_store in
          Option.iter
            (fun (clauses, sub, outer_entries, (cb : Mir.callback)) ->
              let base =
                Spec.bind_clauses lam_runner clauses ~substitution:sub ~entries:outer_entries
                  ~exits:outer_entries ~result:None ()
              in
              let params = List.map (fun (_, _, ty, term) -> (ty, term, None)) param_entries in
              assume_formulas pre (bind_callback_inputs base cb.inputs params ~use_exit:false) cb.requires)
            cb_opt;
          (lam_store, param_entries))
    in
    let fn_costs = match fn_type_opt with Some ft -> ft.costs | None -> [] in
    let promised =
      List.filter_map
        (fun (c : Types.cost) ->
          match c.resource with
          | Types.Metric metric ->
              let counting : Costs.counting =
                match c.bound with Order_of -> Units | No_more_than _ -> At_most | Exactly_cost _ -> Exactly
              in
              Some ({ Costs.resource = Metric metric; counting; amortized = c.amortized }, c.bound)
          | Calls _ -> None)
        fn_costs
    in
    let operand_counters =
      List.filter_map
        (fun metric ->
          let counter = Costs.make_operand_counter metric in
          let is_counted =
            List.exists
              (fun ((enclosing : Costs.counter), _) -> enclosing.resource = counter.resource)
              enclosing_store.costs.spent
          in
          if is_counted && Costs.find_stated_operand fn_costs metric = None then Some (metric, counter)
          else None)
        [ Language.Metric.Time; Allocations; Allocated_bytes ]
    in
    let loop_counters = Cost_promises.list_loop_counters lam_env lam_store.locals lambda_body in
    let lam_store =
      Store.init_costs lam_store
        (List.map (fun (c, _) -> (c, [])) promised
        @ List.map (fun (_, c) -> (c, [])) operand_counters
        @ loop_counters)
    in
    let lam_tracker =
      Charges.create_tracker ?enclosing:ctx.charges lam_runner ~lambda_costs:ctx.lambda_costs
        ~substitution:ctx.substitution ~locals:lam_store.locals ~promises:[] ~body:(Some lambda_body)
    in
    let out_ty_opt =
      Option.map (fun (ft : Types.function_type) -> Encoding.substitute_type lam_env ctx.substitution ft.output)
        fn_type_opt
    in
    let rec_mark = Charges.count_recursive_costs_assumed lam_tracker in
    let recorded_returns = ref [] in
    let on_return inner ret_path ret_store ret_val ret_origin =
      let ret_loc = Env.locate lam_env ctx.source ret_origin in
      recorded_returns := (ret_path, ret_store, ret_val) :: !recorded_returns;
      Vc.emit_scope inner (fun b ->
          (match (ret_val, out_ty_opt) with
          | Some term, Some out_ty ->
              ignore
                (Calls.assert_type_invariant ~deep:true b lam_runner ret_store
                   ~location:ret_loc ~moment:Lambda_result out_ty term)
          | _ -> ());
          List.iter
            (fun (key, mode, ty, _) ->
              if mode = Language.Mode.Mut then
                Option.iter
                  (fun term ->
                    ignore
                      (Calls.assert_type_invariant ~deep:true b lam_runner ret_store ~location:ret_loc
                         ~moment:Lambda_mut_parameter ty term))
                  (Locals.find_opt key ret_store.locals))
            param_entries;
          Option.iter
            (fun (clauses, sub, outer_entries, (cb : Mir.callback)) ->
              if cb.ensures <> [] then (
                let base =
                  Spec.bind_clauses lam_runner clauses ~substitution:sub ~entries:outer_entries
                    ~exits:outer_entries ~result:ret_val ()
                in
                let params =
                  List.map
                    (fun (key, mode, ty, entry) ->
                      (ty, entry, if mode = Language.Mode.Mut then Locals.find_opt key ret_store.locals else None))
                    param_entries
                in
                let ens_ctx = bind_callback_inputs base cb.inputs params ~use_exit:true in
                List.iter
                  (fun (ens : Mir.formula) ->
                    let ev = Spec.eval ens_ctx ens in
                    Vc.emit_evaluated b ev;
                    Vc.emit_assert b
                      (Vc.make_check ~cited:(clauses.callee.key, ens.origin) ret_loc
                         (Lambda_promise { promise = Env.quote clauses.callee ens.origin })
                         ev.term))
                  cb.ensures))
            cb_opt;
          List.iter
            (fun (counter, bound) ->
              let spent = Store.lookup_spent ret_store counter in
              let goal =
                match bound with
                | Types.No_more_than limit -> Logic.less_equal spent (Logic.Integer limit)
                | Types.Exactly_cost limit -> Logic.equal spent (Logic.Integer limit)
                | Types.Order_of -> Logic.less_equal spent (Costs.bound (Logic.int 1))
              in
              let counting : Catalog.Prover.counting =
                match counter.counting with Units | At_most -> Upper_bound | Exactly -> Exact
              in
              Vc.emit_assert b
                (Vc.make_check ret_loc (Lambda_cost { counting; type_ = lam_ty }) goal))
            promised)
    in
    let lam_ctx : Places.context =
      {
        ctx with
        runner = lam_runner;
        is_ghost = false;
        spec = None;
        charges = Some lam_tracker;
        termination = None;
        infos = lambda_body.locals;
        provided_mut = [];
        path = [];
        exits = { Places.no_exits with on_return };
      }
    in
    let body_vc, _ = Vc.build (fun b -> lower_statements b lam_ctx lam_store lambda_body.code.statements) in
    let lam_end_mark = Symbols.mark symbols in
    let return_list = List.rev !recorded_returns in
    let varies = Symbols.mentions_fresh_since lam_mark in
    let pre_facts = Vc.collect_assumptions pre_vc in
    let body_facts = Vc.collect_assumptions body_vc in
    let all_facts = pre_facts @ body_facts in
    let bounds, bound_checks =
      List.fold_left
        (fun (bounds, checks) (metric, counter) ->
          let spents = List.map (fun (_, s, _) -> Store.lookup_spent s counter) return_list in
          let most =
            match spents with [] -> Costs.zero | first :: rest -> List.fold_left Logic.larger first rest
          in
          match Costs.find_cost_bound ~varies ~facts:all_facts most with
          | Some bound ->
              let holds_when =
                if Store.is_conditional_counter enclosing_store counter then env.condition else []
              in
              let check_vc =
                Vc.build_block (fun b ->
                    List.iter2
                      (fun (path, _, _) spent ->
                        Vc.emit_scope b (fun inner ->
                            Vc.emit_guard inner (Logic.conjunction path);
                            Vc.emit_assert inner
                              (Vc.make_check ~holds_when location (Lambda_call_above_bound { metric })
                                 (Logic.less_equal spent bound))))
                      return_list spents)
              in
              ((metric, bound) :: bounds, checks @ check_vc)
          | None -> (bounds, checks))
        ([], []) operand_counters
    in
    Charges.note_lambda_cost ctx.lambda_costs lam_term
      ~captures:(List.map (fun (c, _, _, _) -> c) captures)
      ~assumes_recursive_costs:(Charges.count_recursive_costs_assumed lam_tracker > rec_mark)
      ~bounds;
    Vc.emit_scope vc (fun inner ->
        Vc.emit_block inner pre_vc;
        Vc.emit_block inner body_vc;
        Vc.emit_block inner bound_checks);
    Option.iter
      (fun fn_type ->
        generalize_lambda vc symbols ~fn_type ~lam_ty ~lam_term ~start_mark:lam_mark
          ~end_mark:lam_end_mark ~start_decl_mark:lam_decl_mark ~param_entries ~premises:pre_facts
          ~body_facts ~returns:return_list ~may_abort:body_may_abort)
      fn_type_opt

let emit_named_axioms vc (ctx : Places.context) ~(definition : Callee.definition)
    ~(contract : Contracts.contract) ~(fn_type : Types.function_type) ~fn_ty ~fn_val =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let may_abort = Callee.may_abort env definition in
  let input_binders =
    List.mapi
      (fun i (mode, ty) ->
        (i, mode, Types.erase_views ty, Symbols.fresh_name symbols ("named_in_" ^ string_of_int i)))
      fn_type.inputs
  in
  let mut_binders =
    List.filter_map
      (fun (i, mode, ty, _) ->
        if mode = Language.Mode.Mut then
          Some (i, (Symbols.fresh_name symbols ("named_out_" ^ string_of_int i), Encoding.sort_of ty))
        else None)
      input_binders
  in
  let res_binder =
    if returns_value fn_type then
      Some (Symbols.fresh_name symbols "named_res", Encoding.sort_of fn_type.output)
    else None
  in
  let entries = List.map (fun (i, _, _, s) -> (i, Logic.Symbol s)) input_binders in
  let exits =
    List.map
      (fun (i, _, _, in_s) ->
        match List.assoc_opt i mut_binders with
        | Some (out_s, _) -> (i, Logic.Symbol out_s)
        | None -> (i, Logic.Symbol in_s))
      input_binders
  in
  let res_term =
    match res_binder with Some (s, _) -> Logic.Symbol s | None -> Logic.Apply (Logic.Symbol.Unit, [])
  in
  let entry_clauses = Contracts.select_precondition_clauses contract in
  let entry_sub = definition.substitution_of entry_clauses in
  let mark = Symbols.mark symbols in
  let req_ctx =
    Spec.bind_clauses ctx.runner entry_clauses ~substitution:entry_sub ~entries ~exits:entries
      ~result:None ()
  in
  let req_terms =
    List.filter_map
      (fun (req : Mir.requirement) ->
        match Conditions.decide env ~substitution:entry_sub req.clause.holds_when with
        | Always | In_run _ -> Some (ctx.runner.eval_spec ~in_axiom:true req_ctx req.clause).term
        | Elsewhere _ -> None)
      entry_clauses.requires
  in
  let valid_terms =
    List.map
      (fun (_, _, ty, s) ->
        Logic.( &&& ) (Encoding.make_in_range ty (Logic.Symbol s)) (Validity_theory.make_valid_term env ty (Logic.Symbol s)))
      input_binders
  in
  if not may_abort then (
    if is_in_the_logic fn_type && contract.is_logic_function then (
      let param_binders = List.map (fun (_, _, ty, s) -> (s, Encoding.sort_of ty)) input_binders in
      let param_terms = List.map (fun (s, _) -> Logic.Symbol s) param_binders in
      let sorts = List.map snd param_binders in
      let fn_sym = Logic.Symbol.Function { callee = definition.path; type_arguments = definition.type_arguments } in
      let can_call_sym = Logic.Symbol.Can_call { callee = definition.path; type_arguments = definition.type_arguments } in
      Symbols.declare symbols (Logic.Function (fn_sym, sorts, Encoding.sort_of fn_type.output));
      Symbols.declare symbols (Logic.Function (can_call_sym, sorts, Logic.Bool));
      Vc.emit_note vc (Register_contract { definition; contract; function_symbol = fn_sym; can_call_symbol = can_call_sym });
      Vc.emit_assume vc
        (Logic.forall (param_binders, Logic.equal (apply_function fn_type fn_val param_terms) (Logic.Apply (fn_sym, param_terms))));
      Vc.emit_assume vc
        (Logic.forall ~trigger:[ Logic.Apply (fn_sym, param_terms) ]
           (param_binders, Logic.( ==> ) (Logic.conjunction (valid_terms @ req_terms)) (Logic.Apply (can_call_sym, param_terms)))));
    emit_logic_link vc symbols fn_type fn_ty fn_val);
  let ens_terms =
    if Path.equal definition.path env.current then []
    else
      List.concat_map
        (fun (cs : Contracts.clauses) ->
          let cs_sub = definition.substitution_of cs in
          let ens_ctx =
            Spec.bind_clauses ctx.runner cs ~substitution:cs_sub ~entries ~exits
              ~result:(Some res_term) ()
          in
          List.filter_map
            (fun (f : Mir.formula) ->
              match Conditions.decide env ~substitution:cs_sub f.holds_when with
              | Always | In_run _ -> Some (ctx.runner.eval_spec ~in_axiom:true ens_ctx f).term
              | Elsewhere _ -> None)
            cs.ensures)
        (Contracts.list_clause_sets contract)
  in
  if
    ens_terms <> []
    && not (List.exists (Symbols.mentions_fresh_since mark) (req_terms @ ens_terms))
  then
    let holds =
      make_callback_ensures_term fn_type fn_val (Encoding.sort_of fn_ty)
        (List.map
           (fun (i, mode, ty, in_s) ->
             let ex = Option.map (fun (s, _) -> Logic.Symbol s) (List.assoc_opt i mut_binders) in
             (mode, ty, Logic.Symbol in_s, ex))
           input_binders)
        res_term
    in
    let binders =
      List.map (fun (_, _, ty, s) -> (s, Encoding.sort_of ty)) input_binders
      @ List.map snd mut_binders @ Option.to_list res_binder
    in
    Vc.emit_assume vc
      (Logic.forall ~trigger:[ holds ]
         ( binders,
           Logic.( ==> ) holds (Logic.( ==> ) (Logic.conjunction (valid_terms @ req_terms)) (Logic.conjunction ens_terms)) ))

let verify_function_ref vc (ctx : Places.context) ~path ~instantiation ~fn_ty ~fn_val ~cb_opt
    ~check_escaping ~origin =
  let env = ctx.runner.env in
  let location = Env.locate env ctx.source origin in
  let callee =
    Callee.resolve env ctx.substitution (Core.Function { path; instantiation }) ~lends:None
      ~uses:Types.no_capabilities
  in
  match (callee.target, fn_ty) with
  | Definition definition, Types.Function fn_type ->
      if env.condition = [] && Types.states_no_allocation fn_type.costs && Callee.may_abort env definition
      then
        Vc.emit_assert vc
          (Vc.make_check location (May_not_return_under_no_allocation (Named_function path))
             (Logic.Boolean false));
      Option.iter
        (fun (contract : Contracts.contract) ->
          let bounds =
            List.filter_map
              (fun metric ->
                List.find_map
                  (fun (cs : Contracts.clauses) ->
                    List.find_map
                      (fun (cost : Mir.cost) ->
                        if cost.resource = Metric metric && not cost.amortized then
                          let f = match cost.bound with Order_of f | At_most f | Exactly f -> f in
                          try
                            let t, _, notes =
                              Spec.eval_formula ctx.runner ~in_axiom:false ~source:cs.callee
                                ~substitution:(definition.substitution_of cs) ~self:None ~locals:[]
                                ~result:None ~binders:[] f
                            in
                            Vc.emit_notes vc notes;
                            Some (metric, t)
                          with Env.Unsupported _ -> None
                        else None)
                      cs.costs)
                  (Contracts.list_clause_sets contract))
              [ Language.Metric.Time; Allocations; Allocated_bytes ]
          in
          if bounds <> [] then
            Charges.note_lambda_cost ctx.lambda_costs fn_val ~captures:[]
              ~assumes_recursive_costs:false ~bounds;
          emit_named_axioms vc ctx ~definition ~contract ~fn_type ~fn_ty ~fn_val;
          if check_escaping || Option.is_some cb_opt then (
            let entry_clauses = Contracts.select_precondition_clauses contract in
            let entry_sub = definition.substitution_of entry_clauses in
            let use : Catalog.Prover.function_use =
              if Option.is_some cb_opt then Passed_for_parameter else Used_as_value fn_ty
            in
            check_contract_subtyping vc ctx ~location ~inputs:fn_type.inputs ~output:fn_type.output
              ~expected_cb:cb_opt
              ~list_modified:(Contracts.list_modified_parts env path)
              ~check_actual_requires:(fun inner fresh_inputs ->
                let entries = List.mapi (fun i (_, _, t) -> (i, t)) fresh_inputs in
                let req_ctx =
                  Spec.bind_clauses ctx.runner entry_clauses ~substitution:entry_sub ~entries
                    ~exits:entries ~result:None ()
                in
                List.iter
                  (fun (req : Mir.requirement) ->
                    let ev = Spec.eval req_ctx req.clause in
                    Vc.emit_evaluated inner ev;
                    Vc.emit_assert inner
                      (Vc.make_check ~cited:(entry_clauses.callee.key, req.clause.origin) location
                         (Function_requirement
                            {
                              function_ = Named_function path;
                              clause = Env.quote entry_clauses.callee req.clause.origin;
                              use;
                            })
                         ev.term))
                  entry_clauses.requires)
              ~assume_actual_ensures:(fun inner exit_params _ res_term ->
                let entries = List.mapi (fun i (_, _, e, _) -> (i, e)) exit_params in
                let exits = List.mapi (fun i (_, _, e, ex) -> (i, Option.value ex ~default:e)) exit_params in
                List.iter
                  (fun (cs : Contracts.clauses) ->
                    let ens_ctx =
                      Spec.bind_clauses ctx.runner cs ~substitution:(definition.substitution_of cs)
                        ~entries ~exits ~result:(Some res_term) ()
                    in
                    assume_formulas inner ens_ctx cs.ensures)
                  (Contracts.list_clause_sets contract))
              ~unpromised:(Ensures_may_not_promise path)))
        definition.contract
  | _ -> ()

let check_callback_param_subtyping vc (ctx : Places.context) store ~location ~fn_type ~arg_name ~arg_cb ~inherited
    ~expected_cb ~use =
  let cb_source, base =
    make_callback_base ctx.runner ~source:ctx.source ~substitution:ctx.substitution store inherited
  in
  check_contract_subtyping vc ctx ~location ~inputs:fn_type.Types.inputs ~output:fn_type.output
    ~expected_cb
    ~list_modified:(Types.list_function_modified_parts fn_type)
    ~check_actual_requires:(fun inner fresh_inputs ->
      let params = List.map (fun (_, ty, t) -> (ty, t, None)) fresh_inputs in
      let req_ctx = bind_callback_inputs base arg_cb.Mir.inputs params ~use_exit:false in
      List.iter
        (fun (req : Mir.formula) ->
          let ev = Spec.eval req_ctx req in
          Vc.emit_evaluated inner ev;
          Vc.emit_assert inner
            (Vc.make_check location
               (Function_requirement
                  { function_ = Callback_parameter arg_name; clause = Env.quote cb_source req.origin; use })
               ev.term))
        arg_cb.requires)
    ~assume_actual_ensures:(fun inner exit_params _ res_term ->
      let _, ens_base =
        make_callback_base ctx.runner ~source:ctx.source ~substitution:ctx.substitution ~result:res_term
          store inherited
      in
      let params = List.map (fun (_, ty, e, ex) -> (ty, e, ex)) exit_params in
      assume_formulas inner (bind_callback_inputs ens_base arg_cb.inputs params ~use_exit:true) arg_cb.ensures)
    ~unpromised:(Type_may_not_promise arg_name)

let check_escaping_callback vc (ctx : Places.context) (store : Store.t) ~term ~fn_ty =
  match (Store.find_callable store term, fn_ty) with
  | Some (Callback_parameter { name; contract = { requires = first :: _; _ } as arg_cb; inherited }),
    Types.Function fn_type ->
      let cb_source = match inherited with Some ic -> ic.cb_source | None -> ctx.source in
      let location = Env.locate ctx.runner.env cb_source first.origin in
      check_callback_param_subtyping vc ctx store ~location ~fn_type ~arg_name:name ~arg_cb
        ~inherited ~expected_cb:None ~use:(Used_as_value fn_ty)
  | _ -> ()

let find_callee_callback (callee : Callee.t) (values : Store.passed_arg list) position =
  match callee.target with
  | Definition definition ->
      Option.bind definition.contract (fun contract ->
          let entries = List.map (fun (a : Store.passed_arg) -> (a.position, a.term)) values in
          let try_clauses (cs : Contracts.clauses) =
            Option.map
              (fun cb -> (cs, definition.substitution_of cs, entries, cb))
              (List.assoc_opt position cs.callbacks)
          in
          match try_clauses contract.callee_clauses with
          | Some _ as hit -> hit
          | None -> Option.bind contract.trait_clauses try_clauses)
  | Function_value | Intrinsic _ -> None

let verify_callback_arguments ~lower_statements vc (ctx : Places.context) (store : Store.t)
    (callee : Callee.t) (values : Store.passed_arg list) ~arg_origins ~call_origin =
  List.iter
    (fun (arg : Store.passed_arg) ->
      let cb_opt = find_callee_callback callee values arg.position in
      let origin = Option.value (Option.join (List.nth_opt arg_origins arg.position)) ~default:call_origin in
      match Store.find_callable store arg.term with
      | Some (Lambda_body { body; captures; type_ }) ->
          verify_lambda ~lower_statements vc ctx store ~body_index:body ~captures ~lam_ty:type_
            ~lam_term:arg.term ~cb_opt ~lam_origin:origin
      | Some (Named_function { path; instantiation; type_ }) ->
          verify_function_ref vc ctx ~path ~instantiation ~fn_ty:type_ ~fn_val:arg.term ~cb_opt
            ~check_escaping:true ~origin
      | Some (Callback_parameter { name = arg_name; contract = arg_cb; inherited })
        when Option.is_some cb_opt || arg_cb.requires <> [] -> (
          match arg.type_ with
          | Types.Function fn_type ->
              let location = Env.locate ctx.runner.env ctx.source origin in
              check_callback_param_subtyping vc ctx store ~location ~fn_type ~arg_name ~arg_cb
                ~inherited ~expected_cb:cb_opt ~use:Passed_for_parameter
          | _ -> ())
      | Some (Callback_parameter _ | Unknown_callable) | None -> (
          match (cb_opt, arg.type_) with
          | Some (_, _, _, cb), Types.Function fn_type when cb.ensures <> [] ->
              let location = Env.locate ctx.runner.env ctx.source origin in
              check_contract_subtyping vc ctx ~location ~inputs:fn_type.inputs ~output:fn_type.output
                ~expected_cb:cb_opt
                ~list_modified:(Types.list_function_modified_parts fn_type)
                ~check_actual_requires:(fun _ _ -> ())
                ~assume_actual_ensures:(fun _ _ _ _ -> ())
                ~unpromised:Nothing_promises
          | _ -> ()))
    values

let lower_indirect_call vc (ctx : Places.context) (store : Store.t) ~callee_term ~fn_ty
    ~(values : Store.passed_arg list) ~origin ~result_type ~declared_result_type =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let location = Env.locate env ctx.source origin in
  match fn_ty with
  | Types.Function fn_type ->
      let knowledge = Store.find_callable store callee_term in
      let is_spec = Option.is_some ctx.spec in
      let is_ghost = is_spec || ctx.is_ghost in
      let store =
        if is_ghost then store
        else
          List.fold_left
            (fun s (arg : Store.passed_arg) ->
              Calls.assert_type_invariant ~deep:true vc ctx.runner s ~location
                ~moment:(When_passed { at = location; callee = None })
                arg.type_ arg.term)
            store values
      in
      (if not is_spec then
         match knowledge with
         | Some (Callback_parameter { name; contract = cb; inherited }) ->
             let cb_source, base =
               make_callback_base ctx.runner ~source:ctx.source ~substitution:ctx.substitution store inherited
             in
             let params = List.map (fun (a : Store.passed_arg) -> (a.type_, a.term, None)) values in
             let req_ctx = bind_callback_inputs base cb.inputs params ~use_exit:false in
             List.iter
               (fun (req : Mir.formula) ->
                 let ev = Spec.eval req_ctx req in
                 Vc.emit_evaluated vc ev;
                 Vc.emit_assert vc
                   (Vc.make_check location
                      (Callback_precondition
                         { name; clause = Env.quote cb_source req.origin; call = { at = location; callee = None } })
                      ev.term))
               cb.requires
         | Some (Named_function { path; instantiation; _ }) -> (
             let resolved =
               Callee.resolve env ctx.substitution (Core.Function { path; instantiation }) ~lends:None
                 ~uses:Types.no_capabilities
             in
             match resolved.target with
             | Definition definition ->
                 Option.iter
                   (fun contract ->
                     let cs = Contracts.select_precondition_clauses contract in
                     let entries = List.map (fun (a : Store.passed_arg) -> (a.position, a.term)) values in
                     let req_ctx =
                       Spec.bind_clauses ctx.runner cs ~substitution:(definition.substitution_of cs)
                         ~entries ~exits:entries ~result:None ()
                     in
                     List.iter
                       (fun (req : Mir.requirement) ->
                         let ev = Spec.eval req_ctx req.clause in
                         Vc.emit_evaluated vc ev;
                         Vc.emit_assert vc
                           (Vc.make_check ~cited:(cs.callee.key, req.clause.origin) location
                              (Precondition_may_fail
                                 {
                                   clause = Env.quote cs.callee req.clause.origin;
                                   call = { at = location; callee = Some path };
                                 })
                              ev.term))
                       cs.requires)
                   definition.contract
             | _ -> ())
         | _ -> ());
      let after_store, pending, written =
        if is_spec then (store, Places.empty_pending_write, [])
        else Calls.havoc_mut vc ctx store values ~list_modified:(Types.list_function_modified_parts fn_type)
      in
      let fn_may_abort =
        Types.may_use (Built_in Panic) fn_type.uses
        || Types.may_use (Built_in Run_forever) fn_type.uses
        ||
        match knowledge with
        | Some (Named_function { path; instantiation; _ }) -> (
            match
              (Callee.resolve env ctx.substitution (Core.Function { path; instantiation }) ~lends:None
                 ~uses:Types.no_capabilities)
                .target
            with
            | Definition def -> Callee.may_abort env def
            | _ -> true)
        | Some (Lambda_body { body; _ }) when body < Array.length ctx.lambdas ->
            Mir.Call_edges.body_may_abort
              { interface = env.lookups.interface; mir = env.lookups.mir }
              ctx.substitution ~lambdas:ctx.lambdas ctx.lambdas.(body) ~may_abort:env.lookups.may_abort
        | _ -> not (Types.states_no_allocation fn_type.costs)
      in
      let is_unspecified_ghost = is_ghost && fn_may_abort in
      let is_pure_fn = is_in_the_logic fn_type in
      let result =
        if is_pure_fn then
          let sorts = List.map (fun (a : Store.passed_arg) -> Encoding.sort_of a.type_) values in
          Logic.Apply
            ( Logic.Symbol.Apply (sorts @ [ Encoding.sort_of result_type ]),
              callee_term :: List.map (fun (a : Store.passed_arg) -> a.term) values )
        else Logic.Symbol (Symbols.fresh symbols "call_result" (Encoding.sort_of result_type))
      in
      let after_store =
        if is_unspecified_ghost then after_store
        else (
          Vc.emit_assume vc (Encoding.make_in_range result_type result);
          if is_spec then after_store
          else (
            Vc.emit_assume vc (Validity_theory.make_valid_term env result_type result);
            Store.note_valid after_store result_type result))
      in
      (if not is_unspecified_ghost then
         match knowledge with
         | Some (Callback_parameter { contract = cb; inherited; _ }) ->
             let _, base =
               make_callback_base ctx.runner ~source:ctx.source ~substitution:ctx.substitution ~result
                 after_store inherited
             in
             let params =
               List.map (fun (a : Store.passed_arg) -> (a.type_, a.term, List.assoc_opt a.position written)) values
             in
             assume_formulas vc (bind_callback_inputs base cb.inputs params ~use_exit:true) cb.ensures
         | _ -> ());
      if (not is_spec) && not is_unspecified_ghost then
        Vc.emit_assume vc
          (make_callback_ensures_term fn_type callee_term (Encoding.sort_of fn_ty)
             (List.map
                (fun (a : Store.passed_arg) -> (a.mode, a.type_, a.term, List.assoc_opt a.position written))
                values)
             result);
      let after_store = Places.finalize_write vc after_store pending in
      let after_store =
        match ctx.charges with
        | Some tracker when not ctx.is_ghost ->
            Charges.spend_indirect_call vc tracker after_store ~location fn_type callee_term values
              ~changed:written ~result_type:declared_result_type ~result
        | _ -> after_store
      in
      (after_store, result)
  | _ -> Env.raise_unsupported location Unreadable_function_value
