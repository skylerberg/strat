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

let emit_logic_link (state : State.t) (fn_type : Types.function_type) fn_ty callee_term =
  if is_in_the_logic fn_type && returns_value fn_type then
    let rb = make_relation_binders (State.symbols state) "rel" fn_type in
    let holds =
      make_callback_ensures_term fn_type callee_term (Encoding.sort_of fn_ty)
        (List.map (fun (_, mode, ty, sym) -> (mode, ty, Logic.Symbol sym, None)) rb.inputs)
        rb.result_term
    in
    let applied = apply_function fn_type callee_term (List.map snd rb.entries) in
    State.assume state
      (Logic.forall ~trigger:[ holds ]
         (rb.all_binders, Logic.equal holds (Logic.equal rb.result_term applied)))

let bind_callback_inputs (base : State.t) (target_inputs : Core.local list)
    (params : (Types.ty * Logic.term * Logic.term option) list) ~use_exit : State.t =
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

let bind_expected (state : State.t) ?result (clauses, sub, outer_entries, (cb : Mir.callback))
    params ~use_exit =
  let base =
    State.bind_clauses state clauses ~substitution:sub ~entries:outer_entries ~exits:outer_entries
      ~result ()
  in
  bind_callback_inputs base cb.inputs params ~use_exit

let make_callback_base ?result (state : State.t) (inherited : State.callback_context option) =
  match inherited with
  | None ->
      ( state.source,
        State.in_spec ?result
          { state with locals = state.old_locals; aliases = Locals.empty; termination = None } )
  | Some inherited_ctx ->
      ( inherited_ctx.cb_source,
        State.in_spec ~source:inherited_ctx.cb_source ~substitution:inherited_ctx.cb_substitution
          ?result
          {
            state with
            locals = inherited_ctx.cb_locals;
            old_locals = inherited_ctx.cb_locals;
            types = inherited_ctx.cb_types;
            aliases = Locals.empty;
            termination = None;
          } )

let assume_formulas (target_state : State.t) (formula_state : State.t) (formulas : Mir.formula list)
    =
  let eval_state =
    { formula_state with sink = target_state.sink; condition = target_state.condition }
  in
  List.iter
    (fun (formula : Mir.formula) ->
      Option.iter
        (fun holds_when ->
          let term =
            State.eval_formula (State.in_spec ~holds_when eval_state) ~emit_checks:false formula
          in
          State.assume target_state term)
        (State.decide_clause_condition target_state ~substitution:formula_state.substitution
           formula.holds_when))
    formulas

let assert_formulas (target_state : State.t) (formula_state : State.t) ~make_check
    (formulas : Mir.formula list) =
  let eval_state =
    { formula_state with sink = target_state.sink; condition = target_state.condition }
  in
  List.iter
    (fun (formula : Mir.formula) ->
      Option.iter
        (fun holds_when ->
          let term =
            State.eval_formula (State.in_spec ~holds_when eval_state) ~emit_checks:true formula
          in
          State.assert_ target_state (make_check ~holds_when formula term))
        (State.decide_clause_condition target_state ~substitution:formula_state.substitution
           formula.holds_when))
    formulas

let fresh_valid_term (state : State.t) label ty =
  let ty = Types.erase_views ty in
  let term = Symbols.fresh (State.symbols state) label (Encoding.sort_of ty) in
  State.assume state (Encoding.make_in_range ty term);
  State.assume state (Validity_theory.make_valid_term state.env ty term);
  (ty, term)

let havoc_mut_inputs (state : State.t) ~list_modified fresh_inputs =
  List.mapi
    (fun pos (mode, ty, entry) ->
      match mode with
      | Language.Mode.Mut ->
          let exit_term = Calls.havoc_term state ~label:"cb_out" (list_modified pos) ty entry in
          State.assume state (Encoding.make_in_range ty exit_term);
          State.assume state (Validity_theory.make_valid_term state.env ty exit_term);
          (mode, ty, entry, Some exit_term)
      | Read | Own -> (mode, ty, entry, None))
    fresh_inputs

type contract_spec = {
  has_ensures : bool;
  assume_requires : State.t -> (Types.ty * Logic.term * Logic.term option) list -> unit;
  assert_requires : State.t -> (Types.ty * Logic.term * Logic.term option) list -> unit;
  assume_ensures :
    State.t -> (Types.ty * Logic.term * Logic.term option) list -> Logic.term -> unit;
  assert_ensures : State.t -> (Types.ty * Logic.term * Logic.term option) list -> Logic.term -> unit;
}

let empty_spec =
  {
    has_ensures = false;
    assume_requires = (fun _ _ -> ());
    assert_requires = (fun _ _ -> ());
    assume_ensures = (fun _ _ _ -> ());
    assert_ensures = (fun _ _ _ -> ());
  }

let spec_of_callback (state : State.t) ~inherited (cb : Mir.callback) ~make_req_check
    ~make_ens_check =
  let cb_source, entry_base = make_callback_base state inherited in
  let bind_exit params res_term =
    let _, base = make_callback_base ~result:res_term state inherited in
    bind_callback_inputs base cb.inputs params ~use_exit:true
  in
  {
    has_ensures = cb.ensures <> [];
    assume_requires =
      (fun target_state params ->
        assume_formulas target_state
          (bind_callback_inputs entry_base cb.inputs params ~use_exit:false)
          cb.requires);
    assert_requires =
      (fun target_state params ->
        assert_formulas target_state
          (bind_callback_inputs entry_base cb.inputs params ~use_exit:false)
          ~make_check:(make_req_check cb_source) cb.requires);
    assume_ensures =
      (fun target_state params res ->
        assume_formulas target_state (bind_exit params res) cb.ensures);
    assert_ensures =
      (fun target_state params res ->
        assert_formulas target_state (bind_exit params res) ~make_check:(make_ens_check cb_source)
          cb.ensures);
  }

let spec_of_expected ~location ~unpromised ((clauses, _, _, (cb : Mir.callback)) as exp) =
  {
    has_ensures = cb.ensures <> [];
    assume_requires =
      (fun target_state params ->
        assume_formulas target_state
          (bind_expected target_state exp params ~use_exit:false)
          cb.requires);
    assert_requires = (fun _ _ -> ());
    assume_ensures = (fun _ _ _ -> ());
    assert_ensures =
      (fun target_state params res ->
        assert_formulas target_state
          (bind_expected target_state ~result:res exp params ~use_exit:true) cb.ensures
          ~make_check:(fun ~holds_when ens term ->
            Check.make ~cited:(clauses.callee.key, ens.origin) ~holds_when location
              (Callback_promise { promise = Env.quote clauses.callee ens.origin; unpromised })
              term));
  }

