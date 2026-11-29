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
      (fun i (mode, ty) ->
        ( i,
          mode,
          Types.erase_views ty,
          Symbols.fresh_name symbols (prefix ^ "_in_" ^ string_of_int i) ))
      fn_type.inputs
  in
  let muts =
    List.filter_map
      (fun (i, mode, ty, _) ->
        if mode = Language.Mode.Mut then
          Some
            ( i,
              (Symbols.fresh_name symbols (prefix ^ "_out_" ^ string_of_int i), Encoding.sort_of ty)
            )
        else None)
      inputs
  in
  let result_binder =
    if returns_value fn_type then
      Some (Symbols.fresh_name symbols (prefix ^ "_res"), Encoding.sort_of fn_type.output)
    else None
  in
  let entries = List.map (fun (i, _, _, sym) -> (i, Logic.Symbol sym)) inputs in
  let exits =
    List.map
      (fun (i, _, _, sym) ->
        ( i,
          Option.fold ~none:(Logic.Symbol sym)
            ~some:(fun (out, _) -> Logic.Symbol out)
            (List.assoc_opt i muts) ))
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
  let havoc pos ty entry =
    let fresh_part ~is_elements part_ty old_part =
      let next = Logic.Symbol (Symbols.fresh symbols "cb_out" (Encoding.sort_of part_ty)) in
      (if is_elements then
         match (Sequences.model_of env part_ty old_part, Sequences.model_of env part_ty next) with
         | Some (elem, old_model), Some (_, new_model) ->
             Vc.emit_assume vc
               (Logic.equal
                  (Sequences.make_length elem new_model)
                  (Sequences.make_length elem old_model))
         | _ -> ());
      next
    in
    let exit_term =
      match list_modified pos with
      | Some parts ->
          List.fold_left
            (fun current (part : Types.modified) ->
              Option.value
                (Encoding.replace_part env ty current part.field_path
                   (fresh_part ~is_elements:part.is_elements))
                ~default:(fresh_part ~is_elements:part.is_elements ty current))
            entry parts
      | None -> fresh_part ~is_elements:false ty entry
    in
    Vc.emit_assume vc (Encoding.make_in_range ty exit_term);
    Vc.emit_assume vc (Validity_theory.make_valid_term env ty exit_term);
    exit_term
  in
  List.mapi
    (fun pos (mode, ty, entry) ->
      match mode with
      | Language.Mode.Mut -> (mode, ty, entry, Some (havoc pos ty entry))
      | Read | Own -> (mode, ty, entry, None))
    fresh_inputs

let declare_fresh_inputs vc env symbols prefix inputs =
  List.mapi
    (fun i (mode, ty) ->
      let ty, term = fresh_valid_term vc env symbols (prefix ^ string_of_int i) ty in
      (mode, ty, term))
    inputs

let resolve_named_definition env substitution path instantiation =
  match
    (Callee.resolve env substitution
       (Core.Function { path; instantiation })
       ~lends:None ~uses:Types.no_capabilities)
      .target
  with
  | Definition definition -> Some definition
  | Function_value | Intrinsic _ -> None

