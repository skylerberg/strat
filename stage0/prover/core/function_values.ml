let resolve_named_definition env substitution path instantiation =
  match
    (Callee.resolve env substitution
       (Core.Function { path; instantiation })
       ~lends:None ~uses:Types.no_capabilities)
      .target
  with
  | Definition definition -> Some definition
  | Function_value | Intrinsic _ -> None

let emit_named_axioms vc (ctx : Places.context) ~(definition : Callee.definition)
    ~(contract : Contracts.contract) ~(fn_type : Types.function_type) ~fn_ty ~fn_val =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let rb = Callbacks.make_relation_binders symbols "named" fn_type in
  let entry_clauses = Contracts.select_precondition_clauses contract in
  let entry_sub = definition.substitution_of entry_clauses in
  let mark = Symbols.mark symbols in
  let eval_if_holding sub spec_ctx (formula : Mir.formula) =
    match Conditions.decide env ~substitution:sub formula.holds_when with
    | Always | In_run _ -> Some (ctx.runner.eval_spec ~in_axiom:true spec_ctx formula).term
    | Elsewhere _ -> None
  in
  let req_binders =
    List.map (fun (_, _, ty, sym) -> (sym, Encoding.sort_of ty, Logic.Boolean true)) rb.inputs
  in
  let req_ctx =
    Spec.bind_clauses ctx.runner entry_clauses ~substitution:entry_sub ~entries:rb.entries
      ~exits:rb.entries ~result:None ~binders:req_binders ()
  in
  let req_terms =
    List.filter_map
      (fun (req : Mir.requirement) -> eval_if_holding entry_sub req_ctx req.clause)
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
    if Callbacks.is_in_the_logic fn_type && contract.is_logic_function then (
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
      Vc.emit_note vc
        (Register_contract
           { definition; contract; function_symbol = fn_sym; can_call_symbol = can_call_sym });
      let applied = Callbacks.apply_function fn_type fn_val param_terms in
      Vc.emit_assume vc
        (Logic.forall ~trigger:[ applied ]
           (param_binders, Logic.equal applied (Logic.Apply (fn_sym, param_terms))));
      Vc.emit_assume vc
        (Logic.forall
           ~trigger:[ Logic.Apply (fn_sym, param_terms) ]
           ( param_binders,
             Logic.( ==> )
               (Logic.conjunction (valid_terms @ req_terms))
               (Logic.Apply (can_call_sym, param_terms)) )));
    Callbacks.emit_logic_link vc symbols fn_type fn_ty fn_val);
  let all_spec_binders =
    List.map (fun (sym, sort) -> (sym, sort, Logic.Boolean true)) rb.all_binders
  in
  let ens_terms =
    if Path.equal definition.path env.current then []
    else
      List.concat_map
        (fun (clauses : Contracts.clauses) ->
          let cs_sub = definition.substitution_of clauses in
          let ens_ctx =
            Spec.bind_clauses ctx.runner clauses ~substitution:cs_sub ~entries:rb.entries
              ~exits:rb.exits ~result:(Some rb.result_term) ~binders:all_spec_binders ()
          in
          List.filter_map (eval_if_holding cs_sub ens_ctx) clauses.ensures)
        (Contracts.list_clause_sets contract)
  in
  if
    ens_terms <> [] && not (List.exists (Symbols.mentions_fresh_since mark) (req_terms @ ens_terms))
  then
    let holds =
      Callbacks.make_callback_ensures_term fn_type fn_val (Encoding.sort_of fn_ty)
        (List.map
           (fun (index, mode, ty, in_sym) ->
             ( mode,
               ty,
               Logic.Symbol in_sym,
               Option.map (fun (sym, _) -> Logic.Symbol sym) (List.assoc_opt index rb.muts) ))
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

let check_definition_requires vc runner (definition : Callee.definition) contract ~location ~entries
    ~describe =
  let clauses = Contracts.select_precondition_clauses contract in
  let req_ctx =
    Spec.bind_clauses runner clauses
      ~substitution:(definition.substitution_of clauses)
      ~entries ~exits:entries ~result:None ()
  in
  Callbacks.assert_formulas vc req_ctx
    (List.map (fun (req : Mir.requirement) -> req.clause) clauses.requires)
    ~make_check:(fun formula term ->
      Vc.make_check
        ~cited:(clauses.callee.key, formula.origin)
        location
        (describe (Env.quote clauses.callee formula.origin))
        term)

let assume_function_ref vc (ctx : Places.context) ~path ~instantiation ~fn_ty ~fn_val =
  let env = ctx.runner.env in
  match (resolve_named_definition env ctx.substitution path instantiation, fn_ty) with
  | Some definition, Types.Function fn_type -> (
      match Contracts.find_function_contract env definition.path with
      | Some contract -> emit_named_axioms vc ctx ~definition ~contract ~fn_type ~fn_ty ~fn_val
      | None -> ())
  | _ -> ()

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
            let use : Catalog.Prover.function_use =
              if Option.is_some cb_opt then Passed_for_parameter else Used_as_value fn_ty
            in
            Callbacks.check_contract_subtyping vc ctx ~location ~inputs:fn_type.inputs
              ~output:fn_type.output ~expected_cb:cb_opt
              ~list_modified:(Contracts.list_modified_parts env path)
              ~check_actual_requires:(fun inner fresh_inputs ->
                let entries = List.mapi (fun index (_, _, term) -> (index, term)) fresh_inputs in
                check_definition_requires inner ctx.runner definition contract ~location ~entries
                  ~describe:(fun clause ->
                    Function_requirement { function_ = Named_function path; clause; use }))
              ~assume_actual_ensures:(fun inner exit_params _ res_term ->
                let entries = List.mapi (fun index (_, _, entry, _) -> (index, entry)) exit_params
                and exits =
                  List.mapi
                    (fun index (_, _, entry, ex) -> (index, Option.value ex ~default:entry))
                    exit_params
                in
                List.iter
                  (fun (clauses : Contracts.clauses) ->
                    let ens_ctx =
                      Spec.bind_clauses ctx.runner clauses
                        ~substitution:(definition.substitution_of clauses)
                        ~entries ~exits ~result:(Some res_term) ()
                    in
                    Callbacks.assume_formulas inner ens_ctx clauses.ensures)
                  (Contracts.list_clause_sets contract))
              ~unpromised:(Ensures_may_not_promise path))
        definition.contract
  | _ -> ()