let spec_of_definition ~(definition : Callee.definition) ~(contract : Contracts.contract) ~location
    ~path ~use =
  {
    has_ensures = false;
    assume_requires = (fun _ _ -> ());
    assert_requires =
      (fun target_state params ->
        let clauses = Contracts.select_precondition_clauses contract in
        let entries = List.mapi (fun index (_, entry, _) -> (index, entry)) params in
        let req_state =
          State.bind_clauses target_state clauses
            ~substitution:(definition.substitution_of clauses)
            ~entries ~exits:entries ~result:None ()
        in
        assert_formulas target_state req_state
          (List.map (fun (req : Mir.requirement) -> req.clause) clauses.requires)
          ~make_check:(fun ~holds_when formula term ->
            Check.make
              ~cited:(clauses.callee.key, formula.origin)
              ~holds_when location
              (Function_requirement
                 {
                   function_ = Named_function path;
                   clause = Env.quote clauses.callee formula.origin;
                   use;
                 })
              term));
    assume_ensures =
      (fun target_state params res_term ->
        let entries = List.mapi (fun index (_, entry, _) -> (index, entry)) params
        and exits =
          List.mapi (fun index (_, entry, ex) -> (index, Option.value ex ~default:entry)) params
        in
        List.iter
          (fun (clauses : Contracts.clauses) ->
            let ens_state =
              State.bind_clauses target_state clauses
                ~substitution:(definition.substitution_of clauses)
                ~entries ~exits ~result:(Some res_term) ()
            in
            assume_formulas target_state ens_state clauses.ensures)
          (Contracts.list_clause_sets contract));
    assert_ensures = (fun _ _ _ -> ());
  }

let check_subtyping (state : State.t) ~prefix ~inputs ~output ~list_modified ~expected ~actual =
  State.scoped state (fun sub_state ->
      let fresh_inputs =
        List.mapi
          (fun index (mode, ty) ->
            let ty, term = fresh_valid_term sub_state (prefix ^ string_of_int index) ty in
            (mode, ty, term))
          inputs
      in
      let entry_params = List.map (fun (_, ty, term) -> (ty, term, None)) fresh_inputs in
      expected.assume_requires sub_state entry_params;
      actual.assert_requires sub_state entry_params;
      if expected.has_ensures then (
        let exit_params =
          List.map
            (fun (_, ty, entry, ex) -> (ty, entry, ex))
            (havoc_mut_inputs sub_state ~list_modified fresh_inputs)
        in
        let _, res_term = fresh_valid_term sub_state (prefix ^ "res") output in
        actual.assume_ensures sub_state exit_params res_term;
        expected.assert_ensures sub_state exit_params res_term))

let check_impl_contract (state : State.t) ~parameter ~(function_type : Types.function_type)
    ~(own : Mir.callback) ~(trait : (State.callback_context * Mir.callback) option) =
  let env = state.env in
  let first_origin =
    match own.requires @ own.ensures with
    | first :: _ -> first.origin
    | [] -> Env.raise_bug "a callback contract for `%s` has no clauses" parameter
  in
  let impl_location = Env.locate env state.source first_origin in
  let list_modified = Types.list_function_modified_parts function_type in
  let inputs =
    List.map
      (fun (mode, ty) -> (mode, Encoding.substitute_type env state.substitution ty))
      function_type.inputs
  and output = Encoding.substitute_type env state.substitution function_type.output in
  let own_spec =
    spec_of_callback state ~inherited:None own
      ~make_req_check:(fun cb_source ~holds_when formula term ->
        Check.make ~holds_when
          (Env.locate env state.source formula.origin)
          (Impl_callback_requires { parameter; clause = Env.quote cb_source formula.origin })
          term)
      ~make_ens_check:(fun cb_source ~holds_when formula term ->
        Check.make ~holds_when
          (Env.locate env state.source formula.origin)
          (Impl_callback_ensures { parameter; clause = Env.quote cb_source formula.origin })
          term)
  in
  let trait_spec =
    match trait with
    | None -> empty_spec
    | Some (inherited_ctx, cb) ->
        spec_of_callback state ~inherited:(Some inherited_ctx) cb
          ~make_req_check:(fun cb_source ~holds_when formula term ->
            Check.make ~holds_when impl_location
              (Trait_callback_requires { parameter; clause = Env.quote cb_source formula.origin })
              term)
          ~make_ens_check:(fun cb_source ~holds_when formula term ->
            Check.make ~holds_when impl_location
              (Trait_callback_ensures { parameter; clause = Env.quote cb_source formula.origin })
              term)
  in
  check_subtyping state ~prefix:"impl_cb_in_" ~inputs ~output ~list_modified ~expected:own_spec
    ~actual:trait_spec;
  check_subtyping state ~prefix:"impl_cb_in_" ~inputs ~output ~list_modified ~expected:trait_spec
    ~actual:own_spec

let check_expected_subtyping (state : State.t) ~location ~inputs ~output ~list_modified ~expected_cb
    ~unpromised ~actual =
  let expected =
    Option.fold ~none:empty_spec ~some:(spec_of_expected ~location ~unpromised) expected_cb
  in
  check_subtyping state ~prefix:"cb_in_" ~inputs ~output ~list_modified ~expected ~actual

let check_callback_param_subtyping (state : State.t) ~location ~(fn_type : Types.function_type)
    ~arg_name ~arg_cb ~inherited ~expected_cb ~use =
  let actual =
    spec_of_callback state ~inherited arg_cb
      ~make_req_check:(fun cb_source ~holds_when req term ->
        Check.make ~holds_when location
          (Function_requirement
             {
               function_ = Callback_parameter arg_name;
               clause = Env.quote cb_source req.origin;
               use;
             })
          term)
      ~make_ens_check:(fun _ ~holds_when:_ _ _ ->
        Env.raise_bug "unexpected callback ensures assertion")
  in
  check_expected_subtyping state ~location ~inputs:fn_type.inputs ~output:fn_type.output
    ~list_modified:(Types.list_function_modified_parts fn_type)
    ~expected_cb ~unpromised:(Type_may_not_promise arg_name) ~actual

let check_escaping_callback (state : State.t) term =
  match State.find_callable state term with
  | Some
      (Callback_parameter
         {
           name;
           type_ = Types.Function fn_type as fn_ty;
           contract = { requires = first :: _; _ } as arg_cb;
           inherited;
         }) ->
      let cb_source =
        match inherited with Some inherited_ctx -> inherited_ctx.cb_source | None -> state.source
      in
      let location = Env.locate state.env cb_source first.origin in
      check_callback_param_subtyping state ~location ~fn_type ~arg_name:name ~arg_cb ~inherited
        ~expected_cb:None ~use:(Used_as_value fn_ty)
  | _ -> ()

