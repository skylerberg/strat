type expected = Contracts.clauses * Types.substitution * (int * Logic.term) list * Mir.callback

type relation_binders = {
  inputs : (int * Language.Mode.t * Types.ty * Logic.symbol) list;
  muts : (int * (Logic.symbol * Logic.sort)) list;
  result_binder : (Logic.symbol * Logic.sort) option;
  entries : (int * Logic.term) list;
  exits : (int * Logic.term) list;
  result_term : Logic.term;
  all_binders : (Logic.symbol * Logic.sort) list;
}

let returns_value (fn_type : Types.function_type) = not (Types.equal fn_type.output Types.unit)

let is_in_the_logic (fn_type : Types.function_type) =
  fn_type.uses = Types.no_capabilities
  && List.for_all (fun (mode, _) -> mode <> Language.Mode.Mut) fn_type.inputs

let apply_function (fn_type : Types.function_type) callee args =
  let sorts =
    List.map (fun (_, ty) -> Encoding.sort_of ty) fn_type.inputs
    @ [ Encoding.sort_of fn_type.output ]
  in
  Logic.Apply (Logic.Symbol.Apply sorts, callee :: args)

let make_relation_binders symbols prefix (fn_type : Types.function_type) =
  let inputs =
    List.mapi
      (fun index (mode, ty) ->
        ( index,
          mode,
          Types.erase_views ty,
          Symbols.fresh_name symbols (prefix ^ "_in_" ^ string_of_int index) ))
      fn_type.inputs
  in
  let muts =
    List.filter_map
      (fun (index, mode, ty, _) ->
        if mode = Language.Mode.Mut then
          Some
            ( index,
              ( Symbols.fresh_name symbols (prefix ^ "_out_" ^ string_of_int index),
                Encoding.sort_of ty ) )
        else None)
      inputs
  in
  let result_binder =
    if returns_value fn_type then
      Some (Symbols.fresh_name symbols (prefix ^ "_res"), Encoding.sort_of fn_type.output)
    else None
  in
  let entries = List.map (fun (index, _, _, sym) -> (index, Logic.Symbol sym)) inputs in
  let exits =
    List.map
      (fun (index, _, _, sym) ->
        ( index,
          Option.fold ~none:(Logic.Symbol sym)
            ~some:(fun (out, _) -> Logic.Symbol out)
            (List.assoc_opt index muts) ))
      inputs
  in
  let result_term =
    Option.fold
      ~none:(Logic.Apply (Logic.Symbol.Unit, []))
      ~some:(fun (sym, _) -> Logic.Symbol sym)
      result_binder
  in
  let all_binders =
    List.map (fun (_, _, ty, sym) -> (sym, Encoding.sort_of ty)) inputs
    @ List.map snd muts @ Option.to_list result_binder
  in
  { inputs; muts; result_binder; entries; exits; result_term; all_binders }

let make_callback_ensures_term (fn_type : Types.function_type) callee_term callee_sort arg_specs
    result_term =
  let interleaved_sorts, interleaved_terms =
    List.fold_right
      (fun (mode, ty, entry, exit_opt) (sorts, terms) ->
        let sort = Encoding.sort_of ty in
        match (mode, exit_opt) with
        | Language.Mode.Mut, Some exit_term -> (sort :: sort :: sorts, entry :: exit_term :: terms)
        | Language.Mode.Mut, None -> (sort :: sort :: sorts, entry :: entry :: terms)
        | (Read | Own), _ -> (sort :: sorts, entry :: terms))
      arg_specs ([], [])
  in
  let out_sorts, out_terms =
    if returns_value fn_type then ([ Encoding.sort_of fn_type.output ], [ result_term ])
    else ([], [])
  in
  Logic.Apply
    ( Logic.Symbol.Callback_ensures (callee_sort :: (interleaved_sorts @ out_sorts)),
      callee_term :: (interleaved_terms @ out_terms) )

