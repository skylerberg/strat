type write_stage = { setup : Vc.block; finalize : Store.t -> Vc.block * Store.t; store : Store.t }
type passed_place = { read : Store.t -> Logic.term; write : Store.t -> Logic.term -> write_stage }

type passed = {
  position : int;
  mode : Language.Mode.t;
  passed_place : passed_place option;
  type_ : Types.ty;
  declared_type : Types.ty;
  term : Logic.term;
}

let to_charge_passed (values : passed list) : Charges.passed list =
  List.map
    (fun (p : passed) ->
      {
        Charges.position = p.position;
        mode = p.mode;
        type_ = p.type_;
        declared_type = p.declared_type;
        term = p.term;
      })
    values

let havoc_mut (theory : Theory.t) (store : Store.t) (values : passed list) ~list_modified =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  let vc, finalizers, store, written =
    List.fold_left
      (fun (vc, finalizers, store, written) (passed : passed) ->
        match (passed.mode, passed.passed_place) with
        | Language.Mode.Mut, Some place ->
            let before = place.read store in
            let extra_assumes = ref [] in
            let fresh_part ~is_elements ty old_part =
              let sym = Symbols.fresh symbols "mut" (Encoding.sort_of ty) in
              let next = Logic.Symbol sym in
              (if is_elements then
                 match
                   (Sequences.model_of theory ty old_part, Sequences.model_of theory ty next)
                 with
                 | Some (element, old_model), Some (_, new_model) ->
                     extra_assumes :=
                       Logic.equal
                         (Sequences.make_length theory element new_model)
                         (Sequences.make_length theory element old_model)
                       :: !extra_assumes
                 | _ -> ());
              next
            in
            let next_term =
              match list_modified passed.position with
              | Some parts ->
                  List.fold_left
                    (fun current (part : Types.modified) ->
                      match
                        Encoding.replace_part env passed.type_ current part.field_path
                          (fun part_ty old_part ->
                            fresh_part ~is_elements:part.is_elements part_ty old_part)
                      with
                      | Some updated -> updated
                      | None -> fresh_part ~is_elements:part.is_elements passed.type_ current)
                    before parts
              | None -> fresh_part ~is_elements:false passed.type_ before
            in
            let stage = place.write store next_term in
            let valid = Theory.make_validity theory passed.type_ next_term in
            let store = Store.note_valid stage.store passed.type_ next_term in
            ( vc @ stage.setup @ Vc.assume valid @ Vc.assume_all !extra_assumes,
              stage.finalize :: finalizers,
              store,
              (passed.position, next_term) :: written )
        | _ -> (vc, finalizers, store, written))
      ([], [], store, []) values
  in
  let finalize_all end_store =
    List.fold_left
      (fun (acc_vc, acc_store) finalize ->
        let f_vc, next_store = finalize acc_store in
        (acc_vc @ f_vc, next_store))
      ([], end_store) (List.rev finalizers)
  in
  (vc, finalize_all, store, written)

let bind_clauses_context theory (clauses : Contracts.clauses) ~substitution ~entries ~exits ~result
    ?final_result () =
  Spec.bind_clauses theory clauses ~substitution ~entries ~exits ~result ?final_result ()

