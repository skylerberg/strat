let entries_of (values : State.passed_arg list) =
  List.map (fun (arg : State.passed_arg) -> (arg.position, arg.term)) values

let exits_of entries written =
  List.map
    (fun (pos, entry) -> (pos, Option.value (List.assoc_opt pos written) ~default:entry))
    entries

let assert_type_invariant ?(deep = false) (state : State.t) ~location ~moment ty term =
  if State.is_known_valid state ty term then state
  else
    let goal, assumptions = Places.expand_validity state ~includes_ranges:false ~deep ty term in
    let valid_fact = if deep then [ Validity_theory.make_valid_term state.env ty term ] else [] in
    (match goal with
    | Logic.Boolean true -> State.assumes state valid_fact
    | goal ->
        State.assumes state assumptions;
        State.assert_ state
          (Check.make ~assumed:valid_fact location (Invariant_may_fail { type_ = ty; moment }) goal));
    if deep then State.note_valid state ty term else state

let check_argument_invariants (state : State.t) ~location (values : State.passed_arg list) =
  List.fold_left
    (fun current (arg : State.passed_arg) ->
      assert_type_invariant ~deep:true current ~location
        ~moment:(When_passed { at = location; callee = None })
        arg.type_ arg.term)
    state values

let havoc_term (state : State.t) ~label modified ty before =
  let env = state.env and symbols = State.symbols state in
  let fresh_part ~is_elements part_ty old_part =
    let next = Symbols.fresh symbols label (Encoding.sort_of part_ty) in
    (if is_elements then
       match (Sequences.model_of env part_ty old_part, Sequences.model_of env part_ty next) with
       | Some (elem, old_model), Some (_, new_model) ->
           State.assume state
             (Logic.equal
                (Sequences.make_length elem new_model)
                (Sequences.make_length elem old_model))
       | _ -> ());
    next
  in
  match modified with
  | Some parts ->
      List.fold_left
        (fun current (part : Types.modified) ->
          Option.value
            (Encoding.replace_part env ty current part.field_path
               (fresh_part ~is_elements:part.is_elements))
            ~default:(fresh_part ~is_elements:part.is_elements ty current))
        before parts
  | None -> fresh_part ~is_elements:false ty before

let havoc_mut (state : State.t) (values : State.passed_arg list) ~list_modified =
  let env = state.env in
  let state, pendings, written =
    List.fold_left
      (fun (current, pendings, written) (arg : State.passed_arg) ->
        match (arg.mode, arg.place) with
        | Language.Mode.Mut, Some place ->
            let before = Places.read_place_pure current place in
            let next_term =
              havoc_term current ~label:"mut" (list_modified arg.position) arg.type_ before
            in
            let current, pending = Places.write_place_staged current place next_term in
            State.assume current (Validity_theory.make_valid_term env arg.type_ next_term);
            ( State.note_valid current arg.type_ next_term,
              pending :: pendings,
              (arg.position, next_term) :: written )
        | _ -> (current, pendings, written))
      (state, [], []) values
  in
  (state, Places.combine_pending_writes (List.rev pendings), written)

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

let assume_contract_ensures_with (state : State.t) (definition : Callee.definition)
    (contract : Contracts.contract) ~in_axiom ~spec_binders ~entries ~exits ~result ?final_result
    ?logic_applied ?(predicate = fun _ -> true) () =
  let env = state.env in
  let defining = ref None in
  List.iter
    (fun (clauses : Contracts.clauses) ->
      let sub = definition.substitution_of clauses in
      let clause_state =
        State.bind_clauses state clauses ~substitution:sub ~entries ~exits ~result ?final_result
          ~binders:spec_binders ()
      in
      List.iter
        (fun (ensured : Mir.formula) ->
          if predicate ensured then
            match Conditions.decide env ~substitution:sub ensured.holds_when with
            | Elsewhere (Some undecided) -> State.note state (Check.Undecided undecided)
            | Elsewhere None -> ()
            | Always | In_run _ -> (
                try
                  let term = State.eval_formula clause_state ~emit_checks:false ~in_axiom ensured in
                  State.assume state term;
                  if Option.is_none !defining then
                    Option.iter
                      (fun (fn_sym, applied) -> defining := find_defining_term fn_sym applied term)
                      logic_applied
                with Env.Unsupported _ -> ()))
        clauses.ensures)
    (Contracts.list_clause_sets contract);
  !defining

