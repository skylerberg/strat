let assert_type_invariant ?(includes_ranges = false) ?(assume_valid = false) vc
    (runner : Spec.runner) (store : Store.t) ~location ~moment ty term =
  if Store.is_known_valid store ty term then store
  else
    let eval_formula ~source ~substitution ~self ~locals ~result ~binders formula =
      let t, assumes, notes =
        Spec.eval_formula runner ~in_axiom:false ~source ~substitution ~self ~locals ~result ~binders
          formula
      in
      Vc.emit_notes vc notes;
      (t, assumes)
    in
    let goal, assumes =
      Validity_theory.expand_validity runner.env ~eval_formula ~validating:[]
        ~includes_invariants:true ~includes_ranges ~deep:false ~binders:[] ty term
    in
    match goal with
    | Logic.Boolean true -> Store.note_valid store ty term
    | goal ->
        Vc.emit_assumes vc assumes;
        Vc.emit_assert vc (Vc.make_check location (Invariant_may_fail { type_ = ty; moment }) goal);
        if assume_valid then Vc.emit_assume vc goal;
        Store.note_valid store ty term

let check_argument_invariants vc (runner : Spec.runner) store ~location
    (values : Store.passed_arg list) =
  List.fold_left
    (fun store (arg : Store.passed_arg) ->
      assert_type_invariant ~includes_ranges:true ~assume_valid:true vc runner store ~location
        ~moment:(When_passed { at = location; callee = None })
        arg.type_ arg.term)
    store values

let havoc_mut vc (ctx : Places.context) (store : Store.t) (values : Store.passed_arg list)
    ~list_modified =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let store, pendings, written =
    List.fold_left
      (fun (store, pendings, written) (arg : Store.passed_arg) ->
        match (arg.mode, arg.place) with
        | Language.Mode.Mut, Some place ->
            let before = snd (Vc.build (fun b -> Places.read_place b ctx store place)) in
            let fresh_part ~is_elements ty old_part =
              let next = Logic.Symbol (Symbols.fresh symbols "mut" (Encoding.sort_of ty)) in
              if is_elements then
                (match (Sequences.model_of env ty old_part, Sequences.model_of env ty next) with
                | Some (elem, old_model), Some (_, new_model) ->
                    Vc.emit_assume vc
                      (Logic.equal (Sequences.make_length elem new_model)
                         (Sequences.make_length elem old_model))
                | _ -> ());
              next
            in
            let next_term =
              match list_modified arg.position with
              | Some parts ->
                  List.fold_left
                    (fun current (part : Types.modified) ->
                      match
                        Encoding.replace_part env arg.type_ current part.field_path
                          (fun part_ty old_part ->
                            fresh_part ~is_elements:part.is_elements part_ty old_part)
                      with
                      | Some updated -> updated
                      | None -> fresh_part ~is_elements:part.is_elements arg.type_ current)
                    before parts
              | None -> fresh_part ~is_elements:false arg.type_ before
            in
            let store, pending = Places.write_place_staged vc ctx store place next_term in
            Vc.emit_assume vc (Validity_theory.make_valid_term env arg.type_ next_term);
            (Store.note_valid store arg.type_ next_term, pending :: pendings, (arg.position, next_term) :: written)
        | _ -> (store, pendings, written))
      (store, [], []) values
  in
  (store, Places.combine_pending_writes (List.rev pendings), written)

let assume_contract_ensures vc (runner : Spec.runner) (definition : Callee.definition)
    (contract : Contracts.contract) ~is_spec ~spec_binders ~entries ~exits ~result ?final_result
    ~required ?(predicate = fun _ -> true) () =
  let env = runner.env and inputs = List.map snd entries in
  List.iter
    (fun (clauses : Contracts.clauses) ->
      let sub = definition.substitution_of clauses in
      let ind_premise_opt =
        if is_spec then Some (Logic.Boolean true)
        else
          let law_ind =
            Contract_theory.find_law_induction_premise env ~induction_bound:runner.induction_bound
              ~make_rank:Encoding.make_rank_term clauses ~substitution:sub ~inputs
          in
          let rec_ind =
            if Env.is_in_recursion_group env definition.path then
              match runner.find_induction_premise with
              | Some finder -> finder ~callee:definition.path clauses ~substitution:sub ~inputs
              | None -> Some (Logic.Boolean true)
            else Some (Logic.Boolean true)
          in
          match (law_ind, rec_ind) with Some a, Some b -> Some (Logic.( &&& ) a b) | _ -> None
      in
      Option.iter
        (fun ind_premise ->
          let guard = if is_spec then Logic.Boolean true else Logic.( &&& ) required ind_premise in
          let ctx =
            Spec.bind_clauses runner clauses ~substitution:sub ~entries ~exits ~result ?final_result
              ~binders:spec_binders ()
          in
          List.iter
            (fun (ensured : Mir.formula) ->
              if predicate ensured then
                match Conditions.decide env ~substitution:sub ensured.holds_when with
                | Elsewhere (Some undecided) -> Vc.emit_note vc (Undecided undecided)
                | Elsewhere None -> ()
                | Always | In_run _ -> (
                    try
                      let ev = Spec.eval ctx ensured in
                      Vc.emit_notes vc ev.notes;
                      List.iter (fun a -> Vc.emit_assume vc (Logic.( ==> ) guard a)) ev.assumptions;
                      Vc.emit_assume vc (Logic.( ==> ) guard ev.term)
                    with Env.Unsupported _ -> ()))
            clauses.ensures)
        ind_premise_opt)
    (Contracts.list_clause_sets contract)