let apply_contract (theory : Theory.t) ?charges ?(is_recursive = false) ~source ~is_ghost
    (store : Store.t) ~origin ~result_type ~declared_result_type (callee : Callee.t)
    (definition : Callee.definition) (contract : Contracts.contract) (values : passed list) =
  let env = Theory.env theory in
  (match definition.trait_method with
  | Some { trait; self_type; _ } -> Theory.assume_laws_for_bound theory ~trait ~for_type:self_type
  | None -> ());
  let location = Env.locate env source origin in
  let symbols = Theory.symbols theory in
  let entries = List.map (fun passed -> (passed.position, passed.term)) values in
  let entry_clauses = Contracts.select_precondition_clauses contract in
  let entry_sub = definition.substitution_of entry_clauses in
  let req_ctx =
    bind_clauses_context theory entry_clauses ~substitution:entry_sub ~entries ~exits:entries
      ~result:None ()
  in
  let req_results, cond_use_results =
    Spec.eval_requirements theory ~location ~callee_path:definition.path ~entry_clauses ~entry_sub
      ~req_ctx ~filter_capability:(fun cap ->
        let base = Types.find_base cap in
        Types.may_use base callee.uses && not (Types.may_use base env.available))
  in
  let emit_req_results =
    List.concat_map (fun ({ evaluated; check } : Spec.requirement_result) ->
        Vc.of_evaluated evaluated @ Vc.assert_check check)
  in
  let req_vc = emit_req_results req_results in
  let req_terms =
    List.rev_map (fun ({ evaluated; _ } : Spec.requirement_result) -> evaluated.term) req_results
  in
  let cond_use_vc = emit_req_results cond_use_results in
  let required = Logic.conjunction (List.rev req_terms) in
  let may_abort = Callee.may_abort env definition in
  let is_unspecified_ghost = may_abort && is_ghost in
  let is_logic =
    contract.is_logic_function && Env.remove_panic callee.uses = Types.no_capabilities
  in
  let havoc_vc, finalize_havoc, after_store, written =
    havoc_mut theory store values ~list_modified:(Contracts.list_modified_parts env definition.path)
  in
  let exits =
    List.map
      (fun (position, entry) ->
        (position, Option.value (List.assoc_opt position written) ~default:entry))
      entries
  in
  let result_term, call_vc =
    if is_logic then (
      let sequence_at_element =
        match definition.trait_method with
        | Some { trait; name = "at"; self_type; _ } when Well_known.is Index trait.trait ->
            Encoding.find_sequence_type_element self_type
        | _ -> None
      in
      let fn_symbol =
        match sequence_at_element with
        | Some element ->
            Theory.ensure_sequence_axioms theory element;
            Logic.Symbol.Function
              {
                callee = Well_known.make_method_path Index_at;
                type_arguments = [ Types.Type element ];
              }
        | None ->
            Logic.Symbol.Function
              { callee = definition.path; type_arguments = definition.type_arguments }
      in
      let can_call_symbol =
        Logic.Symbol.Can_call
          { callee = definition.path; type_arguments = definition.type_arguments }
      in
      let arg_sorts = List.map (fun passed -> Encoding.sort_of passed.type_) values in
      let arg_terms = List.map (fun passed -> passed.term) values in
      Symbols.declare symbols (Logic.Function (fn_symbol, arg_sorts, Encoding.sort_of result_type));
      Symbols.declare symbols (Logic.Function (can_call_symbol, arg_sorts, Logic.Bool));
      let applied = Logic.Apply (fn_symbol, arg_terms) in
      if is_unspecified_ghost && Option.is_none sequence_at_element then begin
        Theory.note_withheld theory fn_symbol definition.path;
        (applied, [])
      end
      else if Option.is_some sequence_at_element then (applied, [])
      else begin
        Theory.ensure_contract_axiom theory definition contract fn_symbol can_call_symbol;
        let can_call = Logic.Apply (can_call_symbol, arg_terms) in
        (applied, Vc.assume can_call)
      end)
    else
      let sym = Symbols.fresh symbols "result" (Encoding.sort_of result_type) in
      (Logic.Symbol sym, [])
  in
  let result_valid_vc, after_store =
    let range_vc = Vc.assume (Encoding.make_in_range result_type result_term) in
    if is_unspecified_ghost then (range_vc, after_store)
    else
      let valid = Theory.make_validity theory ~includes_ranges:false result_type result_term in
      let after_store = Store.note_valid after_store result_type result_term in
      (range_vc @ Vc.assume valid, after_store)
  in
  let ensures_vc =
    if is_unspecified_ghost then []
    else
      let arg_terms = List.map (fun passed -> passed.term) values in
      List.concat_map
        (fun (clauses : Contracts.clauses) ->
          let sub = definition.substitution_of clauses in
          let ind_premise_opt =
            let law_ind =
              Theory.find_law_induction_premise theory clauses ~substitution:sub ~inputs:arg_terms
            in
            let rec_ind =
              if Env.is_in_recursion_group env definition.path then
                Theory.find_induction_premise theory ~callee:definition.path clauses
                  ~substitution:sub ~inputs:arg_terms
              else Some (Logic.Boolean true)
            in
            match (law_ind, rec_ind) with Some a, Some b -> Some (Logic.( &&& ) a b) | _ -> None
          in
          match ind_premise_opt with
          | None -> []
          | Some ind_premise ->
              let guard = Logic.( &&& ) required ind_premise in
              let ctx =
                bind_clauses_context theory clauses ~substitution:sub ~entries ~exits
                  ~result:(Some result_term) ()
              in
              List.concat_map
                (fun (ensured : Mir.formula) ->
                  match Conditions.decide env ~substitution:sub ensured.holds_when with
                  | Elsewhere (Some undecided) ->
                      Theory.note_undecided_condition theory undecided;
                      []
                  | Elsewhere None -> []
                  | Always | In_run _ -> (
                      try
                        let ev = Spec.eval ctx ensured in
                        Vc.assume_all (List.map (Logic.( ==> ) guard) ev.assumptions)
                        @ Vc.assume (Logic.( ==> ) guard ev.term)
                      with Env.Unsupported _ -> []))
                clauses.ensures)
        (Contracts.list_clause_sets contract)
  in
  let finalize_vc, after_store = finalize_havoc after_store in
  let cost_vc, after_store =
    match charges with
    | Some tracker when not is_ghost ->
        Charges.spend_contract_call tracker ~before:store ~after:after_store ~source ~origin callee
          definition contract (to_charge_passed values) ~changed:written ~result:result_term
          ~result_type:declared_result_type ~final:None ~is_recursive
          ~eval_clause:(fun clauses formula ->
            let sub = definition.substitution_of clauses in
            let ctx =
              bind_clauses_context theory clauses ~substitution:sub ~entries ~exits
                ~result:(Some result_term) ()
            in
            (Spec.eval ctx formula).term)
    | _ -> ([], after_store)
  in
  ( req_vc @ cond_use_vc @ havoc_vc @ call_vc @ result_valid_vc @ ensures_vc @ finalize_vc @ cost_vc,
    after_store,
    result_term )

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