let assume_contract_ensures state definition contract ~spec_binders ~entries ~exits ~result
    ?final_result ?logic_applied ?predicate () =
  assume_contract_ensures_with state definition contract ~in_axiom:false ~spec_binders ~entries
    ~exits ~result ?final_result ?logic_applied ?predicate ()

let eval_contract_requirements (state : State.t) ~location ~callee_path ~evaluating_requires
    ~spec_binders ~filter_capability (definition : Callee.definition)
    (contract : Contracts.contract) entries =
  let env = state.env in
  let evaluating_requires = callee_path :: evaluating_requires in
  let bind clauses =
    let sub = definition.substitution_of clauses in
    ( sub,
      State.bind_clauses state clauses ~substitution:sub ~entries ~exits:entries ~result:None
        ~binders:spec_binders ~evaluating_requires () )
  in
  let entry_clauses = Contracts.select_precondition_clauses contract in
  let entry_sub, req_state = bind entry_clauses in
  let callee_sub, callee_state = bind contract.callee_clauses in
  let emit_one (clauses : Contracts.clauses) sub clause_state make_obligation
      (req : Mir.requirement) =
    match Conditions.decide env ~substitution:sub req.clause.holds_when with
    | Elsewhere (Some undecided) ->
        if undecided <> [] then State.note state (Check.Undecided undecided)
    | Elsewhere None -> ()
    | Always | In_run _ ->
        let term = State.eval_formula clause_state ~emit_checks:false req.clause in
        State.assert_ state
          (Check.make
             ~cited:(clauses.callee.key, req.clause.origin)
             ~holds_when:(Types.substitute_condition sub req.clause.holds_when)
             location (make_obligation req) term)
  in
  List.iter
    (emit_one entry_clauses entry_sub req_state (fun req ->
         Catalog.Prover.Precondition_may_fail
           {
             clause = Env.quote entry_clauses.callee req.clause.origin;
             call = { at = location; callee = Some callee_path };
           }))
    entry_clauses.requires;
  List.iter
    (fun (conditional : Mir.conditional_use) ->
      let capabilities =
        Types.list_capabilities
          (Types.substitute_capabilities callee_sub
             (Types.make_capability_set [ conditional.capability ]))
        |> List.filter filter_capability
      in
      match capabilities with
      | [] -> ()
      | capability :: _ ->
          List.iter
            (emit_one contract.callee_clauses callee_sub callee_state (fun req ->
                 Catalog.Prover.Precondition_may_use
                   {
                     capability = Types.find_base capability;
                     clause = Env.quote contract.callee_clauses.callee req.clause.origin;
                     call = { at = location; callee = Some callee_path };
                   }))
            conditional.unless)
    contract.callee_clauses.conditional_uses

let find_compiler_known_result (callee_trait : Callee.trait_method) operands =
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