let eval_contract_requirements vc (runner : Spec.runner) ~location ~callee_path ~evaluating_requires
    ~spec_binders ~filter_capability (definition : Callee.definition)
    (contract : Contracts.contract) entries =
  let entry_clauses = Contracts.select_precondition_clauses contract in
  let entry_sub = definition.substitution_of entry_clauses in
  let req_ctx =
    {
      (Spec.bind_clauses runner entry_clauses ~substitution:entry_sub ~entries ~exits:entries
         ~result:None ~binders:spec_binders ())
      with
      evaluating_requires;
    }
  in
  let req_results, cond_use_results, notes =
    Spec.eval_requirements ~location ~callee_path ~entry_clauses ~entry_sub ~req_ctx
      ~filter_capability
  in
  Vc.emit_notes vc notes;
  let emit ({ evaluated; check } : Spec.requirement_result) =
    Vc.emit_evaluated vc evaluated;
    Vc.emit_assert vc check
  in
  List.iter emit req_results;
  List.iter emit cond_use_results;
  Logic.conjunction
    (List.map (fun ({ evaluated; _ } : Spec.requirement_result) -> evaluated.term) req_results)

let may_use_unconditionally (env : Env.t) capability uses =
  List.exists
    (function
      | Types.Capability_unless_values _ -> false
      | cap ->
          let resolved =
            Conditions.decide_available env.lookups ~current:env.current ~condition:env.condition
              (Types.make_capability_set [ cap ])
          in
          Types.may_use capability resolved)
    (Types.list_capabilities uses)

let check_ruled_out_use vc (env : Env.t) location (callee : Callee.t) =
  match env.ruled_out with
  | Some { capability; condition }
    when (not (Types.may_use capability env.available))
         && may_use_unconditionally env capability callee.uses ->
      Vc.emit_assert vc
        (Vc.make_check location
           (Uses_where_ruled_out { capability; call = { at = location; callee = None }; condition })
           (Logic.Boolean false))
  | Some _ | None -> ()

let find_compiler_given_result (env : Env.t) (symbols : Symbols.t)
    (callee_trait : Callee.trait_method) operands =
  let method_ =
    Well_known.find_method (Path.Method { owner = callee_trait.trait.trait; name = callee_trait.name })
  in
  match (method_, callee_trait.evidence, operands) with
  | ( Some
        ( Fixed_width_integer_minimum_value | Fixed_width_integer_maximum_value
        | Fixed_width_integer_bit_width ),
      _,
      [] )
    when Types.find_integer_bits callee_trait.self_type <> None -> (
      match
        ( method_,
          Types.find_integer_range callee_trait.self_type,
          Types.find_integer_bits callee_trait.self_type )
      with
      | Some Fixed_width_integer_minimum_value, Some (low, _), _ -> Some (Logic.Integer low)
      | Some Fixed_width_integer_maximum_value, Some (_, high), _ -> Some (Logic.Integer high)
      | Some Fixed_width_integer_bit_width, _, Some (bits, _) -> Some (Logic.int bits)
      | _ -> None)
  | Some Equal_equal, _, [ left; right ]
    when Encoding.is_equality_identity env callee_trait.self_type ->
      Some (Logic.equal left right)
  | ( Some Equal_equal,
      ( Impl { impl = Path.Impl { is_derived = true; _ }; _ }
      | Derived_for_view { viewed = Path.Impl { is_derived = true; _ }; _ } ),
      [ left; right ] ) ->
      Some (Validity_theory.make_equality env symbols callee_trait.self_type left right)
  | _ -> None