let check_contract_subtyping vc (ctx : Places.context) ~location ~inputs ~output ~expected_cb
    ~list_modified ~check_actual_requires ~assume_actual_ensures ~unpromised =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  Vc.emit_scope vc (fun inner ->
      let fresh_inputs = declare_fresh_inputs inner env symbols "cb_in_" inputs in
      let entry_params = List.map (fun (_, ty, term) -> (ty, term, None)) fresh_inputs in
      Option.iter
        (fun ((_, _, _, (cb : Mir.callback)) as exp) ->
          assume_formulas inner
            (bind_expected ctx.runner exp entry_params ~use_exit:false)
            cb.requires)
        expected_cb;
      check_actual_requires inner fresh_inputs;
      Option.iter
        (fun ((clauses, _, _, (cb : Mir.callback)) as exp) ->
          if cb.ensures <> [] then (
            let exit_params = havoc_mut_inputs inner env symbols ~list_modified fresh_inputs in
            let res_ty, res_term = fresh_valid_term inner env symbols "cb_res" output in
            assume_actual_ensures inner exit_params res_ty res_term;
            let params = List.map (fun (_, ty, entry, ex) -> (ty, entry, ex)) exit_params in
            let ens_ctx = bind_expected ctx.runner ~result:res_term exp params ~use_exit:true in
            assert_formulas inner ens_ctx cb.ensures ~make_check:(fun ens term ->
                Vc.make_check ~cited:(clauses.callee.key, ens.origin) location
                  (Callback_promise { promise = Env.quote clauses.callee ens.origin; unpromised })
                  term)))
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
  in
  let subst_output = Encoding.substitute_type env substitution function_type.output in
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
    Vc.emit_scope vc (fun inner ->
        let fresh_inputs = declare_fresh_inputs inner env symbols "impl_cb_in_" subst_inputs in
        let entry_params = List.map (fun (_, ty, term) -> (ty, term, None)) fresh_inputs in
        with_spec refined ~use_exit:false ~result:None entry_params
          (fun cb -> cb.requires)
          (fun _ -> assume_formulas inner);
        with_spec by ~use_exit:false ~result:None entry_params
          (fun cb -> cb.requires)
          (fun cb_source spec_ctx ->
            assert_formulas ~assume:true inner spec_ctx ~make_check:(fun formula term ->
                Vc.make_check (locate_requires formula.origin)
                  (describe_requires (Env.quote cb_source formula.origin))
                  term));
        if match refined with Some (_, cb) -> cb.ensures <> [] | None -> false then (
          let exit_params =
            List.map
              (fun (_, ty, entry, ex) -> (ty, entry, ex))
              (havoc_mut_inputs inner env symbols ~list_modified fresh_inputs)
          in
          let _, res_term = fresh_valid_term inner env symbols "impl_cb_res" subst_output in
          with_spec by ~use_exit:true ~result:(Some res_term) exit_params
            (fun cb -> cb.ensures)
            (fun _ -> assume_formulas inner);
          with_spec refined ~use_exit:true ~result:(Some res_term) exit_params
            (fun cb -> cb.ensures)
            (fun cb_source spec_ctx ->
              assert_formulas inner spec_ctx ~make_check:(fun formula term ->
                  Vc.make_check (locate_ensures formula.origin)
                    (describe_ensures (Env.quote cb_source formula.origin))
                    term))))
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

let emit_named_axioms vc (ctx : Places.context) ~(definition : Callee.definition)
    ~(contract : Contracts.contract) ~(fn_type : Types.function_type) ~fn_ty ~fn_val =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let rb = make_relation_binders symbols "named" fn_type in
  let entry_clauses = Contracts.select_precondition_clauses contract in
  let entry_sub = definition.substitution_of entry_clauses in
  let mark = Symbols.mark symbols in
  let eval_if_holding sub spec_ctx (formula : Mir.formula) =
    match Conditions.decide env ~substitution:sub formula.holds_when with
    | Always | In_run _ -> Some (ctx.runner.eval_spec ~in_axiom:true spec_ctx formula).term
    | Elsewhere _ -> None
  in
  let req_ctx =
    Spec.bind_clauses ctx.runner entry_clauses ~substitution:entry_sub ~entries:rb.entries
      ~exits:rb.entries ~result:None ()
  in
  let req_terms =
    List.filter_map
      (fun (req : Mir.requirement) -> eval_if_holding entry_sub req_ctx req.clause)
      entry_clauses.requires
  in
  let valid_terms =
    List.map
      (fun (_, _, ty, sym) ->
        Logic.( &&& )
          (Encoding.make_in_range ty (Logic.Symbol sym))
          (Validity_theory.make_valid_term env ty (Logic.Symbol sym)))
      rb.inputs
  in
  if not (Callee.may_abort env definition) then (
    if is_in_the_logic fn_type && contract.is_logic_function then (
      let param_binders = List.map (fun (_, _, ty, sym) -> (sym, Encoding.sort_of ty)) rb.inputs in
      let param_terms = List.map snd rb.entries in
      let sorts = List.map snd param_binders in
      let fn_sym =
        Logic.Symbol.Function
          { callee = definition.path; type_arguments = definition.type_arguments }
      in
      let can_call_sym =
        Logic.Symbol.Can_call
          { callee = definition.path; type_arguments = definition.type_arguments }
      in
      Symbols.declare symbols (Logic.Function (fn_sym, sorts, Encoding.sort_of fn_type.output));
      Symbols.declare symbols (Logic.Function (can_call_sym, sorts, Logic.Bool));
      Vc.emit_note vc
        (Register_contract
           { definition; contract; function_symbol = fn_sym; can_call_symbol = can_call_sym });
      Vc.emit_assume vc
        (Logic.forall
           ( param_binders,
             Logic.equal
               (apply_function fn_type fn_val param_terms)
               (Logic.Apply (fn_sym, param_terms)) ));
      Vc.emit_assume vc
        (Logic.forall
           ~trigger:[ Logic.Apply (fn_sym, param_terms) ]
           ( param_binders,
             Logic.( ==> )
               (Logic.conjunction (valid_terms @ req_terms))
               (Logic.Apply (can_call_sym, param_terms)) )));
    emit_logic_link vc symbols fn_type fn_ty fn_val);
  let ens_terms =
    if Path.equal definition.path env.current then []
    else
      List.concat_map
        (fun (clauses : Contracts.clauses) ->
          let cs_sub = definition.substitution_of clauses in
          let ens_ctx =
            Spec.bind_clauses ctx.runner clauses ~substitution:cs_sub ~entries:rb.entries
              ~exits:rb.exits ~result:(Some rb.result_term) ()
          in
          List.filter_map (eval_if_holding cs_sub ens_ctx) clauses.ensures)
        (Contracts.list_clause_sets contract)
  in
  if
    ens_terms <> [] && not (List.exists (Symbols.mentions_fresh_since mark) (req_terms @ ens_terms))
  then
    let holds =
      make_callback_ensures_term fn_type fn_val (Encoding.sort_of fn_ty)
        (List.map
           (fun (i, mode, ty, in_sym) ->
             ( mode,
               ty,
               Logic.Symbol in_sym,
               Option.map (fun (s, _) -> Logic.Symbol s) (List.assoc_opt i rb.muts) ))
           rb.inputs)
        rb.result_term
    in
    Vc.emit_assume vc
      (Logic.forall ~trigger:[ holds ]
         ( rb.all_binders,
           Logic.( ==> ) holds
             (Logic.( ==> )
                (Logic.conjunction (valid_terms @ req_terms))
                (Logic.conjunction ens_terms)) ))

let eval_named_cost_bounds vc (ctx : Places.context) (definition : Callee.definition) contract =
  List.filter_map
    (fun metric ->
      List.find_map
        (fun (clauses : Contracts.clauses) ->
          List.find_map
            (fun (cost : Mir.cost) ->
              if cost.resource = Metric metric && not cost.amortized then
                let formula = match cost.bound with Order_of f | At_most f | Exactly f -> f in
                try
                  let term, _, notes =
                    Spec.eval_formula ctx.runner ~in_axiom:false ~source:clauses.callee
                      ~substitution:(definition.substitution_of clauses)
                      ~self:None ~locals:[] ~result:None ~binders:[] formula
                  in
                  Vc.emit_notes vc notes;
                  Some (metric, term)
                with Env.Unsupported _ -> None
              else None)
            clauses.costs)
        (Contracts.list_clause_sets contract))
    [ Language.Metric.Time; Allocations; Allocated_bytes ]

let verify_function_ref vc (ctx : Places.context) ~path ~instantiation ~fn_ty ~fn_val ~cb_opt
    ~check_escaping ~origin =
  let env = ctx.runner.env in
  let location = Env.locate env ctx.source origin in
  match (resolve_named_definition env ctx.substitution path instantiation, fn_ty) with
  | Some definition, Types.Function fn_type ->
      if
        env.condition = []
        && Types.states_no_allocation fn_type.costs
        && Callee.may_abort env definition
      then
        Vc.emit_assert vc
          (Vc.make_check location (May_not_return_under_no_allocation (Named_function path))
             (Logic.Boolean false));
      Option.iter
        (fun (contract : Contracts.contract) ->
          let bounds = eval_named_cost_bounds vc ctx definition contract in
          if bounds <> [] then
            Charges.note_lambda_cost ctx.lambda_costs fn_val ~captures:[]
              ~assumes_recursive_costs:false ~bounds;
          emit_named_axioms vc ctx ~definition ~contract ~fn_type ~fn_ty ~fn_val;
          if check_escaping || Option.is_some cb_opt then
            let entry_clauses = Contracts.select_precondition_clauses contract in
            let entry_sub = definition.substitution_of entry_clauses in
            let use : Catalog.Prover.function_use =
              if Option.is_some cb_opt then Passed_for_parameter else Used_as_value fn_ty
            in
            check_contract_subtyping vc ctx ~location ~inputs:fn_type.inputs ~output:fn_type.output
              ~expected_cb:cb_opt
              ~list_modified:(Contracts.list_modified_parts env path)
              ~check_actual_requires:(fun inner fresh_inputs ->
                let entries = List.mapi (fun i (_, _, term) -> (i, term)) fresh_inputs in
                let req_ctx =
                  Spec.bind_clauses ctx.runner entry_clauses ~substitution:entry_sub ~entries
                    ~exits:entries ~result:None ()
                in
                assert_formulas inner req_ctx
                  (List.map (fun (req : Mir.requirement) -> req.clause) entry_clauses.requires)
                  ~make_check:(fun formula term ->
                    Vc.make_check
                      ~cited:(entry_clauses.callee.key, formula.origin)
                      location
                      (Function_requirement
                         {
                           function_ = Named_function path;
                           clause = Env.quote entry_clauses.callee formula.origin;
                           use;
                         })
                      term))
              ~assume_actual_ensures:(fun inner exit_params _ res_term ->
                let entries = List.mapi (fun i (_, _, entry, _) -> (i, entry)) exit_params in
                let exits =
                  List.mapi
                    (fun i (_, _, entry, ex) -> (i, Option.value ex ~default:entry))
                    exit_params
                in
                List.iter
                  (fun (clauses : Contracts.clauses) ->
                    let ens_ctx =
                      Spec.bind_clauses ctx.runner clauses
                        ~substitution:(definition.substitution_of clauses)
                        ~entries ~exits ~result:(Some res_term) ()
                    in
                    assume_formulas inner ens_ctx clauses.ensures)
                  (Contracts.list_clause_sets contract))
              ~unpromised:(Ensures_may_not_promise path))
        definition.contract
  | _ -> ()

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

let lower_indirect_call vc (ctx : Places.context) (store : Store.t) ~callee_term ~fn_ty
    ~(values : Store.passed_arg list) ~origin ~result_type ~declared_result_type =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let location = Env.locate env ctx.source origin in
  match fn_ty with
  | Types.Function fn_type ->
      let knowledge = Store.find_callable store callee_term in
      let named_def =
        match knowledge with
        | Some (Named_function { path; instantiation; _ }) ->
            Option.map
              (fun def -> (path, def))
              (resolve_named_definition env ctx.substitution path instantiation)
        | _ -> None
      in
      let is_spec = Option.is_some ctx.spec in
      let is_ghost = is_spec || ctx.is_ghost in
      let store =
        if is_ghost then store
        else Calls.check_argument_invariants vc ctx.runner store ~location values
      in
      (if not is_spec then
         match (knowledge, named_def) with
         | Some (Callback_parameter { name; contract = cb; inherited }), _ ->
             let cb_source, base =
               make_callback_base ctx.runner ~source:ctx.source ~substitution:ctx.substitution store
                 inherited
             in
             let params =
               List.map (fun (arg : Store.passed_arg) -> (arg.type_, arg.term, None)) values
             in
             assert_formulas vc (bind_callback_inputs base cb.inputs params ~use_exit:false)
               cb.requires ~make_check:(fun req term ->
                 Vc.make_check location
                   (Callback_precondition
                      {
                        name;
                        clause = Env.quote cb_source req.origin;
                        call = { at = location; callee = None };
                      })
                   term)
         | _, Some (path, definition) ->
             Option.iter
               (fun contract ->
                 let clauses = Contracts.select_precondition_clauses contract in
                 let entries =
                   List.map (fun (arg : Store.passed_arg) -> (arg.position, arg.term)) values
                 in
                 let req_ctx =
                   Spec.bind_clauses ctx.runner clauses
                     ~substitution:(definition.substitution_of clauses)
                     ~entries ~exits:entries ~result:None ()
                 in
                 assert_formulas vc req_ctx
                   (List.map (fun (req : Mir.requirement) -> req.clause) clauses.requires)
                   ~make_check:(fun formula term ->
                     Vc.make_check
                       ~cited:(clauses.callee.key, formula.origin)
                       location
                       (Precondition_may_fail
                          {
                            clause = Env.quote clauses.callee formula.origin;
                            call = { at = location; callee = Some path };
                          })
                       term))
               definition.contract
         | _ -> ());
      let after_store, pending, written =
        if is_spec then (store, Places.empty_pending_write, [])
        else
          Calls.havoc_mut vc ctx store values
            ~list_modified:(Types.list_function_modified_parts fn_type)
      in
      let fn_may_abort =
        Types.may_use (Built_in Panic) fn_type.uses
        || Types.may_use (Built_in Run_forever) fn_type.uses
        ||
        match (knowledge, named_def) with
        | _, Some (_, def) -> Callee.may_abort env def
        | Some (Named_function _), None -> true
        | Some (Lambda_body { body; _ }), _ when body < Array.length ctx.lambdas ->
            Mir.Call_edges.body_may_abort
              { interface = env.lookups.interface; mir = env.lookups.mir }
              ctx.substitution ~lambdas:ctx.lambdas ctx.lambdas.(body)
              ~may_abort:env.lookups.may_abort
        | _ -> not (Types.states_no_allocation fn_type.costs)
      in
      let is_unspecified_ghost = is_ghost && fn_may_abort in
      let result =
        if is_in_the_logic fn_type then
          apply_function fn_type callee_term
            (List.map (fun (arg : Store.passed_arg) -> arg.term) values)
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
               make_callback_base ctx.runner ~source:ctx.source ~substitution:ctx.substitution
                 ~result after_store inherited
             in
             let params =
               List.map
                 (fun (arg : Store.passed_arg) ->
                   (arg.type_, arg.term, List.assoc_opt arg.position written))
                 values
             in
             assume_formulas vc
               (bind_callback_inputs base cb.inputs params ~use_exit:true)
               cb.ensures
         | _ -> ());
      if (not is_spec) && not is_unspecified_ghost then
        Vc.emit_assume vc
          (make_callback_ensures_term fn_type callee_term (Encoding.sort_of fn_ty)
             (List.map
                (fun (arg : Store.passed_arg) ->
                  (arg.mode, arg.type_, arg.term, List.assoc_opt arg.position written))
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
