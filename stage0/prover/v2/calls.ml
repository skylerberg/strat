let entries_of (values : Store.passed_arg list) =
  List.map (fun (a : Store.passed_arg) -> (a.position, a.term)) values

let exits_of entries written =
  List.map
    (fun (pos, entry) -> (pos, Option.value (List.assoc_opt pos written) ~default:entry))
    entries

let assert_type_invariant ?(deep = false) vc (runner : Spec.runner) (store : Store.t) ~location
    ~moment ty term =
  if Store.is_known_valid store ty term then store
  else
    let eval_formula ~source ~substitution ~self ~locals ~result ~binders formula =
      let t, assumes, notes =
        Spec.eval_formula runner ~in_axiom:false ~source ~substitution ~self ~locals ~result
          ~binders formula
      in
      Vc.emit_notes vc notes;
      (t, assumes)
    in
    let goal, assumes =
      Validity_theory.expand_validity runner.env ~eval_formula ~validating:[]
        ~includes_invariants:true ~includes_ranges:false ~deep ~binders:[] ty term
    in
    (match goal with
    | Logic.Boolean true -> ()
    | goal ->
        Vc.emit_assumes vc assumes;
        Vc.emit_assert vc (Vc.make_check location (Invariant_may_fail { type_ = ty; moment }) goal));
    if deep then (
      Vc.emit_assume vc (Validity_theory.make_valid_term runner.env ty term);
      Store.note_valid store ty term)
    else store

let check_argument_invariants vc (runner : Spec.runner) store ~location
    (values : Store.passed_arg list) =
  List.fold_left
    (fun store (arg : Store.passed_arg) ->
      assert_type_invariant ~deep:true vc runner store ~location
        ~moment:(When_passed { at = location; callee = None })
        arg.type_ arg.term)
    store values

let havoc_mut vc (ctx : Places.context) (store : Store.t) (values : Store.passed_arg list)
    ~list_modified =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let fresh_part ~is_elements ty old_part =
    let next = Logic.Symbol (Symbols.fresh symbols "mut" (Encoding.sort_of ty)) in
    (if is_elements then
       match (Sequences.model_of env ty old_part, Sequences.model_of env ty next) with
       | Some (elem, old_model), Some (_, new_model) ->
           Vc.emit_assume vc
             (Logic.equal
                (Sequences.make_length elem new_model)
                (Sequences.make_length elem old_model))
       | _ -> ());
    next
  in
  let store, pendings, written =
    List.fold_left
      (fun (store, pendings, written) (arg : Store.passed_arg) ->
        match (arg.mode, arg.place) with
        | Language.Mode.Mut, Some place ->
            let before = snd (Vc.build (fun b -> Places.read_place b ctx store place)) in
            let next_term =
              match list_modified arg.position with
              | Some parts ->
                  List.fold_left
                    (fun current (part : Types.modified) ->
                      match
                        Encoding.replace_part env arg.type_ current part.field_path
                          (fresh_part ~is_elements:part.is_elements)
                      with
                      | Some updated -> updated
                      | None -> fresh_part ~is_elements:part.is_elements arg.type_ current)
                    before parts
              | None -> fresh_part ~is_elements:false arg.type_ before
            in
            let store, pending = Places.write_place_staged vc ctx store place next_term in
            Vc.emit_assume vc (Validity_theory.make_valid_term env arg.type_ next_term);
            ( Store.note_valid store arg.type_ next_term,
              pending :: pendings,
              (arg.position, next_term) :: written )
        | _ -> (store, pendings, written))
      (store, [], []) values
  in
  (store, Places.combine_pending_writes (List.rev pendings), written)

let name_term (symbols : Symbols.t) ty term =
  let holds_call =
    Logic.exists_subterm (function
      | Logic.Apply ((Logic.Symbol.Function _ | Logic.Symbol.Limited _), _) -> true
      | _ -> false)
  in
  if not (holds_call term) then term
  else
    let symbol = Logic.Symbol.Named_term term in
    Symbols.declare symbols (Logic.Constant (symbol, Encoding.sort_of ty));
    Logic.Symbol symbol