let resolve_named_definition env substitution path instantiation =
  match
    (Callee.resolve env substitution
       (Core.Function { path; instantiation })
       ~lends:None ~uses:Types.no_capabilities)
      .target
  with
  | Definition definition -> Some definition
  | Function_value | Intrinsic _ -> None

let emit_named_axioms (state : State.t) ~(definition : Callee.definition)
    ~(contract : Contracts.contract) ~(fn_type : Types.function_type) ~fn_ty ~fn_val =
  let env = state.env and symbols = State.symbols state in
  let rb = make_relation_binders symbols "named" fn_type in
  let entry_clauses = Contracts.select_precondition_clauses contract in
  let entry_sub = definition.substitution_of entry_clauses in
  let mark = Symbols.mark symbols in
  let eval_if_holding sub clause_state (formula : Mir.formula) =
    match Conditions.decide env ~substitution:sub formula.holds_when with
    | Always | In_run _ ->
        Some
          (State.evaluate_silently clause_state (fun collected ->
               State.eval_formula collected ~emit_checks:true ~in_axiom:true formula))
    | Elsewhere _ -> None
  in
  let req_binders =
    List.map (fun (_, _, ty, sym) -> (sym, Encoding.sort_of ty, Logic.Boolean true)) rb.inputs
  in
  let req_state =
    State.bind_clauses state entry_clauses ~substitution:entry_sub ~entries:rb.entries
      ~exits:rb.entries ~result:None ~binders:req_binders ()
  in
  let req_terms =
    List.filter_map
      (fun (req : Mir.requirement) -> eval_if_holding entry_sub req_state req.clause)
      entry_clauses.requires
  and valid_terms =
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
      and can_call_sym =
        Logic.Symbol.Can_call
          { callee = definition.path; type_arguments = definition.type_arguments }
      in
      Symbols.declare symbols (Logic.Function (fn_sym, sorts, Encoding.sort_of fn_type.output));
      Symbols.declare symbols (Logic.Function (can_call_sym, sorts, Logic.Bool));
      State.note state
        (Check.Register_contract
           { definition; contract; function_symbol = fn_sym; can_call_symbol = can_call_sym });
      let applied = apply_function fn_type fn_val param_terms in
      State.assume state
        (Logic.forall ~trigger:[ applied ]
           (param_binders, Logic.equal applied (Logic.Apply (fn_sym, param_terms))));
      State.assume state
        (Logic.forall
           ~trigger:[ Logic.Apply (fn_sym, param_terms) ]
           ( param_binders,
             Logic.( ==> )
               (Logic.conjunction (valid_terms @ req_terms))
               (Logic.Apply (can_call_sym, param_terms)) )));
    emit_logic_link state fn_type fn_ty fn_val);
  let all_spec_binders =
    List.map (fun (sym, sort) -> (sym, sort, Logic.Boolean true)) rb.all_binders
  in
  let ens_terms =
    if Path.equal definition.path env.current then []
    else
      List.concat_map
        (fun (clauses : Contracts.clauses) ->
          let cs_sub = definition.substitution_of clauses in
          let ens_state =
            State.bind_clauses state clauses ~substitution:cs_sub ~entries:rb.entries
              ~exits:rb.exits ~result:(Some rb.result_term) ~binders:all_spec_binders ()
          in
          List.filter_map (eval_if_holding cs_sub ens_state) clauses.ensures)
        (Contracts.list_clause_sets contract)
  in
  if
    ens_terms <> [] && not (List.exists (Symbols.mentions_fresh_since mark) (req_terms @ ens_terms))
  then
    let holds =
      make_callback_ensures_term fn_type fn_val (Encoding.sort_of fn_ty)
        (List.map
           (fun (index, mode, ty, in_sym) ->
             ( mode,
               ty,
               Logic.Symbol in_sym,
               Option.map (fun (sym, _) -> Logic.Symbol sym) (List.assoc_opt index rb.muts) ))
           rb.inputs)
        rb.result_term
    in
    State.assume state
      (Logic.forall ~trigger:[ holds ]
         ( rb.all_binders,
           Logic.( ==> ) holds
             (Logic.( ==> )
                (Logic.conjunction (valid_terms @ req_terms))
                (Logic.conjunction ens_terms)) ))

let eval_named_cost_bounds (state : State.t) (definition : Callee.definition) contract =
  List.filter_map
    (fun metric ->
      Option.map
        (fun bound -> (metric, bound))
        (List.find_map
           (fun (clauses : Contracts.clauses) ->
             Method_costs.find_static_bound state.env
               ~eval_formula:(State.eval_theory_formula state) metric clauses
               ~has_own_generics:false
               ~substitution:(definition.substitution_of clauses)
               ~self_type:None)
           (Contracts.list_clause_sets contract)))
    [ Language.Metric.Time; Allocations; Allocated_bytes ]

let verify_function_ref (state : State.t) ~path ~instantiation ~fn_ty ~fn_val ~cb_opt
    ~check_escaping ~origin =
  let env = state.env in
  let location = Env.locate env state.source origin in
  match (resolve_named_definition env state.substitution path instantiation, fn_ty) with
  | Some definition, Types.Function fn_type ->
      if
        env.condition = []
        && Types.states_no_allocation fn_type.costs
        && Callee.may_abort env definition
      then
        State.assert_ state
          (Check.make location (May_not_return_under_no_allocation (Named_function path))
             (Logic.Boolean false));
      Option.iter
        (fun (contract : Contracts.contract) ->
          let bounds = eval_named_cost_bounds state definition contract in
          if bounds <> [] then
            State.note_lambda_cost state.lambda_costs fn_val ~captures:[]
              ~assumes_recursive_costs:false ~bounds;
          emit_named_axioms state ~definition ~contract ~fn_type ~fn_ty ~fn_val;
          if check_escaping || Option.is_some cb_opt then
            let use : Catalog.Prover.function_use =
              if Option.is_some cb_opt then Passed_for_parameter else Used_as_value fn_ty
            in
            let actual = spec_of_definition ~definition ~contract ~location ~path ~use in
            check_expected_subtyping state ~location ~inputs:fn_type.inputs ~output:fn_type.output
              ~list_modified:(Contracts.list_modified_parts env path)
              ~expected_cb:cb_opt ~unpromised:(Ensures_may_not_promise path) ~actual)
        definition.contract
  | _ -> ()