let check_ruled_out_use (env : Env.t) location (callee : Callee.t) =
  match env.ruled_out with
  | Some { capability; condition }
    when (not (Types.may_use capability env.available))
         && may_use_unconditionally env capability callee.uses ->
      Vc.assert_check
        (Vc.make_check location
           (Uses_where_ruled_out { capability; call = { at = location; callee = None }; condition })
           (Logic.Boolean false))
  | Some _ | None -> []

let apply theory ?charges ?(is_recursive = false) ~source ~substitution:_ ~is_ghost store ~origin
    ~result_type ~declared_result_type (callee : Callee.t) (values : passed list) =
  let env = Theory.env theory in
  let location = Env.locate env source origin in
  let ruled_out_vc = if is_ghost then [] else check_ruled_out_use env location callee in
  let arg_valid_vc, store =
    match callee.target with
    | Intrinsic _ -> ([], store)
    | Definition _ | Function_value ->
        List.fold_left
          (fun (vc, store) (passed : passed) ->
            if
              (not (Theory.has_invariants theory passed.type_))
              || Store.is_known_valid store passed.type_ passed.term
            then (vc, store)
            else
              let goal, assumes =
                Theory.make_validity_with_assumptions theory passed.type_ passed.term
              in
              match goal with
              | Logic.Boolean true -> (vc, Store.note_valid store passed.type_ passed.term)
              | goal ->
                  ( vc @ Vc.assume_all assumes
                    @ Vc.assert_check
                        (Vc.make_check location
                           (Invariant_may_fail
                              {
                                type_ = passed.type_;
                                moment = When_passed { at = location; callee = None };
                              })
                           goal)
                    @ Vc.assume goal,
                    Store.note_valid store passed.type_ passed.term ))
          ([], store) values
  in
  let spend_no_contract store =
    match charges with
    | Some tracker when not is_ghost ->
        Charges.spend_call_without_contract tracker store callee (to_charge_passed values)
    | _ -> ([], store)
  in
  let spend_intrinsic_call store operation changed result =
    match charges with
    | Some tracker when not is_ghost ->
        Charges.spend_intrinsic tracker store operation (to_charge_passed values) ~changed
          ~result_type:declared_result_type ~result
    | _ -> ([], store)
  in
  let apply_definition (definition : Callee.definition) =
    match definition.contract with
    | Some contract ->
        apply_contract theory ?charges ~is_recursive ~source ~is_ghost store ~origin ~result_type
          ~declared_result_type callee definition contract values
    | None ->
        let havoc_vc, finalize_mut, store, _ =
          havoc_mut theory store values
            ~list_modified:(Contracts.list_modified_parts env definition.path)
        in
        let finalize_vc, store = finalize_mut store in
        let sym = Symbols.fresh (Theory.symbols theory) "result" (Encoding.sort_of result_type) in
        let result = Logic.Symbol sym in
        let valid = Theory.make_validity theory result_type result in
        let cost_vc, store = spend_no_contract store in
        (havoc_vc @ finalize_vc @ Vc.assume valid @ cost_vc, store, result)
  in
  let body_vc, store, result =
    match callee.target with
    | Definition ({ trait_method = Some trait_method; _ } as definition) -> (
        let operands = List.map (fun passed -> passed.term) values in
        match Eval.find_compiler_given_result theory trait_method operands with
        | Some given_term ->
            let cost_vc, store =
              match charges with
              | Some tracker when not is_ghost ->
                  Charges.spend_derived_equality tracker store callee (to_charge_passed values)
                    ~result_type:declared_result_type ~result:given_term
              | _ -> ([], store)
            in
            (cost_vc, store, given_term)
        | None -> apply_definition definition)
    | Definition definition -> apply_definition definition
    | Function_value -> Env.raise_unsupported location Unreadable_function_value
    | Intrinsic { operation; type_arguments } ->
        let evaluated =
          Eval.eval_intrinsic_call theory ~source ~is_spec:false ~origin ~result_type operation
            ~type_arguments
            ~arg_types:(List.map (fun passed -> passed.type_) values)
            ~arg_origins:[]
            ~arg_terms:(List.map (fun passed -> passed.term) values)
        in
        let cost_vc, store = spend_intrinsic_call store operation [] evaluated.term in
        (Vc.of_evaluated evaluated @ cost_vc, store, evaluated.term)
  in
  (ruled_out_vc @ arg_valid_vc @ body_vc, store, result)