let emit_logic_link vc symbols (fn_type : Types.function_type) fn_ty callee_term =
  if is_in_the_logic fn_type && returns_value fn_type then
    let rb = make_relation_binders symbols "rel" fn_type in
    let holds =
      make_callback_ensures_term fn_type callee_term (Encoding.sort_of fn_ty)
        (List.map (fun (_, mode, ty, sym) -> (mode, ty, Logic.Symbol sym, None)) rb.inputs)
        rb.result_term
    in
    let applied = apply_function fn_type callee_term (List.map snd rb.entries) in
    Vc.emit_assume vc
      (Logic.forall ~trigger:[ holds ]
         (rb.all_binders, Logic.equal holds (Logic.equal rb.result_term applied)))

let bind_callback_inputs (base : Spec.context) (target_inputs : Core.local list)
    (params : (Types.ty * Logic.term * Logic.term option) list) ~use_exit : Spec.context =
  let count = min (List.length target_inputs) (List.length params) in
  let locals, old_locals, types =
    List.fold_left
      (fun (locals, old_locals, types) (cb_local, (ty, entry_term, exit_opt)) ->
        let key = Locals.Core_local cb_local in
        let current = if use_exit then Option.value exit_opt ~default:entry_term else entry_term in
        ( Locals.add key current locals,
          Locals.add key entry_term old_locals,
          Locals.add key ty types ))
      (base.locals, base.old_locals, base.types)
      (List.combine (List.take count target_inputs) (List.take count params))
  in
  { base with locals; old_locals; types }

let bind_expected runner ?result (clauses, sub, outer_entries, (cb : Mir.callback)) params ~use_exit
    =
  let base =
    Spec.bind_clauses runner clauses ~substitution:sub ~entries:outer_entries ~exits:outer_entries
      ~result ()
  in
  bind_callback_inputs base cb.inputs params ~use_exit

let make_callback_base runner ~source ~substitution ?result (store : Store.t)
    (inherited : Store.callback_context option) =
  match inherited with
  | None ->
      ( source,
        Store.to_spec_context runner ~source ~substitution ?result
          { store with locals = store.old_locals } )
  | Some ic ->
      let base_store =
        { Store.empty with locals = ic.cb_locals; old_locals = ic.cb_locals; types = ic.cb_types }
      in
      ( ic.cb_source,
        Store.to_spec_context runner ~source:ic.cb_source ~substitution:ic.cb_substitution ?result
          base_store )

let assume_formulas vc spec_ctx (formulas : Mir.formula list) =
  List.iter
    (fun (formula : Mir.formula) ->
      let ev = Spec.eval spec_ctx formula in
      Vc.emit_notes vc ev.notes;
      Vc.emit_assumes vc ev.assumptions;
      Vc.emit_assume vc ev.term)
    formulas

let assert_formulas ?(assume = false) vc spec_ctx ~make_check (formulas : Mir.formula list) =
  List.iter
    (fun (formula : Mir.formula) ->
      let ev = Spec.eval spec_ctx formula in
      Vc.emit_evaluated vc ev;
      Vc.emit_assert vc (make_check formula ev.term);
      if assume then Vc.emit_assume vc ev.term)
    formulas

let fresh_valid_term vc env symbols label ty =
  let ty = Types.erase_views ty in
  let term = Logic.Symbol (Symbols.fresh symbols label (Encoding.sort_of ty)) in
  Vc.emit_assume vc (Encoding.make_in_range ty term);
  Vc.emit_assume vc (Validity_theory.make_valid_term env ty term);
  (ty, term)

let havoc_mut_inputs vc env symbols ~list_modified fresh_inputs =
  List.mapi
    (fun pos (mode, ty, entry) ->
      match mode with
      | Language.Mode.Mut ->
          let exit_term =
            Calls.havoc_term vc env symbols ~label:"cb_out" (list_modified pos) ty entry
          in
          Vc.emit_assume vc (Encoding.make_in_range ty exit_term);
          Vc.emit_assume vc (Validity_theory.make_valid_term env ty exit_term);
          (mode, ty, entry, Some exit_term)
      | Read | Own -> (mode, ty, entry, None))
    fresh_inputs