let verify_callable_argument (state : State.t) ~(arg : State.passed_arg) ~cb_opt ~origin =
  let location = Env.locate state.env state.source origin in
  match State.find_callable_for_place state arg.place arg.term with
  | Some (Named_function { path; instantiation; type_ }) ->
      verify_function_ref state ~path ~instantiation ~fn_ty:type_ ~fn_val:arg.term ~cb_opt
        ~check_escaping:true ~origin
  | Some (Callback_parameter { name = arg_name; contract = arg_cb; inherited; _ })
    when Option.is_some cb_opt || arg_cb.requires <> [] -> (
      match arg.type_ with
      | Types.Function fn_type ->
          check_callback_param_subtyping state ~location ~fn_type ~arg_name ~arg_cb ~inherited
            ~expected_cb:cb_opt ~use:Passed_for_parameter
      | _ -> ())
  | Some (Callback_parameter _ | Unknown_callable) | None -> (
      match (cb_opt, arg.type_) with
      | Some (_, _, _, cb), Types.Function fn_type when cb.ensures <> [] ->
          check_expected_subtyping state ~location ~inputs:fn_type.inputs ~output:fn_type.output
            ~list_modified:(Types.list_function_modified_parts fn_type)
            ~expected_cb:cb_opt ~unpromised:Nothing_promises ~actual:empty_spec
      | _ -> ())
  | Some (Lambda_body _) -> ()

let record_target_callable (state : State.t) (target : Mir.place) term knowledge =
  let state =
    match target with
    | { root = Local local; projections = [] } ->
        State.record_local_callable state (Locals.make_key state.infos local) knowledge
    | _ -> state
  in
  if Option.is_none (State.find_callable state term) then State.record_callable state term knowledge
  else state

let lower_function_value_assign (state : State.t) ~target ~path ~instantiation ~is_argument ~rvalue
    ~origin =
  let env = state.env in
  let result_type = Encoding.compute_place_type env state.substitution state.infos target in
  let state, fn_val = Places.lower_rvalue state rvalue ~origin ~result_type in
  let state = Places.write_place state target fn_val in
  let state =
    record_target_callable state target fn_val
      (Named_function { path; instantiation; type_ = result_type })
  in
  if State.is_spec state then
    match (resolve_named_definition env state.substitution path instantiation, result_type) with
    | Some definition, Types.Function fn_type ->
        Option.iter
          (fun contract ->
            emit_named_axioms state ~definition ~contract ~fn_type ~fn_ty:result_type ~fn_val)
          (Contracts.find_function_contract env definition.path)
    | _ -> ()
  else if not is_argument then
    verify_function_ref state ~path ~instantiation ~fn_ty:result_type ~fn_val ~cb_opt:None
      ~check_escaping:true ~origin;
  State.continue_with state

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
  let is_liftable_body_symbol = function
    | Logic.Symbol.Named_term _ -> false
    | sym -> Symbols.symbol_mentions_fresh_between start_mark end_mark sym
  in
  List.iter
    (function
      | Logic.Constant (sym, sort)
        when (not (Tables.Symbol_table.mem replaced sym)) && is_liftable_body_symbol sym ->
          let lifted = Logic.Symbol.Lifted sym in
          Symbols.declare symbols (Logic.Function (lifted, param_sorts, sort));
          Tables.Symbol_table.replace replaced sym (Logic.Apply (lifted, variables))
      | Logic.Function (sym, inputs, sort)
        when (not (Tables.Symbol_table.mem replaced sym)) && is_liftable_body_symbol sym ->
          let lifted = Logic.Symbol.Lifted sym in
          Symbols.declare symbols (Logic.Function (lifted, inputs @ param_sorts, sort));
          Tables.Symbol_table.replace lifted_fns sym lifted
      | _ -> ())
    (Symbols.list_declarations_since symbols start_decl_mark);
  let rec lift term =
    match term with
    | Logic.Symbol (Logic.Symbol.Named_term inner)
      when Symbols.mentions_fresh_since start_mark inner ->
        lift inner
    | Logic.Symbol sym -> Option.value (Tables.Symbol_table.find_opt replaced sym) ~default:term
    | Logic.Apply (sym, args) -> (
        let args = List.map lift args in
        match Tables.Symbol_table.find_opt replaced sym with
        | Some replacement -> replacement
        | None -> (
            match Tables.Symbol_table.find_opt lifted_fns sym with
            | Some lifted -> Logic.Apply (lifted, args @ variables)
            | None -> Logic.Apply (sym, args)))
    | term -> Logic.map_children lift term
  in
  lift

let generalize_lambda (state : State.t) ~(fn_type : Types.function_type) ~lam_ty ~lam_term
    ~start_mark ~end_mark ~start_decl_mark ~param_entries ~premises ~body_facts ~returns ~may_abort
    =
  let symbols = State.symbols state in
  let rb = make_relation_binders symbols "lam" fn_type in
  let input_binders = List.map (fun (_, _, ty, sym) -> (sym, Encoding.sort_of ty)) rb.inputs in
  let param_terms = List.map (fun (_, _, _, term) -> term) param_entries in
  if is_in_the_logic fn_type && not may_abort then (
    let lift =
      make_lifting symbols ~start_mark ~end_mark ~start_decl_mark ~param_terms
        ~bound_params:input_binders
    in
    let premise = lift (Logic.conjunction premises) in
    let applied = apply_function fn_type lam_term (List.map snd rb.entries) in
    List.iter
      (fun fact ->
        State.assume state (Logic.forall (input_binders, Logic.( ==> ) premise (lift fact))))
      body_facts;
    List.iter
      (fun ((ret_state : State.t), ret_val) ->
        Option.iter
          (fun value ->
            let body =
              Logic.( ==> ) premise
                (Logic.( ==> ) (lift ret_state.condition) (Logic.equal applied (lift value)))
            in
            State.assume state (Logic.forall ~trigger:[ applied ] (input_binders, body)))
          ret_val)
      returns;
    emit_logic_link state fn_type lam_ty lam_term)
  else
    let lift =
      make_lifting symbols ~start_mark ~end_mark ~start_decl_mark ~param_terms
        ~bound_params:rb.all_binders
    in
    let premise = lift (Logic.conjunction premises) in
    let holds =
      make_callback_ensures_term fn_type lam_term (Encoding.sort_of lam_ty)
        (List.map
           (fun (i, mode, ty, in_sym) ->
             ( mode,
               ty,
               Logic.Symbol in_sym,
               Option.map (fun (sym, _) -> Logic.Symbol sym) (List.assoc_opt i rb.muts) ))
           rb.inputs)
        rb.result_term
    in
    let emit_rel stmt =
      State.assume state
        (Logic.forall ~trigger:[ holds ]
           (rb.all_binders, Logic.( ==> ) holds (Logic.( ==> ) premise stmt)))
    in
    List.iter (fun fact -> emit_rel (lift fact)) body_facts;
    let param_keys = List.mapi (fun i (key, _, _, _) -> (i, key)) param_entries in
    List.iter
      (fun ((ret_state : State.t), ret_val) ->
        let mut_eqs =
          List.filter_map
            (fun (i, (out_sym, _)) ->
              Option.bind (List.assoc_opt i param_keys) (fun key ->
                  Option.map
                    (fun value -> Logic.equal (Logic.Symbol out_sym) (lift value))
                    (Locals.find_opt key ret_state.locals)))
            rb.muts
        in
        let res_eq =
          match (rb.result_binder, ret_val) with
          | Some (res_sym, _), Some value -> [ Logic.equal (Logic.Symbol res_sym) (lift value) ]
          | _ -> []
        in
        emit_rel (Logic.( ==> ) (lift ret_state.condition) (Logic.conjunction (mut_eqs @ res_eq))))
      returns;
    if returns <> [] then
      emit_rel
        (Logic.disjunction
           (List.map (fun ((ret_state : State.t), _) -> lift ret_state.condition) returns))