let eval_intrinsic_call (env : Env.t) (symbols : Symbols.t) ~source ~is_spec ~origin ~result_type
    (operation : Intrinsic.operation) ~type_arguments ~arg_types ~arg_origins ~arg_terms :
    Vc.evaluated =
  let location = Env.locate env source origin in
  match operation with
  | Scalar scalar ->
      let types =
        match List.filter_map (function Types.Type ty -> Some ty | _ -> None) type_arguments with
        | [] -> ( match arg_types with [] -> [ result_type ] | operand_types -> operand_types)
        | types -> types
      in
      Operations.eval_primitive ~is_spec env symbols ~source ~origin scalar types arg_terms
        ~arguments:arg_origins ~fallback:(fun () ->
          Logic.Symbol
            (Symbols.fresh symbols (if is_spec then "spec_op" else "result")
               (Encoding.sort_of result_type)))
  | Buffer buffer ->
      Sequences.eval_buffer_intrinsic env symbols ~source ~origin buffer type_arguments result_type
        arg_terms
  | Runtime runtime ->
      Sequences.eval_runtime_intrinsic env symbols ~source ~origin runtime result_type arg_terms
  | Lend Storage_at -> (
      match (arg_types, arg_terms) with
      | [ storage_ty; _ ], [ storage; index ] ->
          Sequences.read_element env ~source ~origin ~is_ghost:is_spec storage_ty storage index
      | _ ->
          Env.raise_unsupported location
            (Intrinsic_at_parameter { operation; parameter = result_type }))

let make_clause_evaluator vc runner (definition : Callee.definition) ~entries ~exits ~result
    ?final_result clauses formula =
  let sub = definition.substitution_of clauses in
  let spec_ctx = Spec.bind_clauses runner clauses ~substitution:sub ~entries ~exits ~result ?final_result () in
  let ev = Spec.eval spec_ctx formula in
  Vc.emit_notes vc ev.notes;
  Vc.emit_assumes vc ev.assumptions;
  ev.term

let register_trait_laws vc (definition : Callee.definition) =
  Option.iter
    (fun ({ trait; self_type; _ } : Callee.trait_method) ->
      Vc.emit_note vc (Register_laws { trait; for_type = self_type }))
    definition.trait_method