let check_subtyping_frame vc env symbols ~prefix ~inputs ~output ~list_modified ~has_ensures
    ~assume_expected_requires ~check_actual_requires ~assume_actual_ensures ~check_expected_ensures
    =
  Vc.emit_scope vc (fun inner ->
      let fresh_inputs =
        List.mapi
          (fun index (mode, ty) ->
            let ty, term = fresh_valid_term inner env symbols (prefix ^ string_of_int index) ty in
            (mode, ty, term))
          inputs
      in
      assume_expected_requires inner fresh_inputs;
      check_actual_requires inner fresh_inputs;
      if has_ensures then (
        let exit_params = havoc_mut_inputs inner env symbols ~list_modified fresh_inputs in
        let res_ty, res_term = fresh_valid_term inner env symbols (prefix ^ "res") output in
        assume_actual_ensures inner exit_params res_ty res_term;
        check_expected_ensures inner exit_params res_term))

let check_contract_subtyping vc (ctx : Places.context) ~location ~inputs ~output ~expected_cb
    ~list_modified ~check_actual_requires ~assume_actual_ensures ~unpromised =
  let has_ensures =
    match expected_cb with Some (_, _, _, (cb : Mir.callback)) -> cb.ensures <> [] | None -> false
  in
  check_subtyping_frame vc ctx.runner.env ctx.runner.symbols ~prefix:"cb_in_" ~inputs ~output
    ~list_modified ~has_ensures
    ~assume_expected_requires:(fun inner fresh_inputs ->
      let entry_params = List.map (fun (_, ty, term) -> (ty, term, None)) fresh_inputs in
      Option.iter
        (fun ((_, _, _, (cb : Mir.callback)) as exp) ->
          assume_formulas inner
            (bind_expected ctx.runner exp entry_params ~use_exit:false)
            cb.requires)
        expected_cb)
    ~check_actual_requires ~assume_actual_ensures
    ~check_expected_ensures:(fun inner exit_params res_term ->
      Option.iter
        (fun ((clauses, _, _, (cb : Mir.callback)) as exp) ->
          let params = List.map (fun (_, ty, entry, ex) -> (ty, entry, ex)) exit_params in
          let ens_ctx = bind_expected ctx.runner ~result:res_term exp params ~use_exit:true in
          assert_formulas inner ens_ctx cb.ensures ~make_check:(fun ens term ->
              Vc.make_check ~cited:(clauses.callee.key, ens.origin) location
                (Callback_promise { promise = Env.quote clauses.callee ens.origin; unpromised })
                term))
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
  let subst_inputs =
    List.map (fun (m, ty) -> (m, Encoding.substitute_type env substitution ty)) function_type.inputs
  and subst_output = Encoding.substitute_type env substitution function_type.output in
  let own_spec = Some (make_callback_base runner ~source ~substitution store None, own) in
  let trait_spec =
    Option.map
      (fun (ic, cb) -> (make_callback_base runner ~source ~substitution store (Some ic), cb))
      trait
  in
  let with_spec spec ~use_exit ~result params select fn =
    Option.iter
      (fun ((cb_source, base), (cb : Mir.callback)) ->
        fn cb_source
          (bind_callback_inputs { base with Spec.result } cb.inputs params ~use_exit)
          (select cb))
      spec
  in
  let check_direction ~refined ~by ~locate_requires ~describe_requires ~locate_ensures
      ~describe_ensures =
    check_subtyping_frame vc env symbols ~prefix:"impl_cb_in_" ~inputs:subst_inputs
      ~output:subst_output ~list_modified
      ~has_ensures:
        (match refined with Some (_, (cb : Mir.callback)) -> cb.ensures <> [] | None -> false)
      ~assume_expected_requires:(fun inner fresh_inputs ->
        let params = List.map (fun (_, ty, term) -> (ty, term, None)) fresh_inputs in
        with_spec refined ~use_exit:false ~result:None params
          (fun cb -> cb.requires)
          (fun _ -> assume_formulas inner))
      ~check_actual_requires:(fun inner fresh_inputs ->
        let params = List.map (fun (_, ty, term) -> (ty, term, None)) fresh_inputs in
        with_spec by ~use_exit:false ~result:None params
          (fun cb -> cb.requires)
          (fun cb_source spec_ctx ->
            assert_formulas ~assume:true inner spec_ctx ~make_check:(fun formula term ->
                Vc.make_check (locate_requires formula.origin)
                  (describe_requires (Env.quote cb_source formula.origin))
                  term)))
      ~assume_actual_ensures:(fun inner exit_params _ res_term ->
        let params = List.map (fun (_, ty, entry, ex) -> (ty, entry, ex)) exit_params in
        with_spec by ~use_exit:true ~result:(Some res_term) params
          (fun cb -> cb.ensures)
          (fun _ -> assume_formulas inner))
      ~check_expected_ensures:(fun inner exit_params res_term ->
        let params = List.map (fun (_, ty, entry, ex) -> (ty, entry, ex)) exit_params in
        with_spec refined ~use_exit:true ~result:(Some res_term) params
          (fun cb -> cb.ensures)
          (fun cb_source spec_ctx ->
            assert_formulas inner spec_ctx ~make_check:(fun formula term ->
                Vc.make_check (locate_ensures formula.origin)
                  (describe_ensures (Env.quote cb_source formula.origin))
                  term)))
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

let check_callback_param_subtyping vc (ctx : Places.context) store ~location ~fn_type ~arg_name
    ~arg_cb ~inherited ~expected_cb ~use =
  let cb_source, base =
    make_callback_base ctx.runner ~source:ctx.source ~substitution:ctx.substitution store inherited
  in
  check_contract_subtyping vc ctx ~location ~inputs:fn_type.Types.inputs ~output:fn_type.output
    ~expected_cb
    ~list_modified:(Types.list_function_modified_parts fn_type)
    ~check_actual_requires:(fun inner fresh_inputs ->
      let params = List.map (fun (_, ty, term) -> (ty, term, None)) fresh_inputs in
      assert_formulas inner (bind_callback_inputs base arg_cb.Mir.inputs params ~use_exit:false)
        arg_cb.requires ~make_check:(fun req term ->
          Vc.make_check location
            (Function_requirement
               {
                 function_ = Callback_parameter arg_name;
                 clause = Env.quote cb_source req.origin;
                 use;
               })
            term))
    ~assume_actual_ensures:(fun inner exit_params _ res_term ->
      let _, ens_base =
        make_callback_base ctx.runner ~source:ctx.source ~substitution:ctx.substitution
          ~result:res_term store inherited
      in
      let params = List.map (fun (_, ty, entry, ex) -> (ty, entry, ex)) exit_params in
      assume_formulas inner
        (bind_callback_inputs ens_base arg_cb.inputs params ~use_exit:true)
        arg_cb.ensures)
    ~unpromised:(Type_may_not_promise arg_name)

let check_escaping_callback vc (ctx : Places.context) (store : Store.t) ~term ~fn_ty =
  match (Store.find_callable store term, fn_ty) with
  | ( Some
        (Callback_parameter { name; contract = { requires = first :: _; _ } as arg_cb; inherited }),
      Types.Function fn_type ) ->
      let cb_source = match inherited with Some ic -> ic.cb_source | None -> ctx.source in
      let location = Env.locate ctx.runner.env cb_source first.origin in
      check_callback_param_subtyping vc ctx store ~location ~fn_type ~arg_name:name ~arg_cb
        ~inherited ~expected_cb:None ~use:(Used_as_value fn_ty)
  | _ -> ()
