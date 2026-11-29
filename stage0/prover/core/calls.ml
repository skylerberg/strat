let entries_of (values : Store.passed_arg list) =
  List.map (fun (arg : Store.passed_arg) -> (arg.position, arg.term)) values

let exits_of entries written =
  List.map
    (fun (pos, entry) -> (pos, Option.value (List.assoc_opt pos written) ~default:entry))
    entries

let assert_type_invariant ?(deep = false) (runner : Spec.runner) (store : Store.t) ~location ~moment
    ty term =
  if Store.is_known_valid store ty term then store
  else
    let goal, assumptions =
      Places.expand_validity store runner ~includes_ranges:false ~deep ty term
    in
    let valid_fact = if deep then [ Validity_theory.make_valid_term runner.env ty term ] else [] in
    (match goal with
    | Logic.Boolean true -> Store.assumes store valid_fact
    | goal ->
        Store.assumes store assumptions;
        Store.assert_ store
          (Vc.make_check ~assumed:valid_fact location
             (Invariant_may_fail { type_ = ty; moment })
             goal));
    if deep then Store.note_valid store ty term else store

let check_argument_invariants (runner : Spec.runner) store ~location
    (values : Store.passed_arg list) =
  List.fold_left
    (fun store (arg : Store.passed_arg) ->
      assert_type_invariant ~deep:true runner store ~location
        ~moment:(When_passed { at = location; callee = None })
        arg.type_ arg.term)
    store values