let apply_lend theory ?charges ?(is_recursive = false) ~source ~substitution ~is_ghost store ~origin
    ~part_key ~part_type ~declared_part_type ~mode (callee : Callee.t) (values : passed list) =
  let env = Theory.env theory in
  let location = Env.locate env source origin in
  let symbols = Theory.symbols theory in
  match (callee.target, values) with
  | Intrinsic { operation = Lend Storage_at; _ }, [ storage; index ] ->
      let read_ev =
        Sequences.read_element theory ~source ~origin ~is_ghost storage.type_ storage.term
          index.term
      in
      let lent_term = read_ev.term in
      let store =
        if mode = Language.Mode.Mut then
          match storage.passed_place with
          | Some storage_place ->
              let finish end_store final_val =
                let valid_vc =
                  if
                    Theory.has_invariants theory part_type
                    && not (Store.is_known_valid end_store part_type final_val)
                  then
                    let goal, assumes =
                      Theory.make_validity_with_assumptions theory part_type final_val
                    in
                    match goal with
                    | Logic.Boolean true -> []
                    | goal ->
                        Vc.assume_all assumes
                        @ Vc.assert_check
                            (Vc.make_check location
                               (Invariant_may_fail { type_ = part_type; moment = When_lend_ends })
                               goal)
                  else []
                in
                let write_ev =
                  Sequences.write_element theory ~source ~origin storage.type_ storage.term
                    index.term final_val
                in
                let pot_vc =
                  Potentials.assume_element_potential_change theory storage.declared_type
                    ~before:storage.term ~after:write_ev.term ~replaced:lent_term ~written:final_val
                in
                let stage = storage_place.write end_store write_ev.term in
                let fin_vc, end_store = stage.finalize stage.store in
                ( valid_vc
                  @ Vc.assume_all write_ev.update_assumptions
                  @ Vc.assume write_ev.valid_assumption
                  @ pot_vc @ stage.setup @ fin_vc,
                  end_store )
              in
              Store.add_lend store { part_key; part_type; loan_id = None; finish }
          | None -> store
        else store
      in
      (Vc.assert_all read_ev.checks @ Vc.assume_all read_ev.assumptions, store, lent_term)
  | Definition definition, _ -> (
      match (mode, definition.contract) with
      | Language.Mode.Mut, Some contract ->
          let arg_valid_vc, store =
            List.fold_left
              (fun (vc, store) (passed : passed) ->
                if
                  (not (Theory.has_invariants theory passed.type_))
                  || Store.is_known_valid store passed.type_ passed.term
                then (vc, store)
                else
                  let goal, assumes =
                    Theory.make_validity_with_assumptions theory passed.type_ passed.term
                  in
                  match goal with
                  | Logic.Boolean true -> (vc, Store.note_valid store passed.type_ passed.term)
                  | goal ->
                      ( vc @ Vc.assume_all assumes
                        @ Vc.assert_check
                            (Vc.make_check location
                               (Invariant_may_fail
                                  {
                                    type_ = passed.type_;
                                    moment = When_passed { at = location; callee = None };
                                  })
                               goal)
                        @ Vc.assume goal,
                        Store.note_valid store passed.type_ passed.term ))
              ([], store) values
          in
          let entries = List.map (fun passed -> (passed.position, passed.term)) values in
          let entry_clauses = Contracts.select_precondition_clauses contract in
          let entry_sub = definition.substitution_of entry_clauses in
          let req_ctx =
            bind_clauses_context theory entry_clauses ~substitution:entry_sub ~entries
              ~exits:entries ~result:None ()
          in
          let req_results, _ =
            Spec.eval_requirements theory ~location ~callee_path:definition.path ~entry_clauses
              ~entry_sub ~req_ctx ~filter_capability:(fun _ -> false)
          in
          let req_vc =
            List.concat_map
              (fun ({ evaluated; check } : Spec.requirement_result) ->
                Vc.of_evaluated evaluated @ Vc.assert_check check)
              req_results
          in
          let req_terms =
            List.rev_map
              (fun ({ evaluated; _ } : Spec.requirement_result) -> evaluated.term)
              req_results
          in
          let required = Logic.conjunction req_terms in
          let at_lend_havoc_vc, finalize_at_lend, store, at_lend_written =
            havoc_mut theory store values
              ~list_modified:(Contracts.list_modified_parts env definition.path)
          in
          let at_lend_exits =
            List.map
              (fun (position, entry) ->
                (position, Option.value (List.assoc_opt position at_lend_written) ~default:entry))
              entries
          in
          let lent_term =
            Logic.Symbol (Symbols.fresh symbols "lent" (Encoding.sort_of part_type))
          in
          let lent_valid = Theory.make_validity theory part_type lent_term in
          let where_lent_vc =
            List.concat_map
              (fun (clauses : Contracts.clauses) ->
                let sub = definition.substitution_of clauses in
                let ctx =
                  bind_clauses_context theory clauses ~substitution:sub ~entries
                    ~exits:at_lend_exits ~result:(Some lent_term) ()
                in
                List.concat_map
                  (fun (ensured : Mir.formula) ->
                    if not (Spec.holds_where_lent ensured) then []
                    else
                      try
                        let ev = Spec.eval ctx ensured in
                        Vc.assume_all (List.map (Logic.( ==> ) required) ev.assumptions)
                        @ Vc.assume (Logic.( ==> ) required ev.term)
                      with Env.Unsupported _ -> [])
                  clauses.ensures)
              (Contracts.list_clause_sets contract)
          in
          let lender_values = List.filter (fun passed -> passed.position = 0) values in
          let finish end_store final_val =
            let valid_vc =
              if
                Theory.has_invariants theory part_type
                && not (Store.is_known_valid end_store part_type final_val)
              then
                let goal, assumes =
                  Theory.make_validity_with_assumptions theory part_type final_val
                in
                match goal with
                | Logic.Boolean true -> []
                | goal ->
                    Vc.assume_all assumes
                    @ Vc.assert_check
                        (Vc.make_check location
                           (Invariant_may_fail { type_ = part_type; moment = When_lend_ends })
                           goal)
              else []
            in
            let havoc_vc, finalize_end, end_store, lender_written =
              havoc_mut theory end_store lender_values
                ~list_modified:(Contracts.list_modified_parts env definition.path)
            in
            let exits =
              List.map
                (fun (position, at_lend_val) ->
                  ( position,
                    Option.value (List.assoc_opt position lender_written) ~default:at_lend_val ))
                at_lend_exits
            in
            let end_ensures_vc =
              List.concat_map
                (fun (clauses : Contracts.clauses) ->
                  let sub = definition.substitution_of clauses in
                  let ctx =
                    bind_clauses_context theory clauses ~substitution:sub ~entries ~exits
                      ~result:(Some lent_term) ~final_result:final_val ()
                  in
                  List.concat_map
                    (fun (ensured : Mir.formula) ->
                      if not (Spec.holds_at_lend_end ensured) then []
                      else
                        try
                          let ev = Spec.eval ctx ensured in
                          Vc.assume_all (List.map (Logic.( ==> ) required) ev.assumptions)
                          @ Vc.assume (Logic.( ==> ) required ev.term)
                        with Env.Unsupported _ -> [])
                    clauses.ensures)
                (Contracts.list_clause_sets contract)
            in
            let fin_end_vc, end_store = finalize_end end_store in
            let cost_vc, end_store =
              match charges with
              | Some tracker when not is_ghost ->
                  Charges.spend_contract_call tracker ~before:store ~after:end_store ~source ~origin
                    callee definition contract (to_charge_passed values) ~changed:exits
                    ~result:lent_term ~result_type:declared_part_type ~final:(Some final_val)
                    ~is_recursive ~eval_clause:(fun clauses formula ->
                      let sub = definition.substitution_of clauses in
                      let ctx =
                        bind_clauses_context theory clauses ~substitution:sub ~entries ~exits
                          ~result:(Some lent_term) ~final_result:final_val ()
                      in
                      (Spec.eval ctx formula).term)
              | _ -> ([], end_store)
            in
            (valid_vc @ havoc_vc @ end_ensures_vc @ fin_end_vc @ cost_vc, end_store)
          in
          let fin_lend_vc, store = finalize_at_lend store in
          let store = Store.add_lend store { part_key; part_type; loan_id = None; finish } in
          let store = Store.note_valid store part_type lent_term in
          ( arg_valid_vc @ req_vc @ at_lend_havoc_vc @ Vc.assume lent_valid @ where_lent_vc
            @ fin_lend_vc,
            store,
            lent_term )
      | _ ->
          apply theory ?charges ~is_recursive ~source ~substitution ~is_ghost store ~origin
            ~result_type:part_type ~declared_result_type:declared_part_type callee values)
  | _ ->
      apply theory ?charges ~is_recursive ~source ~substitution ~is_ghost store ~origin
        ~result_type:part_type ~declared_result_type:declared_part_type callee values