let prepare_lambda_entry (base_state : State.t) (enclosing_state : State.t) (lambda_body : Mir.body)
    ~captures ~cb_opt =
  let env = base_state.env and symbols = State.symbols base_state in
  let empty_state =
    State.enter_isolated_body base_state ~infos:lambda_body.locals ~is_ghost:base_state.is_ghost
      ~bound_vars:base_state.bound_vars ?spec:base_state.spec ?termination:base_state.termination
  in
  let cap_state =
    List.fold_left
      (fun acc (cap_local, cap_ty, cap_term, is_valid) ->
        let key = Locals.Core_local cap_local in
        let acc = State.bind acc key cap_ty cap_term in
        let knowledge =
          match State.find_local_callable enclosing_state key with
          | Some _ as hit -> hit
          | None -> State.find_callable enclosing_state cap_term
        in
        let acc =
          match knowledge with
          | Some knowledge ->
              let acc = State.record_local_callable acc key knowledge in
              if Option.is_none (State.find_callable acc cap_term) then
                State.record_callable acc cap_term knowledge
              else acc
          | None -> acc
        in
        if is_valid then State.note_valid acc cap_ty cap_term else acc)
      empty_state captures
  in
  let lam_mark = Symbols.mark symbols and lam_decl_mark = Symbols.decl_mark symbols in
  let lam_state, param_entries =
    List.fold_left
      (fun (current, entries) param_local ->
        let info = lambda_body.locals.(param_local) in
        let ty = Encoding.substitute_type env base_state.substitution info.type_ in
        let key = Locals.make_key lambda_body.locals param_local in
        let mode = match info.kind with Source { mode; _ } -> mode | Temporary | Lent _ -> Read in
        let ty, term = fresh_valid_term current "lam_param" ty in
        ( State.note_valid (State.bind current key ty term) ty term,
          entries @ [ (key, mode, ty, term) ] ))
      (cap_state, []) lambda_body.parameters
  in
  let lam_state = State.snapshot_old lam_state in
  Option.iter
    (fun ((_, _, _, (cb : Mir.callback)) as exp) ->
      let params = List.map (fun (_, _, ty, term) -> (ty, term, None)) param_entries in
      assume_formulas lam_state (bind_expected lam_state exp params ~use_exit:false) cb.requires)
    cb_opt;
  (lam_mark, lam_decl_mark, lam_state, param_entries)

let body_may_abort (state : State.t) (lambda_body : Mir.body) =
  let env = state.env in
  Mir.Call_edges.body_may_abort
    { interface = env.lookups.interface; mir = env.lookups.mir }
    state.substitution ~lambdas:state.lambdas lambda_body ~may_abort:env.lookups.may_abort

let generalize_spec_lambda (enclosing_state : State.t) ~body_index ~captures ~lam_ty ~lam_term =
  if body_index >= Array.length enclosing_state.lambdas then ()
  else
    match lam_ty with
    | Types.Function fn_type ->
        let lambda_body = enclosing_state.lambdas.(body_index) in
        let pre_facts, _, (lam_mark, lam_decl_mark, lam_state, param_entries) =
          State.collect enclosing_state ~assume_asserts:false (fun collected ->
              prepare_lambda_entry collected enclosing_state lambda_body ~captures ~cb_opt:None)
        in
        let param_syms =
          List.filter_map
            (function _, _, _, Logic.Symbol sym -> Some sym | _ -> None)
            param_entries
        in
        let lam_state =
          {
            lam_state with
            is_ghost = true;
            bound_vars = param_syms @ enclosing_state.bound_vars;
            charges = None;
            infos = lambda_body.locals;
            provided_mut = [];
          }
        in
        let body_facts, body_checks, (out : State.outcome) =
          State.collect lam_state ~assume_asserts:false (fun body_state ->
              State.lower_statements body_state lambda_body.code.statements)
        in
        let body_facts = if body_checks = [] then body_facts else [] in
        let lam_end_mark = Symbols.mark (State.symbols enclosing_state) in
        let returns =
          List.map (fun (ret : State.return_exit) -> (ret.state, ret.value)) out.exits.returns
        in
        generalize_lambda enclosing_state ~fn_type ~lam_ty ~lam_term ~start_mark:lam_mark
          ~end_mark:lam_end_mark ~start_decl_mark:lam_decl_mark ~param_entries ~premises:pre_facts
          ~body_facts ~returns
          ~may_abort:(body_may_abort enclosing_state lambda_body)
    | _ -> ()