let apply_contract vc (ctx : Places.context) ~is_recursive (store : Store.t) ~origin ~result_type
    ~declared_result_type (callee : Callee.t) (definition : Callee.definition)
    (contract : Contracts.contract) (values : Store.passed_arg list) =
  let runner = ctx.runner in
  let env = runner.env and symbols = runner.symbols in
  let is_spec = Option.is_some ctx.spec in
  let spec_binders, evaluating_requires, limiting =
    match ctx.spec with Some s -> (s.binders, s.evaluating_requires, s.limiting) | None -> ([], [], [])
  in
  let location = Env.locate env ctx.source origin in
  let may_abort = Callee.may_abort env definition in
  let is_unspecified_ghost = may_abort && ctx.is_ghost in
  let is_logic = contract.is_logic_function && Env.remove_panic callee.uses = Types.no_capabilities in
  let sequence_at_element =
    match definition.trait_method with
    | Some { trait; name = "at"; self_type; _ } when Well_known.is Index trait.trait ->
        Encoding.find_sequence_type_element self_type
    | _ -> None
  in
  let arg_sorts =
    if is_spec && is_logic then
      List.map
        (fun (p : Mir.parameter) ->
          Encoding.sort_of (Encoding.substitute_type env (definition.substitution_of contract.callee_clauses) p.type_))
        contract.callee_clauses.parameters
    else List.map (fun (a : Store.passed_arg) -> Encoding.sort_of a.type_) values
  in
  let arg_terms = List.map (fun (a : Store.passed_arg) -> a.term) values in
  if is_spec && not is_logic then (
    let term = Logic.Symbol (Symbols.fresh symbols "spec_call" (Encoding.sort_of result_type)) in
    if not may_abort then Vc.emit_assume vc (Validity_theory.make_valid_term env result_type term);
    (store, term))
  else
    let logic_symbol =
      if not is_logic then None
      else
        let fn_symbol, is_limited =
          match sequence_at_element with
          | Some elem ->
              let sym = Encoding.make_sequence_at_symbol elem in
              Symbols.declare symbols (Logic.Function (sym, arg_sorts, Encoding.sort_of result_type));
              (sym, false)
          | None ->
              let full_sym =
                Logic.Symbol.Function { callee = definition.path; type_arguments = definition.type_arguments }
              in
              let is_limited = is_spec && List.mem full_sym limiting in
              let sym =
                if is_limited then
                  Logic.Symbol.Limited { callee = definition.path; type_arguments = definition.type_arguments }
                else full_sym
              in
              Symbols.declare symbols (Logic.Function (sym, arg_sorts, Encoding.sort_of result_type));
              (sym, is_limited)
        in
        let can_call_symbol =
          Logic.Symbol.Can_call { callee = definition.path; type_arguments = definition.type_arguments }
        in
        Symbols.declare symbols (Logic.Function (can_call_symbol, arg_sorts, Logic.Bool));
        Some (fn_symbol, can_call_symbol, is_limited, Logic.Apply (fn_symbol, arg_terms))
    in
    match logic_symbol with
    | Some (fn_symbol, _, _, applied) when is_spec && may_abort && Option.is_none sequence_at_element ->
        Vc.emit_note vc (Withheld (fn_symbol, definition.path));
        (store, applied)
    | Some (_, _, true, applied) when is_spec ->
        Vc.emit_assume vc (Encoding.make_in_range result_type applied);
        (store, applied)
    | Some (_, _, _, applied) when is_spec && List.exists (Path.equal definition.path) evaluating_requires ->
        Vc.emit_assume vc (Encoding.make_in_range result_type applied);
        (store, applied)
    | _ ->
        let entries = List.map (fun (a : Store.passed_arg) -> (a.position, a.term)) values in
        let filter_capability =
          if is_spec then fun _ -> true
          else fun cap ->
            let base = Types.find_base cap in
            Types.may_use base callee.uses && not (Types.may_use base env.available)
        in
        let required =
          eval_contract_requirements vc runner ~location ~callee_path:definition.path
            ~evaluating_requires ~spec_binders ~filter_capability definition contract entries
        in
        let after_store, pending_havoc, written =
          if is_spec then (store, Places.empty_pending_write, [])
          else havoc_mut vc ctx store values ~list_modified:(Contracts.list_modified_parts env definition.path)
        in
        let exits =
          List.map (fun (pos, entry) -> (pos, Option.value (List.assoc_opt pos written) ~default:entry)) entries
        in
        let result_term =
          match logic_symbol with
          | Some (fn_symbol, can_call_symbol, _, applied) ->
              if is_unspecified_ghost && Option.is_none sequence_at_element then
                Vc.emit_note vc (Withheld (fn_symbol, definition.path))
              else if Option.is_none sequence_at_element then (
                Vc.emit_note vc (Register_contract { definition; contract; function_symbol = fn_symbol; can_call_symbol });
                Vc.emit_assume vc (Logic.Apply (can_call_symbol, arg_terms)));
              applied
          | None -> Logic.Symbol (Symbols.fresh symbols "result" (Encoding.sort_of result_type))
        in
        Vc.emit_assume vc (Encoding.make_in_range result_type result_term);
        let after_store =
          if is_unspecified_ghost || is_spec then after_store
          else (
            Vc.emit_assume vc (Validity_theory.make_valid_term env result_type result_term);
            Store.note_valid after_store result_type result_term)
        in
        if (not is_unspecified_ghost) && not (is_spec && not (Types.equal result_type Types.unit)) then
          assume_contract_ensures vc runner definition contract ~is_spec ~spec_binders ~entries ~exits
            ~result:(Some result_term) ~required ();
        let after_store = Places.finalize_write vc after_store pending_havoc in
        let after_store =
          match ctx.charges with
          | Some tracker when not ctx.is_ghost ->
              Charges.spend_call vc tracker after_store callee values
                (Contract_call
                   {
                     source = ctx.source;
                     origin;
                     definition;
                     contract;
                     changed = written;
                     result = result_term;
                     result_type = declared_result_type;
                     final = None;
                     is_recursive;
                     eval_clause = make_clause_evaluator vc runner definition ~entries ~exits ~result:(Some result_term);
                   })
          | _ -> after_store
        in
        (after_store, result_term)