let lower_indirect_call vc (ctx : Places.context) (store : Store.t) ~callee_term ~fn_ty
    ~(values : Store.passed_arg list) ~origin ~result_type ~declared_result_type =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let location = Env.locate env ctx.source origin in
  let fn_type =
    match fn_ty with
    | Types.Function fn_type -> fn_type
    | _ -> Env.raise_unsupported location Unreadable_function_value
  in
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
    if is_ghost then store else Calls.check_argument_invariants vc ctx.runner store ~location values
  in
  (if not is_spec then
     match (knowledge, named_def) with
     | Some (Callback_parameter { name; contract = cb; inherited }), _ ->
         let cb_source, base =
           Callbacks.make_callback_base ctx.runner ~source:ctx.source ~substitution:ctx.substitution
             store inherited
         in
         let params =
           List.map (fun (arg : Store.passed_arg) -> (arg.type_, arg.term, None)) values
         in
         Callbacks.assert_formulas vc
           (Callbacks.bind_callback_inputs base cb.inputs params ~use_exit:false) cb.requires
           ~make_check:(fun req term ->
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
             let entries =
               List.map (fun (arg : Store.passed_arg) -> (arg.position, arg.term)) values
             in
             check_definition_requires vc ctx.runner definition contract ~location ~entries
               ~describe:(fun clause ->
                 Precondition_may_fail { clause; call = { at = location; callee = Some path } }))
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
          ctx.substitution ~lambdas:ctx.lambdas ctx.lambdas.(body) ~may_abort:env.lookups.may_abort
    | _ -> not (Types.states_no_allocation fn_type.costs)
  in
  let is_unspecified_ghost = is_ghost && fn_may_abort in
  let result =
    if Callbacks.is_in_the_logic fn_type then
      Callbacks.apply_function fn_type callee_term
        (List.map (fun (arg : Store.passed_arg) -> arg.term) values)
    else Symbols.fresh symbols "call_result" (Encoding.sort_of result_type)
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
           Callbacks.make_callback_base ctx.runner ~source:ctx.source ~substitution:ctx.substitution
             ~result after_store inherited
         in
         let params =
           List.map
             (fun (arg : Store.passed_arg) ->
               (arg.type_, arg.term, List.assoc_opt arg.position written))
             values
         in
         Callbacks.assume_formulas vc
           (Callbacks.bind_callback_inputs base cb.inputs params ~use_exit:true)
           cb.ensures
     | _ -> ());
  if (not is_spec) && not is_unspecified_ghost then
    Vc.emit_assume vc
      (Callbacks.make_callback_ensures_term fn_type callee_term (Encoding.sort_of fn_ty)
         (List.map
            (fun (arg : Store.passed_arg) ->
              (arg.mode, arg.type_, arg.term, List.assoc_opt arg.position written))
            values)
         result);
  let after_store = Places.finalize_write vc after_store pending in
  let after_store =
    match ctx.charges with
    | Some tracker when not ctx.is_ghost ->
        Call_charges.spend_indirect_call vc tracker after_store ~location fn_type callee_term values
          ~changed:written ~result_type:declared_result_type ~result
    | _ -> after_store
  in
  (after_store, result)

let lower_assign vc (ctx : Places.context) (store : Store.t) ~target ~path ~instantiation
    ~is_argument ~rvalue ~origin =
  let env = ctx.runner.env in
  let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
  let store, fn_val = Rvalues.lower vc ctx store rvalue ~origin ~result_type in
  let store = Places.write_place vc ctx store target fn_val in
  let store =
    Store.record_callable store fn_val (Named_function { path; instantiation; type_ = result_type })
  in
  if Option.is_some ctx.spec then
    assume_function_ref vc ctx ~path ~instantiation ~fn_ty:result_type ~fn_val
  else if not is_argument then
    verify_function_ref vc ctx ~path ~instantiation ~fn_ty:result_type ~fn_val ~cb_opt:None
      ~check_escaping:true ~origin;
  Places.continue_with store