let find_defining_term (fn_symbol : Logic.symbol) (applied : Logic.term) (term : Logic.term) =
  let has_application =
    Logic.exists_subterm (function Logic.Apply (sym, _) -> sym = fn_symbol | _ -> false)
  in
  match term with
  | Logic.Operation (Equal, [ left; right ]) when left = applied && not (has_application right) ->
      Some right
  | Logic.Operation (Equal, [ left; right ]) when right = applied && not (has_application left) ->
      Some left
  | _ -> None

let assume_contract_ensures vc (runner : Spec.runner) (definition : Callee.definition)
    (contract : Contracts.contract) ~is_spec ~spec_binders ~entries ~exits ~result ?final_result
    ?logic_applied ~required ?(predicate = fun _ -> true) () =
  let env = runner.env in
  let defining = ref None in
  let guard = if is_spec then Logic.Boolean true else required in
  List.iter
    (fun (clauses : Contracts.clauses) ->
      let sub = definition.substitution_of clauses in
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
                  Vc.emit_assume vc (Logic.( ==> ) guard ev.term);
                  if Option.is_none !defining then
                    Option.iter
                      (fun (fn_sym, applied) ->
                        defining := find_defining_term fn_sym applied ev.term)
                      logic_applied
                with Env.Unsupported _ -> ()))
        clauses.ensures)
    (Contracts.list_clause_sets contract);
  !defining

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
  let callee_clauses = contract.callee_clauses in
  let callee_sub = definition.substitution_of callee_clauses in
  let callee_ctx =
    {
      (Spec.bind_clauses runner callee_clauses ~substitution:callee_sub ~entries ~exits:entries
         ~result:None ~binders:spec_binders ())
      with
      evaluating_requires;
    }
  in
  let reqs, cond_uses, notes =
    Spec.eval_requirements ~location ~callee_path ~entry_clauses ~entry_sub ~req_ctx ~callee_clauses
      ~callee_sub ~callee_ctx ~filter_capability
  in
  Vc.emit_notes vc notes;
  let emit ({ evaluated; check } : Spec.requirement_result) =
    Vc.emit_notes vc evaluated.notes;
    Vc.emit_assumes vc evaluated.assumptions;
    Vc.emit_assert vc check
  in
  List.iter emit reqs;
  List.iter emit cond_uses;
  Logic.conjunction
    (List.map (fun ({ evaluated; _ } : Spec.requirement_result) -> evaluated.term) reqs)

let may_use_unconditionally (env : Env.t) capability (uses : Types.capability_set) =
  List.exists
    (function
      | Types.Capability_unless_values _ -> false
      | cap ->
          Types.may_use capability
            (Conditions.decide_available env.lookups ~current:env.current ~condition:env.condition
               (Types.make_capability_set [ cap ])))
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

let find_compiler_given_result (callee_trait : Callee.trait_method) operands =
  let method_ =
    Well_known.find_method
      (Path.Method { owner = callee_trait.trait.trait; name = callee_trait.name })
  in
  match (method_, operands) with
  | ( Some
        ( Fixed_width_integer_minimum_value | Fixed_width_integer_maximum_value
        | Fixed_width_integer_bit_width ),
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
  | Some Equal_equal, [ left; right ] when Encoding.is_equality_identity callee_trait.self_type ->
      Some (Logic.equal left right)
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
            (Symbols.fresh symbols
               (if is_spec then "spec_op" else "result")
               (Encoding.sort_of result_type)))
  | Buffer buffer ->
      Sequences.eval_buffer_intrinsic env symbols ~source ~origin buffer type_arguments result_type
        arg_terms
  | Runtime runtime ->
      Sequences.eval_runtime_intrinsic env symbols ~source ~origin runtime result_type arg_terms
  | Lend Storage_at -> (
      match (arg_types, arg_terms) with
      | [ storage_ty; _ ], [ storage; index ] ->
          Sequences.read_storage_element env ~source ~origin ~is_ghost:is_spec storage_ty storage
            index
      | _ ->
          Env.raise_unsupported location
            (Intrinsic_at_parameter { operation; parameter = result_type }))