let apply vc (ctx : Places.context) ?(is_recursive = false) ?(arg_origins = []) (store : Store.t)
    ~origin ~result_type ~declared_result_type (callee : Callee.t) (values : Store.passed_arg list) =
  let runner = ctx.runner in
  let env = runner.env and symbols = runner.symbols in
  let is_spec = Option.is_some ctx.spec in
  let location = Env.locate env ctx.source origin in
  if (not ctx.is_ghost) && not is_spec then check_ruled_out_use vc env location callee;
  let store =
    match callee.target with
    | Intrinsic _ -> store
    | Definition _ | Function_value ->
        if is_spec then store else check_argument_invariants vc runner store ~location values
  in
  let apply_definition (definition : Callee.definition) =
    register_trait_laws vc definition;
    match definition.contract with
    | Some contract ->
        apply_contract vc ctx ~is_recursive store ~origin ~result_type ~declared_result_type callee
          definition contract values
    | None ->
        let store, pending, _ =
          if is_spec then (store, Places.empty_pending_write, [])
          else havoc_mut vc ctx store values ~list_modified:(Contracts.list_modified_parts env definition.path)
        in
        let store = Places.finalize_write vc store pending in
        let result =
          Logic.Symbol
            (Symbols.fresh symbols (if is_spec then "spec_call" else "result") (Encoding.sort_of result_type))
        in
        if not (is_spec && Callee.may_abort env definition) then
          Vc.emit_assume vc (Validity_theory.make_valid_term env result_type result);
        let store =
          match ctx.charges with
          | Some tracker when not ctx.is_ghost -> Charges.spend_call vc tracker store callee values Without_contract
          | _ -> store
        in
        (store, result)
  in
  match callee.target with
  | Definition ({ trait_method = Some trait_method; _ } as definition) -> (
      register_trait_laws vc definition;
      match find_compiler_given_result env symbols trait_method (List.map (fun (a : Store.passed_arg) -> a.term) values) with
      | Some term ->
          let store =
            match ctx.charges with
            | Some tracker when not ctx.is_ghost ->
                Charges.spend_call vc tracker store callee values
                  (Derived_equality { result_type = declared_result_type; result = term })
            | _ -> store
          in
          (store, term)
      | None -> apply_definition definition)
  | Definition definition -> apply_definition definition
  | Function_value -> Env.raise_unsupported location Unreadable_function_value
  | Intrinsic { operation; type_arguments } ->
      let ev =
        eval_intrinsic_call env symbols ~source:ctx.source ~is_spec ~origin ~result_type operation
          ~type_arguments
          ~arg_types:(List.map (fun (a : Store.passed_arg) -> a.type_) values)
          ~arg_origins
          ~arg_terms:(List.map (fun (a : Store.passed_arg) -> a.term) values)
      in
      Vc.emit_evaluated vc ev;
      let store =
        match ctx.charges with
        | Some tracker when not ctx.is_ghost ->
            Charges.spend_intrinsic vc tracker store operation values ~changed:[]
              ~result_type:declared_result_type ~result:ev.term
        | _ -> store
      in
      (store, ev.term)

let apply_lend vc (ctx : Places.context) ?(is_recursive = false) (store : Store.t) ~origin ~part_key
    ~part_type ~declared_part_type ~mode (callee : Callee.t) (values : Store.passed_arg list) =
  let runner = ctx.runner in
  let env = runner.env and symbols = runner.symbols in
  let location = Env.locate env ctx.source origin in
  match (callee.target, values) with
  | Intrinsic { operation = Lend Storage_at; _ }, [ storage; index ] ->
      let read_ev =
        Sequences.read_element env ~source:ctx.source ~origin ~is_ghost:ctx.is_ghost storage.type_
          storage.term index.term
      in
      Vc.emit_evaluated vc read_ev;
      let store =
        match (mode, storage.place) with
        | Language.Mode.Mut, Some storage_place ->
            Store.add_lend store
              {
                part_key;
                part_type;
                loan_id = None;
                target =
                  Storage_element
                    {
                      storage_place;
                      storage_type = storage.type_;
                      element_type = part_type;
                      index = index.term;
                      origin;
                      location;
                    };
              }
        | _ -> store
      in
      (store, read_ev.term)
  | Definition definition, _ -> (
      register_trait_laws vc definition;
      match (mode, definition.contract) with
      | Language.Mode.Mut, Some contract ->
          let store = check_argument_invariants vc runner store ~location values in
          let entries = List.map (fun (a : Store.passed_arg) -> (a.position, a.term)) values in
          let required =
            eval_contract_requirements vc runner ~location ~callee_path:definition.path
              ~evaluating_requires:[] ~spec_binders:[] ~filter_capability:(fun _ -> false)
              definition contract entries
          in
          let store, pending_lend, written =
            havoc_mut vc ctx store values ~list_modified:(Contracts.list_modified_parts env definition.path)
          in
          let at_lend_exits =
            List.map (fun (pos, entry) -> (pos, Option.value (List.assoc_opt pos written) ~default:entry)) entries
          in
          let lent_term = Logic.Symbol (Symbols.fresh symbols "lent" (Encoding.sort_of part_type)) in
          Vc.emit_assume vc (Validity_theory.make_valid_term env part_type lent_term);
          assume_contract_ensures vc runner definition contract ~is_spec:false ~spec_binders:[]
            ~entries ~exits:at_lend_exits ~result:(Some lent_term) ~required
            ~predicate:Spec.holds_where_lent ();
          let store = Places.finalize_write vc store pending_lend in
          let store =
            Store.add_lend store
              {
                part_key;
                part_type;
                loan_id = None;
                target =
                  Contract_call
                    {
                      origin;
                      location;
                      callee;
                      definition;
                      contract;
                      passed_args = values;
                      lent_term;
                      part_type;
                      declared_part_type;
                      is_recursive;
                    };
              }
          in
          (Store.note_valid store part_type lent_term, lent_term)
      | _ ->
          apply vc ctx ~is_recursive store ~origin ~result_type:part_type
            ~declared_result_type:declared_part_type callee values)
  | _ ->
      apply vc ctx ~is_recursive store ~origin ~result_type:part_type
        ~declared_result_type:declared_part_type callee values