let verify_lambda (enclosing_state : State.t) ~body_index ~captures ~lam_ty ~lam_term ~cb_opt
    ~lam_origin =
  if body_index >= Array.length enclosing_state.lambdas then ()
  else
    let lambda_body = enclosing_state.lambdas.(body_index) in
    let env = enclosing_state.env and symbols = State.symbols enclosing_state in
    let location = Env.locate env enclosing_state.source lam_origin in
    let fn_type_opt = match lam_ty with Types.Function ft -> Some ft | _ -> None in
    let lam_uses = match fn_type_opt with Some ft -> ft.uses | None -> Types.no_capabilities in
    let may_abort = body_may_abort enclosing_state lambda_body in
    if
      env.condition = []
      && (match fn_type_opt with Some ft -> Types.states_no_allocation ft.costs | None -> false)
      && may_abort
    then
      State.assert_ enclosing_state
        (Check.make location (May_not_return_under_no_allocation This_lambda) (Logic.Boolean false));
    let fn_costs = match fn_type_opt with Some ft -> ft.costs | None -> [] in
    let promised =
      List.filter_map
        (fun (cost : Types.cost) ->
          match cost.resource with
          | Types.Metric metric ->
              let counting : Costs.counting =
                match cost.bound with
                | Order_of -> Units
                | No_more_than _ -> At_most
                | Exactly_cost _ -> Exactly
              in
              Some
                ( { Costs.resource = Metric metric; counting; amortized = cost.amortized },
                  cost.bound )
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
              enclosing_state.costs.spent
          in
          if is_counted && Costs.find_stated_operand fn_costs metric = None then
            Some (metric, counter)
          else None)
        [ Language.Metric.Time; Allocations; Allocated_bytes ]
    in
    let lam_mark, lam_decl_mark, lam_end_mark, param_entries, pre_facts, body_facts, return_list =
      State.scoped_under enclosing_state (fun scoped_state ->
          let lam_base = State.enter_capabilities scoped_state lam_uses in
          let lam_env = lam_base.env in
          let pre_mark = State.mark lam_base in
          let lam_mark, lam_decl_mark, lam_state, param_entries =
            prepare_lambda_entry lam_base enclosing_state lambda_body ~captures ~cb_opt
          in
          let pre_facts = State.facts_since lam_state pre_mark in
          let loop_counters = Charges.list_loop_counters lam_env lam_state.locals lambda_body in
          let lam_state =
            State.init_costs lam_state
              (List.map (fun (counter, _) -> (counter, [])) promised
              @ List.map (fun (_, counter) -> (counter, [])) operand_counters
              @ loop_counters)
          in
          let lam_tracker =
            Charges.create_tracker ?enclosing:enclosing_state.charges lam_env symbols
              ~substitution:enclosing_state.substitution ~promises:[] ~body:(Some lambda_body)
          in
          let out_ty_opt =
            Option.map
              (fun (ft : Types.function_type) ->
                Encoding.substitute_type lam_env enclosing_state.substitution ft.output)
              fn_type_opt
          in
          let rec_mark = Charges.count_recursive_costs_assumed lam_tracker in
          let lam_state =
            {
              lam_state with
              is_ghost = false;
              spec = None;
              charges = Some lam_tracker;
              infos = lambda_body.locals;
              provided_mut = [];
            }
          in
          let body_mark = State.mark lam_state in
          let out = State.lower_statements lam_state lambda_body.code.statements in
          let body_facts = State.facts_since lam_state body_mark in
          let lam_end_mark = Symbols.mark symbols in
          let return_list =
            List.map (fun (ret : State.return_exit) -> (ret.state, ret.value)) out.exits.returns
          in
          let check_return ({ state = check_state; value = ret_val; origin } : State.return_exit) =
            let ret_loc = Env.locate lam_env enclosing_state.source origin in
            (match (ret_val, out_ty_opt) with
            | Some term, Some out_ty ->
                ignore
                  (Calls.assert_type_invariant ~deep:true check_state ~location:ret_loc
                     ~moment:Lambda_result out_ty term)
            | _ -> ());
            List.iter
              (fun (key, mode, ty, _) ->
                if mode = Language.Mode.Mut then
                  Option.iter
                    (fun term ->
                      ignore
                        (Calls.assert_type_invariant ~deep:true check_state ~location:ret_loc
                           ~moment:Lambda_mut_parameter ty term))
                    (Locals.find_opt key check_state.locals))
              param_entries;
            Option.iter
              (fun ((clauses, _, _, (cb : Mir.callback)) as exp) ->
                if cb.ensures <> [] then
                  let params =
                    List.map
                      (fun (key, mode, ty, entry) ->
                        ( ty,
                          entry,
                          if mode = Language.Mode.Mut then Locals.find_opt key check_state.locals
                          else None ))
                      param_entries
                  in
                  let ens_state =
                    bind_expected check_state ?result:ret_val exp params ~use_exit:true
                  in
                  assert_formulas check_state ens_state cb.ensures
                    ~make_check:(fun ~holds_when ens term ->
                      Check.make ~cited:(clauses.callee.key, ens.origin) ~holds_when ret_loc
                        (Lambda_promise { promise = Env.quote clauses.callee ens.origin })
                        term))
              cb_opt;
            List.iter
              (fun (counter, bound) ->
                let spent = State.lookup_spent check_state counter in
                let goal =
                  match bound with
                  | Types.No_more_than limit -> Logic.less_equal spent (Logic.Integer limit)
                  | Types.Exactly_cost limit -> Logic.equal spent (Logic.Integer limit)
                  | Types.Order_of -> Logic.less_equal spent (Costs.bound (Logic.int 1))
                in
                let counting : Catalog.Prover.counting =
                  match counter.counting with Units | At_most -> Upper_bound | Exactly -> Exact
                in
                State.assert_ check_state
                  (Check.make ret_loc (Lambda_cost { counting; type_ = lam_ty }) goal))
              promised
          in
          let varies = Symbols.mentions_fresh_since lam_mark in
          let all_facts = pre_facts @ body_facts in
          let bounds, bound_checks =
            List.fold_left
              (fun (bounds, checks) (metric, counter) ->
                let spents =
                  List.map (fun (ret_state, _) -> State.lookup_spent ret_state counter) return_list
                in
                let most =
                  match spents with
                  | [] -> Costs.zero
                  | first :: rest -> List.fold_left Logic.larger first rest
                in
                match Costs.find_cost_bound ~varies ~facts:all_facts most with
                | Some bound ->
                    let holds_when =
                      if State.is_conditional_counter enclosing_state counter then env.condition
                      else []
                    in
                    let counter_checks =
                      List.map2
                        (fun (ret_state, _) spent ->
                          ( ret_state,
                            Check.make ~holds_when location
                              (Lambda_call_above_bound { metric })
                              (Logic.less_equal spent bound) ))
                        return_list spents
                    in
                    ((metric, bound) :: bounds, checks @ counter_checks)
                | None -> (bounds, checks))
              ([], []) operand_counters
          in
          State.note_lambda_cost enclosing_state.lambda_costs lam_term
            ~captures:(List.map (fun (cap, _, _, _) -> cap) captures)
            ~assumes_recursive_costs:(Charges.count_recursive_costs_assumed lam_tracker > rec_mark)
            ~bounds;
          List.iter check_return out.exits.returns;
          List.iter (fun (ret_state, check) -> State.assert_ ret_state check) bound_checks;
          (lam_mark, lam_decl_mark, lam_end_mark, param_entries, pre_facts, body_facts, return_list))
    in
    Option.iter
      (fun fn_type ->
        generalize_lambda enclosing_state ~fn_type ~lam_ty ~lam_term ~start_mark:lam_mark
          ~end_mark:lam_end_mark ~start_decl_mark:lam_decl_mark ~param_entries ~premises:pre_facts
          ~body_facts ~returns:return_list ~may_abort)
      fn_type_opt