let spend_contract_call vc (ctx : Places.context) store callee values ~origin ~definition ~contract
    ~entries ~exits ~changed ~result ~result_type ~final ~is_recursive =
  match ctx.charges with
  | Some tracker when not ctx.is_ghost ->
      let eval_clause clauses formula =
        let sub = definition.Callee.substitution_of clauses in
        let spec_ctx =
          Spec.bind_clauses ctx.runner clauses ~substitution:sub ~entries ~exits
            ~result:(Some result) ?final_result:final ()
        in
        let ev = Spec.eval spec_ctx formula in
        Vc.emit_notes vc ev.notes;
        Vc.emit_assumes vc ev.assumptions;
        ev.term
      in
      Charges.spend_call vc tracker store callee values
        (Contract_call
           {
             source = ctx.source;
             origin;
             definition;
             contract;
             changed;
             result;
             result_type;
             final;
             is_recursive;
             eval_clause;
           })
  | _ -> store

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
    match ctx.spec with
    | Some s -> (s.binders, s.evaluating_requires, s.limiting)
    | None -> ([], [], [])
  in
  let location = Env.locate env ctx.source origin in
  let may_abort = Callee.may_abort env definition in
  let is_unspecified_ghost = may_abort && ctx.is_ghost in
  let is_logic =
    contract.is_logic_function && Env.remove_panic callee.uses = Types.no_capabilities
  in
  let sequence_at_element =
    match definition.trait_method with
    | Some { trait; name = "at"; self_type; _ } when Well_known.is Index trait.trait ->
        Encoding.find_sequence_type_element self_type
    | _ -> None
  in
  Option.iter (fun elem -> Vc.emit_note vc (Register_sequence_elements elem)) sequence_at_element;
  let values =
    if is_spec then values
    else
      List.map
        (fun (a : Store.passed_arg) ->
          if a.mode = Language.Mode.Mut || Logic.mentions ctx.bound_vars a.term then a
          else { a with term = name_term symbols a.type_ a.term })
        values
  in
  let arg_sorts =
    if is_spec && is_logic then
      List.map
        (fun (p : Mir.parameter) ->
          Encoding.sort_of
            (Encoding.substitute_type env
               (definition.substitution_of contract.callee_clauses)
               p.type_))
        contract.callee_clauses.parameters
    else List.map (fun (a : Store.passed_arg) -> Encoding.sort_of a.type_) values
  in
  let arg_terms = List.map (fun (a : Store.passed_arg) -> a.term) values in
  if is_spec && not is_logic then (
    let term = Logic.Symbol (Symbols.fresh symbols "spec_call" (Encoding.sort_of result_type)) in
    if not may_abort then Vc.emit_assume vc (Validity_theory.make_valid_term env result_type term);
    (store, term))
  else
    let uses_can_call = is_logic && Contract_theory.needs_can_call env definition contract in
    let logic_symbol =
      if not is_logic then None
      else
        let fn_symbol, is_limited =
          match sequence_at_element with
          | Some elem ->
              let sym = Encoding.make_sequence_at_symbol elem in
              Symbols.declare symbols
                (Logic.Function (sym, arg_sorts, Encoding.sort_of result_type));
              (sym, false)
          | None ->
              let full_sym =
                Logic.Symbol.Function
                  { callee = definition.path; type_arguments = definition.type_arguments }
              in
              let is_limited = is_spec && List.mem full_sym limiting in
              let sym =
                if is_limited then
                  Logic.Symbol.Limited
                    { callee = definition.path; type_arguments = definition.type_arguments }
                else full_sym
              in
              Symbols.declare symbols
                (Logic.Function (sym, arg_sorts, Encoding.sort_of result_type));
              (sym, is_limited)
        in
        let can_call_symbol =
          Logic.Symbol.Can_call
            { callee = definition.path; type_arguments = definition.type_arguments }
        in
        if uses_can_call && Option.is_none sequence_at_element then
          Symbols.declare symbols (Logic.Function (can_call_symbol, arg_sorts, Logic.Bool));
        Some (fn_symbol, can_call_symbol, is_limited, Logic.Apply (fn_symbol, arg_terms))
    in
    match logic_symbol with
    | Some (fn_symbol, _, _, applied)
      when is_spec && may_abort && Option.is_none sequence_at_element ->
        Vc.emit_note vc (Withheld (fn_symbol, definition.path));
        (store, applied)
    | Some (_, _, true, applied) when is_spec ->
        Vc.emit_assume vc (Encoding.make_in_range result_type applied);
        (store, applied)
    | Some (_, _, _, applied)
      when is_spec && List.exists (Path.equal definition.path) evaluating_requires ->
        Vc.emit_assume vc (Encoding.make_in_range result_type applied);
        (store, applied)
    | _ ->
        let entries = entries_of values in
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
          else
            havoc_mut vc ctx store values
              ~list_modified:(Contracts.list_modified_parts env definition.path)
        in
        let exits = exits_of entries written in
        let may_axiomatize =
          (not may_abort) && not (may_use_unconditionally env (Built_in Panic) callee.uses)
        in
        let result_term =
          match logic_symbol with
          | Some (fn_symbol, can_call_symbol, _, applied) ->
              if is_unspecified_ghost && Option.is_none sequence_at_element then
                Vc.emit_note vc (Withheld (fn_symbol, definition.path))
              else if may_axiomatize && Option.is_none sequence_at_element then (
                Vc.emit_note vc
                  (Register_contract
                     { definition; contract; function_symbol = fn_symbol; can_call_symbol });
                if uses_can_call then Vc.emit_assume vc (Logic.Apply (can_call_symbol, arg_terms)));
              applied
          | None -> Logic.Symbol (Symbols.fresh symbols "result" (Encoding.sort_of result_type))
        in
        if not is_unspecified_ghost then
          Vc.emit_assume vc (Encoding.make_in_range result_type result_term);
        let after_store =
          if is_unspecified_ghost || is_spec then after_store
          else (
            Vc.emit_assume vc (Validity_theory.make_valid_term env result_type result_term);
            Store.note_valid after_store result_type result_term)
        in
        let is_axiomatized =
          is_logic && contract.result_kind = `Returns && not (Types.equal result_type Types.unit)
        in
        let logic_applied =
          match logic_symbol with
          | Some (fn_symbol, _, false, applied) when Option.is_none sequence_at_element ->
              Some (fn_symbol, applied)
          | _ -> None
        in
        let defining_term =
          if (not is_unspecified_ghost) && ((not is_spec) || not is_axiomatized) then
            assume_contract_ensures vc runner definition contract ~is_spec ~spec_binders ~entries
              ~exits ~result:(Some result_term) ?logic_applied ~required ()
          else None
        in
        let returned =
          if is_axiomatized then result_term else Option.value defining_term ~default:result_term
        in
        let after_store = Places.finalize_write vc after_store pending_havoc in
        let after_store =
          spend_contract_call vc ctx after_store callee values ~origin ~definition ~contract
            ~entries ~exits ~changed:written ~result:result_term ~result_type:declared_result_type
            ~final:None ~is_recursive
        in
        (after_store, returned)

let apply vc (ctx : Places.context) ?(is_recursive = false) ?(arg_origins = []) (store : Store.t)
    ~origin ~result_type ~declared_result_type (callee : Callee.t) (values : Store.passed_arg list)
    =
  let runner = ctx.runner in
  let env = runner.env and symbols = runner.symbols in
  let is_spec = Option.is_some ctx.spec in
  let location = Env.locate env ctx.source origin in
  if (not ctx.is_ghost) && not is_spec then check_ruled_out_use vc env location callee;
  let store =
    match callee.target with
    | Intrinsic _ -> store
    | Definition _ | Function_value ->
        if is_spec || ctx.is_ghost then store
        else check_argument_invariants vc runner store ~location values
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
          else
            havoc_mut vc ctx store values
              ~list_modified:(Contracts.list_modified_parts env definition.path)
        in
        let store = Places.finalize_write vc store pending in
        let result =
          Logic.Symbol
            (Symbols.fresh symbols
               (if is_spec then "spec_call" else "result")
               (Encoding.sort_of result_type))
        in
        if not (is_spec && Callee.may_abort env definition) then
          Vc.emit_assume vc (Validity_theory.make_valid_term env result_type result);
        let store =
          match ctx.charges with
          | Some tracker when not ctx.is_ghost ->
              Charges.spend_call vc tracker store callee values Without_contract
          | _ -> store
        in
        (store, result)
  in
  match callee.target with
  | Definition ({ trait_method = Some trait_method; _ } as definition) -> (
      register_trait_laws vc definition;
      match
        find_compiler_given_result trait_method
          (List.map (fun (a : Store.passed_arg) -> a.term) values)
      with
      | Some term -> (store, term)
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
        Sequences.read_storage_element env ~source:ctx.source ~origin ~is_ghost:ctx.is_ghost
          storage.type_ storage.term index.term
      in
      Vc.emit_evaluated vc read_ev;
      let store =
        match (mode, storage.place) with
        | Language.Mode.Mut, Some storage_place ->
            Store.add_lend store
              {
                part_key;
                part_type;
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
          let entries = entries_of values in
          let required =
            eval_contract_requirements vc runner ~location ~callee_path:definition.path
              ~evaluating_requires:[] ~spec_binders:[]
              ~filter_capability:(fun _ -> false)
              definition contract entries
          in
          let store, pending_lend, written =
            havoc_mut vc ctx store values
              ~list_modified:(Contracts.list_modified_parts env definition.path)
          in
          let lent_term =
            Logic.Symbol (Symbols.fresh symbols "lent" (Encoding.sort_of part_type))
          in
          Vc.emit_assume vc (Validity_theory.make_valid_term env part_type lent_term);
          ignore
            (assume_contract_ensures vc runner definition contract ~is_spec:false ~spec_binders:[]
               ~entries ~exits:(exits_of entries written) ~result:(Some lent_term) ~required
               ~predicate:Spec.holds_where_lent ());
          let store = Places.finalize_write vc store pending_lend in
          let store =
            Store.add_lend store
              {
                part_key;
                part_type;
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
          ignore
            (assert_type_invariant ~deep:true vc runner store ~location ~moment:When_lend_ends
               lend.part_type final_val);
          let current = Places.read_place vc ctx store storage_place in
          let read_before =
            Sequences.read_element env ~source:ctx.source ~origin ~is_ghost:true storage_type
              current index
          in
          let write_ev =
            Sequences.write_element env symbols ~source:ctx.source ~origin storage_type current
              index final_val
          in
          Vc.emit_assumes vc write_ev.frame_assumptions;
          Vc.emit_assumes vc write_ev.commit_assumptions;
          Vc.emit_block vc
            (Potentials.assume_element_potential_change env symbols storage_type ~before:current
               ~after:write_ev.term ~replaced:read_before.term ~written:final_val);
          Places.write_place vc ctx store storage_place write_ev.term
      | Contract_call
          {
            origin;
            location;
            callee;
            definition;
            contract;
            passed_args;
            lent_term;
            part_type;
            declared_part_type;
            is_recursive;
          } ->
          ignore
            (assert_type_invariant ~deep:true vc runner store ~location ~moment:When_lend_ends
               part_type final_val);
          let entries = entries_of passed_args in
          let lender = List.filter (fun (a : Store.passed_arg) -> a.position = 0) passed_args in
          let store, pending_end, lender_written =
            havoc_mut vc ctx store lender
              ~list_modified:(Contracts.list_modified_parts env definition.path)
          in
          let exits = exits_of entries lender_written in
          ignore
            (assume_contract_ensures vc runner definition contract ~is_spec:false ~spec_binders:[]
               ~entries ~exits ~result:(Some lent_term) ~final_result:final_val
               ~required:(Logic.Boolean true) ~predicate:Spec.holds_at_lend_end ());
          let store = Places.finalize_write vc store pending_end in
          spend_contract_call vc ctx store callee passed_args ~origin ~definition ~contract ~entries
            ~exits ~changed:exits ~result:lent_term ~result_type:declared_part_type
            ~final:(Some final_val) ~is_recursive)

let finish_lends vc (ctx : Places.context) (store : Store.t) (lends : Store.active_lend list) =
  List.fold_left (finish_one_lend vc ctx) store lends