let havoc_term store env symbols ~label modified ty before =
  let fresh_part ~is_elements part_ty old_part =
    let next = Symbols.fresh symbols label (Encoding.sort_of part_ty) in
    (if is_elements then
       match (Sequences.model_of env part_ty old_part, Sequences.model_of env part_ty next) with
       | Some (elem, old_model), Some (_, new_model) ->
           Store.assume store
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

let havoc_mut (ctx : Places.context) (store : Store.t) (values : Store.passed_arg list)
    ~list_modified =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let store, pendings, written =
    List.fold_left
      (fun (store, pendings, written) (arg : Store.passed_arg) ->
        match (arg.mode, arg.place) with
        | Language.Mode.Mut, Some place ->
            let before =
              snd (Store.capture store (fun local -> Places.read_place ctx local place))
            in
            let next_term =
              havoc_term store env symbols ~label:"mut" (list_modified arg.position) arg.type_
                before
            in
            let store, pending = Places.write_place_staged ctx store place next_term in
            Store.assume store (Validity_theory.make_valid_term env arg.type_ next_term);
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

let assume_contract_ensures_with store (runner : Spec.runner) (definition : Callee.definition)
    (contract : Contracts.contract) ~in_axiom ~spec_binders ~entries ~exits ~result ?final_result
    ?logic_applied ?(predicate = fun _ -> true) () =
  let env = runner.env in
  let defining = ref None in
  List.iter
    (fun (clauses : Contracts.clauses) ->
      let sub = definition.substitution_of clauses in
      let spec_ctx =
        Spec.bind_clauses runner clauses ~substitution:sub ~entries ~exits ~result ?final_result
          ~binders:spec_binders ()
      in
      List.iter
        (fun (ensured : Mir.formula) ->
          if predicate ensured then
            match Conditions.decide env ~substitution:sub ensured.holds_when with
            | Elsewhere (Some undecided) -> Store.note store (Undecided undecided)
            | Elsewhere None -> ()
            | Always | In_run _ -> (
                try
                  let ev = runner.eval_spec ~in_axiom spec_ctx ensured in
                  Store.notes store ev.notes;
                  Store.assumes store ev.assumptions;
                  Store.assume store ev.term;
                  if Option.is_none !defining then
                    Option.iter
                      (fun (fn_sym, applied) ->
                        defining := find_defining_term fn_sym applied ev.term)
                      logic_applied
                with Env.Unsupported _ -> ()))
        clauses.ensures)
    (Contracts.list_clause_sets contract);
  !defining

let assume_contract_ensures store runner definition contract ~spec_binders ~entries ~exits ~result
    ?final_result ?logic_applied ?predicate () =
  assume_contract_ensures_with store runner definition contract ~in_axiom:false ~spec_binders
    ~entries ~exits ~result ?final_result ?logic_applied ?predicate ()

let eval_contract_requirements store (runner : Spec.runner) ~location ~callee_path
    ~evaluating_requires ~spec_binders ~filter_capability (definition : Callee.definition)
    (contract : Contracts.contract) entries =
  let bind clauses =
    let sub = definition.substitution_of clauses in
    ( sub,
      {
        (Spec.bind_clauses runner clauses ~substitution:sub ~entries ~exits:entries ~result:None
           ~binders:spec_binders ())
        with
        evaluating_requires;
      } )
  in
  let entry_clauses = Contracts.select_precondition_clauses contract in
  let entry_sub, req_ctx = bind entry_clauses in
  let callee_sub, callee_ctx = bind contract.callee_clauses in
  let reqs, cond_uses, notes =
    Spec.eval_requirements ~location ~callee_path ~entry_clauses ~entry_sub ~req_ctx
      ~callee_clauses:contract.callee_clauses ~callee_sub ~callee_ctx ~filter_capability
  in
  Store.notes store notes;
  let emit ({ evaluated; check } : Spec.requirement_result) =
    Store.notes store evaluated.notes;
    Store.assumes store evaluated.assumptions;
    Store.assert_ store check
  in
  List.iter emit reqs;
  List.iter emit cond_uses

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

let spend_contract_call (ctx : Places.context) store callee values ~origin ~definition ~contract
    ~entries ~changed ~result ~result_type ~final ~is_recursive =
  match ctx.charges with
  | Some tracker when not ctx.is_ghost ->
      let eval_clause clauses formula =
        let spec_ctx =
          Spec.bind_clauses ctx.runner clauses
            ~substitution:(definition.Callee.substitution_of clauses)
            ~entries ~exits:entries ~result:(Some result) ?final_result:final ()
        in
        let ev = Spec.eval spec_ctx formula in
        Store.notes store ev.notes;
        Store.assumes store ev.assumptions;
        ev.term
      in
      Call_charges.spend_call tracker store callee values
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

let register_trait_laws store (definition : Callee.definition) =
  Option.iter
    (fun ({ trait; self_type; _ } : Callee.trait_method) ->
      Store.note store (Register_laws { trait; for_type = self_type }))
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

let apply_contract (ctx : Places.context) ~is_recursive (store : Store.t) ~origin ~result_type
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
  Option.iter (fun elem -> Store.note store (Register_sequence_elements elem)) sequence_at_element;
  if is_spec && not is_logic then (
    let term = Symbols.fresh symbols "spec_call" (Encoding.sort_of result_type) in
    if not may_abort then Store.assume store (Validity_theory.make_valid_term env result_type term);
    (store, term))
  else
    let values =
      if is_spec then values
      else
        List.map
          (fun (arg : Store.passed_arg) ->
            if arg.mode = Language.Mode.Mut || Logic.mentions ctx.bound_vars arg.term then arg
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
      else List.map (fun (arg : Store.passed_arg) -> Encoding.sort_of arg.type_) values
    and arg_terms = List.map (fun (arg : Store.passed_arg) -> arg.term) values in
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
        Store.note store (Withheld (fn_symbol, definition.path));
        (store, applied)
    | Some (_, _, is_limited, applied)
      when is_spec && (is_limited || List.exists (Path.equal definition.path) evaluating_requires)
      ->
        Store.assume store (Encoding.make_in_range result_type applied);
        (store, applied)
    | _ ->
        let entries = entries_of values in
        let filter_capability = Capabilities.requires_conditional_check env ~is_spec callee.uses in
        eval_contract_requirements store runner ~location ~callee_path:definition.path
          ~evaluating_requires ~spec_binders ~filter_capability definition contract entries;
        let after_store, pending_havoc, written =
          if is_spec then (store, Places.empty_pending_write, [])
          else
            havoc_mut ctx store values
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
                Store.note after_store (Withheld (fn_symbol, definition.path))
              else if may_axiomatize && Option.is_none sequence_at_element then (
                Store.note after_store
                  (Register_contract
                     { definition; contract; function_symbol = fn_symbol; can_call_symbol });
                if uses_can_call then
                  Store.assume after_store (Logic.Apply (can_call_symbol, arg_terms)));
              applied
          | None -> Symbols.fresh symbols "result" (Encoding.sort_of result_type)
        in
        if not is_unspecified_ghost then
          Store.assume after_store (Encoding.make_in_range result_type result_term);
        let after_store =
          if is_unspecified_ghost || is_spec then after_store
          else (
            Store.assume after_store (Validity_theory.make_valid_term env result_type result_term);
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
        let unfold_constructor =
          is_spec && is_axiomatized
          && env.lookups.list_recursion_group definition.path <> []
          && (match ctx.spec with Some s -> not s.in_axiom | None -> false)
          && List.exists
               (function Logic.Apply (Logic.Symbol.Constructor _, _) -> true | _ -> false)
               arg_terms
        in
        let defining_term =
          if
            (not is_unspecified_ghost)
            && ((not is_spec) || (not is_axiomatized) || unfold_constructor)
          then
            assume_contract_ensures_with after_store runner definition contract
              ~in_axiom:unfold_constructor ~spec_binders ~entries ~exits ~result:(Some result_term)
              ?logic_applied ()
          else None
        in
        let returned =
          if is_axiomatized then result_term else Option.value defining_term ~default:result_term
        in
        let after_store = Places.finalize_write after_store pending_havoc in
        let after_store =
          spend_contract_call ctx after_store callee values ~origin ~definition ~contract ~entries
            ~changed:written ~result:result_term ~result_type:declared_result_type ~final:None
            ~is_recursive
        in
        (after_store, returned)

let apply (ctx : Places.context) ?(is_recursive = false) ?(arg_origins = []) (store : Store.t)
    ~origin ~result_type ~declared_result_type (callee : Callee.t) (values : Store.passed_arg list)
    =
  let runner = ctx.runner in
  let env = runner.env and symbols = runner.symbols in
  let is_spec = Option.is_some ctx.spec in
  let location = Env.locate env ctx.source origin in
  if (not ctx.is_ghost) && not is_spec then
    Option.iter (Store.assert_ store) (Capabilities.check_ruled_out_call env location callee);
  let store =
    match callee.target with
    | Intrinsic _ -> store
    | Definition _ | Function_value ->
        if is_spec || ctx.is_ghost then store
        else check_argument_invariants runner store ~location values
  in
  let apply_definition (definition : Callee.definition) =
    register_trait_laws store definition;
    match definition.contract with
    | Some contract ->
        apply_contract ctx ~is_recursive store ~origin ~result_type ~declared_result_type callee
          definition contract values
    | None ->
        let store, pending, _ =
          if is_spec then (store, Places.empty_pending_write, [])
          else
            havoc_mut ctx store values
              ~list_modified:(Contracts.list_modified_parts env definition.path)
        in
        let store = Places.finalize_write store pending in
        let result =
          Symbols.fresh symbols
            (if is_spec then "spec_call" else "result")
            (Encoding.sort_of result_type)
        in
        if not (is_spec && Callee.may_abort env definition) then
          Store.assume store (Validity_theory.make_valid_term env result_type result);
        let store =
          match ctx.charges with
          | Some tracker when not ctx.is_ghost ->
              Call_charges.spend_call tracker store callee values Without_contract
          | _ -> store
        in
        (store, result)
  in
  match callee.target with
  | Definition ({ trait_method = Some trait_method; _ } as definition) -> (
      register_trait_laws store definition;
      match
        find_compiler_given_result trait_method
          (List.map (fun (arg : Store.passed_arg) -> arg.term) values)
      with
      | Some term -> (store, term)
      | None -> apply_definition definition)
  | Definition definition -> apply_definition definition
  | Function_value -> Env.raise_unsupported location Unreadable_function_value
  | Intrinsic { operation = Runtime (Libc function_); _ } ->
      let store, pending, written =
        if is_spec then (store, Places.empty_pending_write, [])
        else havoc_mut ctx store values ~list_modified:(fun _ -> None)
      in
      let arg_terms = List.map (fun (arg : Store.passed_arg) -> arg.term) values in
      let changed_terms = List.map snd (exits_of (entries_of values) written) in
      let ev =
        Intrinsics.eval_libc_call env symbols ~source:ctx.source ~origin
          ~is_ghost:(is_spec || ctx.is_ghost) function_ result_type arg_terms ~changed:changed_terms
      in
      Store.emit_evaluated store ev;
      let store = Places.finalize_write store pending in
      let store =
        match ctx.charges with
        | Some tracker when not ctx.is_ghost ->
            Call_charges.spend_intrinsic tracker store (Runtime (Libc function_)) values
              ~changed:written ~result_type:declared_result_type ~result:ev.term
        | _ -> store
      in
      (store, ev.term)
  | Intrinsic { operation; type_arguments } ->
      let store, pending, written =
        if is_spec then (store, Places.empty_pending_write, [])
        else
          match operation with
          | Runtime _ -> havoc_mut ctx store values ~list_modified:(fun _ -> None)
          | Scalar _ | Buffer _ | Lend _ -> (store, Places.empty_pending_write, [])
      in
      let ev =
        Intrinsics.eval_call env symbols ~source:ctx.source ~is_spec ~origin ~result_type operation
          ~type_arguments
          ~arg_types:(List.map (fun (arg : Store.passed_arg) -> arg.type_) values)
          ~arg_origins
          ~arg_terms:(List.map (fun (arg : Store.passed_arg) -> arg.term) values)
      in
      Store.emit_evaluated store ev;
      let store = Places.finalize_write store pending in
      let store =
        match ctx.charges with
        | Some tracker when not ctx.is_ghost ->
            Call_charges.spend_intrinsic tracker store operation values ~changed:written
              ~result_type:declared_result_type ~result:ev.term
        | _ -> store
      in
      (store, ev.term)