let find_callee_callback (callee : Callee.t) (values : State.passed_arg list) position =
  match callee.target with
  | Definition definition ->
      Option.bind definition.contract (fun contract ->
          let entries =
            List.map (fun (arg : State.passed_arg) -> (arg.position, arg.term)) values
          in
          let try_clauses (clauses : Contracts.clauses) =
            Option.map
              (fun cb -> (clauses, definition.substitution_of clauses, entries, cb))
              (List.assoc_opt position clauses.callbacks)
          in
          match try_clauses contract.callee_clauses with
          | Some _ as hit -> hit
          | None -> Option.bind contract.trait_clauses try_clauses)
  | Function_value | Intrinsic _ -> None

let try_canonical_lambda (enclosing_state : State.t) ~(lambda_body : Mir.body) ~captures
    ~result_type =
  let env = enclosing_state.env and symbols = State.symbols enclosing_state in
  let is_spec = State.is_spec enclosing_state in
  let start_mark = Symbols.mark symbols in
  let param_binders =
    List.mapi
      (fun index param_local ->
        let ty =
          Encoding.substitute_type env enclosing_state.substitution
            lambda_body.locals.(param_local).type_
        in
        ( param_local,
          ty,
          Symbols.fresh_name symbols "lam.arg",
          Symbols.make_variable "lam.arg" ~numbers:[ index ],
          Encoding.sort_of ty ))
      lambda_body.parameters
  in
  let cap_locals, cap_types =
    List.fold_left
      (fun (locals, types) (cap_local, cap_ty, cap_term) ->
        let key = Locals.Core_local cap_local in
        (Locals.add key cap_term locals, Locals.add key cap_ty types))
      (Locals.empty, Locals.empty) captures
  in
  let locals, types =
    List.fold_left
      (fun (locals, types) (param_local, ty, sym, _, _) ->
        let key = Locals.make_key lambda_body.locals param_local in
        (Locals.add key (Logic.Symbol sym) locals, Locals.add key ty types))
      (cap_locals, cap_types) param_binders
  in
  let out_sort =
    match result_type with
    | Types.Function { output; _ } -> Encoding.sort_of output
    | _ -> Encoding.sort_of result_type
  in
  let own_syms = List.map (fun (_, _, sym, _, _) -> sym) param_binders in
  let spec_mode : State.spec_mode =
    {
      in_axiom = false;
      result = None;
      final_result = None;
      binders =
        List.map
          (fun (_, ty, sym, _, sort) ->
            (sym, sort, Validity_theory.make_valid_term env ty (Logic.Symbol sym)))
          param_binders;
      holds_when = [];
      evaluating_requires = [];
      limiting = [];
      expected_sort = out_sort;
    }
  in
  let lam_state =
    {
      (State.enter_isolated_body enclosing_state ~infos:lambda_body.locals ~is_ghost:true
         ~bound_vars:(own_syms @ enclosing_state.bound_vars)
         ~spec:spec_mode)
      with
      locals;
      types;
      old_locals = locals;
    }
  in
  let binder_sorts = List.map (fun (_, _, sym, _, sort) -> (sym, sort)) param_binders in
  let (out : State.outcome) =
    Symbols.with_binders symbols binder_sorts (fun () ->
        State.evaluate_silently lam_state (fun body_state ->
            State.lower_statements body_state lambda_body.code.statements))
  in
  match State.merge_return_values out.exits.returns with
  | None -> Env.raise_unsupported Whole_definition Unreadable_function_value
  | Some body_term ->
      if
        Symbols.mentions_fresh_since ~except:own_syms start_mark body_term
        || Logic.mentions enclosing_state.bound_vars body_term
      then Env.raise_unsupported Whole_definition Unreadable_function_value;
      let rename_pairs =
        List.map (fun (_, _, sym, canon, _) -> (sym, Logic.Symbol canon)) param_binders
      in
      let canonical_def = Logic.substitute rename_pairs body_term in
      let sorts = List.map (fun (_, _, _, _, sort) -> sort) param_binders @ [ out_sort ] in
      let lam_sym = Logic.Symbol.Lambda { sorts; definition = canonical_def } in
      let mentioned_binders =
        match enclosing_state.spec with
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
            Symbols.declare symbols
              (Logic.Function
                 (lam_sym, List.map (fun (_, sort, _) -> sort) binders, Encoding.sort_of result_type));
            Logic.Apply (lam_sym, List.map (fun (sym, _, _) -> Logic.Symbol sym) binders)
      in
      if
        (not is_spec) && enclosing_state.costs.spent <> []
        && (Option.is_some (State.find_callable enclosing_state lam_val)
           || List.exists
                (fun metric ->
                  Option.is_some
                    (State.find_lambda_cost enclosing_state.lambda_costs lam_val metric))
                [ Language.Metric.Time; Allocations; Allocated_bytes ])
      then None
      else
        let applied =
          Logic.Apply
            ( Logic.Symbol.Apply sorts,
              lam_val :: List.map (fun (sym, _) -> Logic.Symbol sym) binder_sorts )
        in
        State.assume enclosing_state
          (Logic.forall ~trigger:[ applied ] (binder_sorts, Logic.equal applied body_term));
        (match result_type with
        | Types.Function fn_type -> emit_logic_link enclosing_state fn_type result_type lam_val
        | _ -> ());
        Some lam_val

let lower_lambda_assign (state : State.t) ~target ~body_index ~captures ~is_argument ~origin =
  let env = state.env and symbols = State.symbols state in
  let is_spec = State.is_spec state in
  let result_type = Encoding.compute_place_type env state.substitution state.infos target in
  let eval_captures =
    List.map
      (fun (cap : Mir.capture) ->
        let term = Places.read_place ~allow_callback:true state cap.place in
        let ty = Encoding.substitute_type env state.substitution cap.type_ in
        (cap.local, ty, term, State.is_known_valid state ty term))
      captures
  in
  let canonical =
    if body_index < Array.length state.lambdas then
      let lambda_body = state.lambdas.(body_index) in
      match result_type with
      | Types.Function { uses; inputs; _ }
        when lambda_body.is_functional && uses = Types.no_capabilities
             && List.for_all (fun (mode, _) -> mode <> Language.Mode.Mut) inputs -> (
          try
            let cap_vals = List.map (fun (local, ty, term, _) -> (local, ty, term)) eval_captures in
            try_canonical_lambda state ~lambda_body ~captures:cap_vals ~result_type
          with Env.Unsupported _ -> None)
      | _ -> None
    else None
  in
  let lam_term =
    Option.value canonical ~default:(Symbols.fresh symbols "lambda" (Encoding.sort_of result_type))
  in
  let state = Places.write_place state target lam_term in
  let state =
    record_target_callable state target lam_term
      (Lambda_body { body = body_index; captures = eval_captures; type_ = result_type })
  in
  if is_spec && Option.is_none canonical then
    generalize_spec_lambda state ~body_index ~captures:eval_captures ~lam_ty:result_type ~lam_term
  else if (not is_spec) && not is_argument then
    verify_lambda state ~body_index ~captures:eval_captures ~lam_ty:result_type ~lam_term
      ~cb_opt:None ~lam_origin:origin;
  State.continue_with state