let spend_contract_call (state : State.t) callee values ~origin ~definition ~contract ~entries
    ~changed ~result ~result_type ~final ~is_recursive =
  let eval_clause clauses formula =
    let clause_state =
      State.bind_clauses state clauses
        ~substitution:(definition.Callee.substitution_of clauses)
        ~entries ~exits:entries ~result:(Some result) ?final_result:final ()
    in
    State.eval_formula clause_state ~emit_checks:false formula
  in
  Charges.spend_call state callee values
    (Contract_call
       {
         source = state.source;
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

let register_trait_laws (state : State.t) (definition : Callee.definition) =
  Option.iter
    (fun ({ trait; self_type; _ } : Callee.trait_method) ->
      State.note state (Check.Register_laws { trait; for_type = self_type }))
    definition.trait_method

let declare_logic_call symbols (definition : Callee.definition) ~is_spec ~limiting ~uses_can_call
    ~sequence_at_element ~arg_sorts ~arg_terms ~result_type =
  let fn_symbol, is_limited =
    match sequence_at_element with
    | Some elem -> (Encoding.make_sequence_at_symbol elem, false)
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
        (sym, is_limited)
  in
  Symbols.declare symbols (Logic.Function (fn_symbol, arg_sorts, Encoding.sort_of result_type));
  let can_call_symbol =
    Logic.Symbol.Can_call { callee = definition.path; type_arguments = definition.type_arguments }
  in
  if uses_can_call && Option.is_none sequence_at_element then
    Symbols.declare symbols (Logic.Function (can_call_symbol, arg_sorts, Logic.Bool));
  (fn_symbol, can_call_symbol, is_limited, Logic.Apply (fn_symbol, arg_terms))

let apply_contract (state : State.t) ~is_recursive ~origin ~result_type ~declared_result_type
    (callee : Callee.t) (definition : Callee.definition) (contract : Contracts.contract)
    (values : State.passed_arg list) =
  let env = state.env and symbols = State.symbols state in
  let is_spec = State.is_spec state in
  let spec_binders, evaluating_requires, limiting =
    match state.spec with
    | Some spec -> (spec.binders, spec.evaluating_requires, spec.limiting)
    | None -> ([], [], [])
  in
  let location = Env.locate env state.source origin in
  let may_abort = Callee.may_abort env definition in
  let is_unspecified_ghost = may_abort && state.is_ghost in
  let is_logic =
    contract.is_logic_function && Env.remove_panic callee.uses = Types.no_capabilities
  in
  let sequence_at_element =
    match definition.trait_method with
    | Some { trait; name = "at"; self_type; _ } when Well_known.is Index trait.trait ->
        Encoding.find_sequence_type_element self_type
    | _ -> None
  in
  Option.iter
    (fun elem -> State.note state (Check.Register_sequence_elements elem))
    sequence_at_element;
  if is_spec && not is_logic then (
    let term = Symbols.fresh symbols "spec_call" (Encoding.sort_of result_type) in
    if not may_abort then State.assume state (Validity_theory.make_valid_term env result_type term);
    (state, term))
  else
    let values =
      if is_spec then values
      else
        List.map
          (fun (arg : State.passed_arg) ->
            if arg.mode = Language.Mode.Mut || Logic.mentions state.bound_vars arg.term then arg
            else { arg with term = name_term symbols arg.type_ arg.term })
          values
    in
    let arg_sorts =
      if is_spec && is_logic then
        List.map
          (fun (param : Mir.parameter) ->
            Encoding.sort_of
              (Encoding.substitute_type env
                 (definition.substitution_of contract.callee_clauses)
                 param.type_))
          contract.callee_clauses.parameters
      else List.map (fun (arg : State.passed_arg) -> Encoding.sort_of arg.type_) values
    and arg_terms = List.map (fun (arg : State.passed_arg) -> arg.term) values in
    let uses_can_call = is_logic && Contract_theory.needs_can_call env definition contract in
    let logic_symbol =
      if not is_logic then None
      else
        Some
          (declare_logic_call symbols definition ~is_spec ~limiting ~uses_can_call
             ~sequence_at_element ~arg_sorts ~arg_terms ~result_type)
    in
    match logic_symbol with
    | Some (fn_symbol, _, _, applied)
      when is_spec && may_abort && Option.is_none sequence_at_element ->
        State.note state (Check.Withheld (fn_symbol, definition.path));
        (state, applied)
    | Some (_, _, is_limited, applied)
      when is_spec && (is_limited || List.exists (Path.equal definition.path) evaluating_requires)
      ->
        State.assume state (Encoding.make_in_range result_type applied);
        (state, applied)
    | _ ->
        let entries = entries_of values in
        let filter_capability = Capabilities.requires_conditional_check env ~is_spec callee.uses in
        eval_contract_requirements state ~location ~callee_path:definition.path ~evaluating_requires
          ~spec_binders ~filter_capability definition contract entries;
        let after_state, pending_havoc, written =
          if is_spec then (state, Places.combine_pending_writes [], [])
          else
            havoc_mut state values
              ~list_modified:(Contracts.list_modified_parts env definition.path)
        in
        let exits = exits_of entries written in
        let may_axiomatize =
          (not may_abort)
          && not (Capabilities.may_use_unconditionally env (Built_in Panic) callee.uses)
        in
        let result_term =
          match logic_symbol with
          | Some (fn_symbol, can_call_symbol, _, applied) ->
              if is_unspecified_ghost && Option.is_none sequence_at_element then
                State.note after_state (Check.Withheld (fn_symbol, definition.path))
              else if may_axiomatize && Option.is_none sequence_at_element then (
                State.note after_state
                  (Check.Register_contract
                     { definition; contract; function_symbol = fn_symbol; can_call_symbol });
                if uses_can_call then
                  State.assume after_state (Logic.Apply (can_call_symbol, arg_terms)));
              applied
          | None -> Symbols.fresh symbols "result" (Encoding.sort_of result_type)
        in
        if not is_unspecified_ghost then
          State.assume after_state (Encoding.make_in_range result_type result_term);
        let after_state =
          if is_unspecified_ghost || is_spec then after_state
          else (
            State.assume after_state (Validity_theory.make_valid_term env result_type result_term);
            State.note_valid after_state result_type result_term)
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
        let unfold_constructor =
          is_spec && is_axiomatized
          && env.lookups.list_recursion_group definition.path <> []
          && (not (State.is_in_axiom state))
          && List.exists
               (function Logic.Apply (Logic.Symbol.Constructor _, _) -> true | _ -> false)
               arg_terms
        in
        let defining_term =
          if
            (not is_unspecified_ghost)
            && ((not is_spec) || (not is_axiomatized) || unfold_constructor)
          then
            assume_contract_ensures_with after_state definition contract
              ~in_axiom:unfold_constructor ~spec_binders ~entries ~exits ~result:(Some result_term)
              ?logic_applied ()
          else None
        in
        let returned =
          if is_axiomatized then result_term else Option.value defining_term ~default:result_term
        in
        let after_state = Places.finalize_write after_state pending_havoc in
        let after_state =
          spend_contract_call after_state callee values ~origin ~definition ~contract ~entries
            ~changed:written ~result:result_term ~result_type:declared_result_type ~final:None
            ~is_recursive
        in
        (after_state, returned)

let apply (state : State.t) ?(is_recursive = false) ?(arg_origins = []) ~origin ~result_type
    ~declared_result_type (callee : Callee.t) (values : State.passed_arg list) =
  let env = state.env and symbols = State.symbols state in
  let is_spec = State.is_spec state in
  let location = Env.locate env state.source origin in
  if (not state.is_ghost) && not is_spec then
    Option.iter (State.assert_ state) (Capabilities.check_ruled_out_call env location callee);
  let state =
    match callee.target with
    | Intrinsic _ -> state
    | Definition _ | Function_value ->
        if is_spec || state.is_ghost then state
        else check_argument_invariants state ~location values
  in
  let apply_definition (definition : Callee.definition) =
    register_trait_laws state definition;
    match definition.contract with
    | Some contract ->
        apply_contract state ~is_recursive ~origin ~result_type ~declared_result_type callee
          definition contract values
    | None ->
        let state, pending, _ =
          if is_spec then (state, Places.combine_pending_writes [], [])
          else
            havoc_mut state values
              ~list_modified:(Contracts.list_modified_parts env definition.path)
        in
        let state = Places.finalize_write state pending in
        let result =
          Symbols.fresh symbols
            (if is_spec then "spec_call" else "result")
            (Encoding.sort_of result_type)
        in
        if not (is_spec && Callee.may_abort env definition) then
          State.assume state (Validity_theory.make_valid_term env result_type result);
        let state = Charges.spend_call state callee values Without_contract in
        (state, result)
  in
  match callee.target with
  | Definition ({ trait_method = Some trait_method; _ } as definition) -> (
      register_trait_laws state definition;
      match
        find_compiler_known_result trait_method
          (List.map (fun (arg : State.passed_arg) -> arg.term) values)
      with
      | Some term -> (state, term)
      | None -> apply_definition definition)
  | Definition definition -> apply_definition definition
  | Function_value -> Env.raise_unsupported location Unreadable_function_value
  | Intrinsic { operation = Runtime (Libc function_); _ } ->
      let state, pending, written =
        if is_spec then (state, Places.combine_pending_writes [], [])
        else havoc_mut state values ~list_modified:(fun _ -> None)
      in
      let arg_terms = List.map (fun (arg : State.passed_arg) -> arg.term) values in
      let changed_terms = List.map snd (exits_of (entries_of values) written) in
      let ev =
        Intrinsics.eval_libc_call env symbols ~source:state.source ~origin
          ~is_ghost:(is_spec || state.is_ghost) function_ result_type arg_terms
          ~changed:changed_terms
      in
      State.emit_evaluated state ev;
      let state = Places.finalize_write state pending in
      let state =
        Charges.spend_intrinsic state (Runtime (Libc function_)) values ~changed:written
          ~result_type:declared_result_type ~result:ev.term
      in
      (state, ev.term)
  | Intrinsic { operation; type_arguments } ->
      let state, pending, written =
        if is_spec then (state, Places.combine_pending_writes [], [])
        else
          match operation with
          | Runtime _ -> havoc_mut state values ~list_modified:(fun _ -> None)
          | Scalar _ | Buffer _ | Lend _ -> (state, Places.combine_pending_writes [], [])
      in
      let ev =
        Intrinsics.eval_call env symbols ~source:state.source ~is_spec ~origin ~result_type
          operation ~type_arguments
          ~arg_types:(List.map (fun (arg : State.passed_arg) -> arg.type_) values)
          ~arg_origins
          ~arg_terms:(List.map (fun (arg : State.passed_arg) -> arg.term) values)
      in
      State.emit_evaluated state ev;
      let state = Places.finalize_write state pending in
      let state =
        Charges.spend_intrinsic state operation values ~changed:written
          ~result_type:declared_result_type ~result:ev.term
      in
      (state, ev.term)

let apply_lend (state : State.t) ?(is_recursive = false) ~origin ~part_key ~part_type
    ~declared_part_type ~mode (callee : Callee.t) (values : State.passed_arg list) =
  let env = state.env and symbols = State.symbols state in
  let location = Env.locate env state.source origin in
  match (callee.target, values) with
  | Intrinsic { operation = Lend Storage_at; _ }, [ storage; index ] ->
      let read_ev =
        Sequences.read_storage_element env ~source:state.source ~origin ~is_ghost:state.is_ghost
          storage.type_ storage.term index.term
      in
      State.emit_evaluated state read_ev;
      let state =
        match (mode, storage.place) with
        | Language.Mode.Mut, Some storage_place ->
            State.add_lend state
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
        | _ -> state
      in
      (state, read_ev.term)
  | Definition ({ contract = Some contract; _ } as definition), _ when mode = Language.Mode.Mut ->
      if not state.is_ghost then
        Option.iter (State.assert_ state) (Capabilities.check_ruled_out_call env location callee);
      register_trait_laws state definition;
      let state = check_argument_invariants state ~location values in
      let entries = entries_of values in
      eval_contract_requirements state ~location ~callee_path:definition.path
        ~evaluating_requires:[] ~spec_binders:[]
        ~filter_capability:(Capabilities.requires_conditional_check env ~is_spec:false callee.uses)
        definition contract entries;
      let state, pending_lend, written =
        havoc_mut state values ~list_modified:(Contracts.list_modified_parts env definition.path)
      in
      let lent_term = Symbols.fresh symbols "lent" (Encoding.sort_of part_type) in
      State.assume state (Validity_theory.make_valid_term env part_type lent_term);
      ignore
        (assume_contract_ensures state definition contract ~spec_binders:[] ~entries
           ~exits:(exits_of entries written) ~result:(Some lent_term)
           ~predicate:State.holds_where_lent ());
      let state = Places.finalize_write state pending_lend in
      let state =
        State.add_lend state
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
      (State.note_valid state part_type lent_term, lent_term)
  | _ ->
      apply state ~is_recursive ~origin ~result_type:part_type
        ~declared_result_type:declared_part_type callee values

let finish_one_lend (state : State.t) (lend : State.active_lend) =
  let env = state.env and symbols = State.symbols state in
  match Locals.find_opt lend.part_key state.locals with
  | None -> state
  | Some final_val -> (
      ignore
        (assert_type_invariant ~deep:true state
           ~location:
             (match lend.target with
             | Storage_element { location; _ } | Contract_call { location; _ } -> location)
           ~moment:When_lend_ends lend.part_type final_val);
      match lend.target with
      | Storage_element { storage_place; storage_type; index; origin; _ } ->
          let current = Places.read_place state storage_place in
          let read_before =
            Sequences.read_element env ~source:state.source ~origin ~is_ghost:true
              ~assume_valid:(not (State.is_spec state))
              storage_type current index
          in
          let write_ev =
            Sequences.write_element env symbols ~source:state.source ~origin storage_type current
              index final_val
          in
          State.assumes state write_ev.frame_assumptions;
          State.assumes state write_ev.commit_assumptions;
          if List.exists (fun ((counter : Costs.counter), _) -> counter.amortized) state.costs.spent
          then
            State.assumes state
              (Potentials.assume_element_potential_change env symbols storage_type ~before:current
                 ~after:write_ev.term ~replaced:read_before.term ~written:final_val);
          Places.write_place state storage_place write_ev.term
      | Contract_call
          {
            origin;
            callee;
            definition;
            contract;
            passed_args;
            lent_term;
            declared_part_type;
            is_recursive;
            _;
          } ->
          let entries = entries_of passed_args in
          let lender = List.filter (fun (arg : State.passed_arg) -> arg.position = 0) passed_args in
          let state, pending_end, lender_written =
            havoc_mut state lender
              ~list_modified:(Contracts.list_modified_parts env definition.path)
          in
          let exits = exits_of entries lender_written in
          ignore
            (assume_contract_ensures state definition contract ~spec_binders:[] ~entries ~exits
               ~result:(Some lent_term) ~final_result:final_val ~predicate:State.holds_at_lend_end
               ());
          let state = Places.finalize_write state pending_end in
          spend_contract_call state callee passed_args ~origin ~definition ~contract ~entries
            ~changed:exits ~result:lent_term ~result_type:declared_part_type ~final:(Some final_val)
            ~is_recursive)

let finish_lends (state : State.t) (lends : State.active_lend list) =
  List.fold_left finish_one_lend state lends

let lower_dead_locals (state : State.t) (locals : Mir.local list) =
  let env = state.env in
  let state =
    if state.is_ghost then state
    else
      List.fold_left
        (fun current local ->
          if State.is_changed current local then
            let info = state.infos.(local) in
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
            match (moment, Locals.find_opt (Locals.make_key state.infos local) current.locals) with
            | Some moment, Some term ->
                let ty = Encoding.substitute_type env state.substitution info.type_ in
                assert_type_invariant ~deep:true current
                  ~location:(Env.locate env state.source info.origin)
                  ~moment ty term
            | _ -> current
          else current)
        state locals
  in
  let keys = List.map (Locals.make_key state.infos) locals in
  let popped, state = State.pop_lends_for_locals state keys in
  let state = finish_lends state popped in
  State.remove_locals state keys

let rec eval_yielded (state : State.t) (yielded : Mir.yielded) =
  let env = state.env in
  match yielded with
  | Part operand -> Places.read_operand state operand
  | Built { variant; fields; type_ } -> (
      let ty = Encoding.substitute_type env state.substitution type_ in
      let field_terms = List.map (fun (name, sub) -> (name, eval_yielded state sub)) fields in
      match Encoding.find_constructors env ty with
      | Some shape ->
          let shaped = Option.value (List.assoc_opt variant shape) ~default:[] in
          let args =
            List.map
              (fun (name, _) ->
                match List.assoc_opt name field_terms with
                | Some term -> term
                | None ->
                    Env.raise_bug "a yielded construction of %s without field %s" (Types.show ty)
                      name)
              shaped
          in
          Logic.Apply (Encoding.make_constructor_symbol ty variant, args)
      | None -> Symbols.fresh (State.symbols state) "yielded" (Encoding.sort_of ty))

let write_yielded (state : State.t) (yielded : Mir.yielded) (final_val : Logic.term) =
  let ghost_state = { state with is_ghost = true } in
  let rec write acc value = function
    | Mir.Part (Use { place; _ } | Borrow { place; _ } | Take { place; _ }) ->
        Places.write_place acc place value
    | Mir.Part (Immediate _) -> acc
    | Mir.Built { variant; fields; type_ } ->
        let ty = Encoding.substitute_type state.env state.substitution type_ in
        List.fold_left
          (fun acc (name, sub) ->
            write acc (Encoding.select_field state.env ty variant name value) sub)
          acc fields
  in
  let after = write ghost_state final_val yielded in
  { after with is_ghost = state.is_ghost }