let finish_one_lend vc (ctx : Places.context) (store : Store.t) (lend : Store.active_lend) =
  let runner = ctx.runner in
  let env = runner.env and symbols = runner.symbols in
  match Locals.find_opt lend.part_key store.locals with
  | None -> store
  | Some final_val -> (
      match lend.target with
      | Storage_element { storage_place; storage_type; index; origin; location; _ } ->
          let _ =
            assert_type_invariant ~includes_ranges:true vc runner store ~location
              ~moment:When_lend_ends lend.part_type final_val
          in
          let current = Places.read_place vc ctx store storage_place in
          let read_before =
            Sequences.read_element env ~source:ctx.source ~origin ~is_ghost:true storage_type
              current index
          in
          let write_ev =
            Sequences.write_element env symbols ~source:ctx.source ~origin storage_type current index
              final_val
          in
          Vc.emit_assumes vc write_ev.update_assumptions;
          Vc.emit_assume vc write_ev.valid_assumption;
          Vc.emit_block vc
            (Potentials.assume_element_potential_change env symbols storage_type ~before:current
               ~after:write_ev.term ~replaced:read_before.term ~written:final_val);
          Places.write_place vc ctx store storage_place write_ev.term
      | Contract_call
          { origin; location; callee; definition; contract; passed_args; lent_term; part_type; declared_part_type; is_recursive }
        ->
          let _ =
            assert_type_invariant ~includes_ranges:true vc runner store ~location
              ~moment:When_lend_ends part_type final_val
          in
          let entries = List.map (fun (a : Store.passed_arg) -> (a.position, a.term)) passed_args in
          let lender = List.filter (fun (a : Store.passed_arg) -> a.position = 0) passed_args in
          let store, pending_end, lender_written =
            havoc_mut vc ctx store lender ~list_modified:(Contracts.list_modified_parts env definition.path)
          in
          let exits =
            List.map (fun (pos, entry) -> (pos, Option.value (List.assoc_opt pos lender_written) ~default:entry)) entries
          in
          assume_contract_ensures vc runner definition contract ~is_spec:false ~spec_binders:[]
            ~entries ~exits ~result:(Some lent_term) ~final_result:final_val
            ~required:(Logic.Boolean true) ~predicate:Spec.holds_at_lend_end ();
          let store = Places.finalize_write vc store pending_end in
          match ctx.charges with
          | Some tracker when not ctx.is_ghost ->
              Charges.spend_call vc tracker store callee passed_args
                (Contract_call
                   {
                     source = ctx.source;
                     origin;
                     definition;
                     contract;
                     changed = exits;
                     result = lent_term;
                     result_type = declared_part_type;
                     final = Some final_val;
                     is_recursive;
                     eval_clause =
                       make_clause_evaluator vc runner definition ~entries ~exits
                         ~result:(Some lent_term) ~final_result:final_val;
                   })
          | _ -> store)

let finish_lends vc (ctx : Places.context) (store : Store.t) (lends : Store.active_lend list) =
  List.fold_left (finish_one_lend vc ctx) store lends