let verify_callback_arguments (state : State.t) (callee : Callee.t) (values : State.passed_arg list)
    ~arg_origins ~call_origin =
  List.iter
    (fun (arg : State.passed_arg) ->
      let cb_opt = find_callee_callback callee values arg.position in
      let origin =
        Option.value (Option.join (List.nth_opt arg_origins arg.position)) ~default:call_origin
      in
      match State.find_callable_for_place state arg.place arg.term with
      | Some (Lambda_body { body; captures; type_ }) ->
          verify_lambda state ~body_index:body ~captures ~lam_ty:type_ ~lam_term:arg.term ~cb_opt
            ~lam_origin:origin
      | _ -> verify_callable_argument state ~arg ~cb_opt ~origin)
    values

let apply_unknown_indirect (state : State.t) ~callee_term ~fn_ty ~(fn_type : Types.function_type)
    ~knowledge ~(values : State.passed_arg list) ~location ~result_type ~declared_result_type =
  let env = state.env and symbols = State.symbols state in
  let is_spec = State.is_spec state in
  let is_ghost = is_spec || state.is_ghost in
  if not is_ghost then
    Option.iter (State.assert_ state)
      (Capabilities.check_ruled_out_call env location
         { target = Function_value; uses = fn_type.uses; lends = None });
  let state = if is_ghost then state else Calls.check_argument_invariants state ~location values in
  (if not is_spec then
     match knowledge with
     | Some (State.Callback_parameter { name; contract = cb; inherited; _ }) ->
         let cb_source, base = make_callback_base state inherited in
         let params =
           List.map (fun (arg : State.passed_arg) -> (arg.type_, arg.term, None)) values
         in
         assert_formulas state (bind_callback_inputs base cb.inputs params ~use_exit:false)
           cb.requires ~make_check:(fun ~holds_when req term ->
             Check.make ~holds_when location
               (Callback_precondition
                  {
                    name;
                    clause = Env.quote cb_source req.origin;
                    call = { at = location; callee = None };
                  })
               term)
     | _ -> ());
  let after_state, pending, written =
    if is_spec then (state, Places.combine_pending_writes [], [])
    else Calls.havoc_mut state values ~list_modified:(Types.list_function_modified_parts fn_type)
  in
  let fn_may_abort =
    Types.may_use (Built_in Panic) fn_type.uses
    || Types.may_use (Built_in Run_forever) fn_type.uses
    ||
    match knowledge with
    | Some (State.Lambda_body { body; _ }) when body < Array.length state.lambdas ->
        Mir.Call_edges.body_may_abort
          { interface = env.lookups.interface; mir = env.lookups.mir }
          state.substitution ~lambdas:state.lambdas state.lambdas.(body)
          ~may_abort:env.lookups.may_abort
    | _ -> not (Types.states_no_allocation fn_type.costs)
  in
  let is_unspecified_ghost = is_ghost && fn_may_abort in
  let result =
    if is_in_the_logic fn_type then
      apply_function fn_type callee_term
        (List.map (fun (arg : State.passed_arg) -> arg.term) values)
    else Symbols.fresh symbols "call_result" (Encoding.sort_of result_type)
  in
  let after_state =
    if is_unspecified_ghost then after_state
    else (
      State.assume after_state (Encoding.make_in_range result_type result);
      if is_spec then after_state
      else (
        State.assume after_state (Validity_theory.make_valid_term env result_type result);
        State.note_valid after_state result_type result))
  in
  (if not is_unspecified_ghost then
     match knowledge with
     | Some (State.Callback_parameter { contract = cb; inherited; _ }) ->
         let _, base = make_callback_base ~result after_state inherited in
         let params =
           List.map
             (fun (arg : State.passed_arg) ->
               (arg.type_, arg.term, List.assoc_opt arg.position written))
             values
         in
         assume_formulas after_state
           (bind_callback_inputs base cb.inputs params ~use_exit:true)
           cb.ensures
     | _ -> ());
  if (not is_spec) && not is_unspecified_ghost then
    State.assume after_state
      (make_callback_ensures_term fn_type callee_term (Encoding.sort_of fn_ty)
         (List.map
            (fun (arg : State.passed_arg) ->
              (arg.mode, arg.type_, arg.term, List.assoc_opt arg.position written))
            values)
         result);
  let after_state = Places.finalize_write after_state pending in
  let after_state =
    Charges.spend_indirect_call after_state ~location fn_type callee_term values ~changed:written
      ~result_type:declared_result_type ~result
  in
  (after_state, result)

let apply_indirect (state : State.t) ~callee_place ~callee_term ~fn_ty
    ~(values : State.passed_arg list) ~origin ~result_type ~declared_result_type =
  let env = state.env in
  let location = Env.locate env state.source origin in
  let fn_type =
    match fn_ty with
    | Types.Function fn_type -> fn_type
    | _ -> Env.raise_unsupported location Unreadable_function_value
  in
  let knowledge = State.find_callable_for_place state callee_place callee_term in
  match knowledge with
  | Some (State.Named_function { path; instantiation; _ }) -> (
      let resolved =
        Callee.resolve env state.substitution
          (Core.Function { path; instantiation })
          ~lends:None ~uses:fn_type.uses
      in
      match resolved.target with
      | Definition definition ->
          let is_recursive = Env.is_in_recursion_group env definition.path in
          if not (State.is_spec state) then
            Option.iter
              (fun (termination : State.termination_hooks) ->
                termination.check_call state ~origin resolved (Calls.entries_of values))
              state.termination;
          Calls.apply state ~is_recursive ~origin ~result_type ~declared_result_type resolved values
      | Function_value | Intrinsic _ ->
          apply_unknown_indirect state ~callee_term ~fn_ty ~fn_type ~knowledge ~values ~location
            ~result_type ~declared_result_type)
  | _ ->
      apply_unknown_indirect state ~callee_term ~fn_ty ~fn_type ~knowledge ~values ~location
        ~result_type ~declared_result_type
