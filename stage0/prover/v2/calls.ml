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

let assert_type_invariant ?(includes_ranges = false) ?(assume_valid = false) (theory : Theory.t)
    (store : Store.t) ~location ~moment ty term =
  if (not (Theory.has_invariants theory ty)) || Store.is_known_valid store ty term then ([], store)
  else
    let goal, assumes = Theory.make_validity_with_assumptions theory ~includes_ranges ty term in
    match goal with
    | Logic.Boolean true -> ([], Store.note_valid store ty term)
    | goal ->
        let assumed = if assume_valid then Vc.assume goal else [] in
        ( Vc.assume_all assumes
          @ Vc.assert_check
              (Vc.make_check location (Invariant_may_fail { type_ = ty; moment }) goal)
          @ assumed,
          Store.note_valid store ty term )

let check_argument_invariants theory store ~location (values : passed list) =
  List.fold_left
    (fun (vc, store) (passed : passed) ->
      let check_vc, store =
        assert_type_invariant ~includes_ranges:true ~assume_valid:true theory store ~location
          ~moment:(When_passed { at = location; callee = None })
          passed.type_ passed.term
      in
      (vc @ check_vc, store))
    ([], store) values

let assume_contract_ensures theory (definition : Callee.definition) (contract : Contracts.contract)
    ~entries ~exits ~result ?final_result ~required ?(predicate = fun _ -> true) () =
  List.concat_map
    (fun (clauses : Contracts.clauses) ->
      let sub = definition.substitution_of clauses in
      let ctx =
        Spec.bind_clauses theory clauses ~substitution:sub ~entries ~exits ~result ?final_result ()
      in
      List.concat_map
        (fun (ensured : Mir.formula) ->
          if not (predicate ensured) then []
          else
            try
              let ev = Spec.eval ctx ensured in
              Vc.assume_all (List.map (Logic.( ==> ) required) ev.assumptions)
              @ Vc.assume (Logic.( ==> ) required ev.term)
            with Env.Unsupported _ -> [])
        clauses.ensures)
    (Contracts.list_clause_sets contract)

let apply_contract (theory : Theory.t) ?charges ?(is_recursive = false) ?(is_spec = false)
    ?(spec_binders = []) ?(evaluating_requires = []) ~source ~is_ghost (store : Store.t) ~origin
    ~result_type ~declared_result_type (callee : Callee.t) (definition : Callee.definition)
    (contract : Contracts.contract) (values : passed list) =
  let env = Theory.env theory in
  (match definition.trait_method with
  | Some { trait; self_type; _ } -> Theory.assume_laws_for_bound theory ~trait ~for_type:self_type
  | None -> ());
  let location = Env.locate env source origin in
  let symbols = Theory.symbols theory in
  let may_abort = Callee.may_abort env definition in
  let is_unspecified_ghost = may_abort && is_ghost in
  let is_logic =
    contract.is_logic_function && Env.remove_panic callee.uses = Types.no_capabilities
  in
  let sequence_at_element =
    match definition.trait_method with
    | Some { trait; name = "at"; self_type; _ } when Well_known.is Index trait.trait ->
        Encoding.find_sequence_type_element self_type
    | _ -> None
  in
  let arg_sorts =
    if is_spec && is_logic then
      List.map
        (fun (parameter : Mir.parameter) ->
          let sub = definition.substitution_of contract.callee_clauses in
          Encoding.sort_of (Encoding.substitute_type env sub parameter.type_))
        contract.callee_clauses.parameters
    else List.map (fun passed -> Encoding.sort_of passed.type_) values
  in
  let arg_terms = List.map (fun passed -> passed.term) values in
  if is_spec && not is_logic then
    let term = Logic.Symbol (Symbols.fresh symbols "spec_call" (Encoding.sort_of result_type)) in
    let valid_vc =
      if may_abort then [] else Vc.assume (Theory.make_validity theory result_type term)
    in
    (valid_vc, store, term)
  else
    let logic_symbol =
      if not is_logic then None
      else
        let fn_symbol, is_limited =
          match sequence_at_element with
          | Some element ->
              Theory.ensure_sequence_axioms theory element;
              let sym =
                Logic.Symbol.Function
                  {
                    callee = Well_known.make_method_path Index_at;
                    type_arguments = [ Types.Type element ];
                  }
              in
              Symbols.declare symbols
                (Logic.Function (sym, arg_sorts, Encoding.sort_of result_type));
              (sym, false)
          | None when is_spec ->
              Theory.apply_function_or_limited theory ~callee:definition.path
                ~type_arguments:definition.type_arguments ~sorts:arg_sorts ~result_type
          | None ->
              let sym =
                Logic.Symbol.Function
                  { callee = definition.path; type_arguments = definition.type_arguments }
              in
              Symbols.declare symbols
                (Logic.Function (sym, arg_sorts, Encoding.sort_of result_type));
              (sym, false)
        in
        let can_call_symbol =
          Logic.Symbol.Can_call
            { callee = definition.path; type_arguments = definition.type_arguments }
        in
        Symbols.declare symbols (Logic.Function (can_call_symbol, arg_sorts, Logic.Bool));
        Some (fn_symbol, can_call_symbol, is_limited, Logic.Apply (fn_symbol, arg_terms))
    in
    match logic_symbol with
    | Some (fn_symbol, _, _, applied)
      when is_spec && may_abort && Option.is_none sequence_at_element ->
        Theory.note_withheld theory fn_symbol definition.path;
        ([], store, applied)
    | Some (_, _, true, applied) when is_spec ->
        (Vc.assume (Encoding.make_in_range result_type applied), store, applied)
    | Some (_, _, _, applied)
      when is_spec && List.exists (Path.equal definition.path) evaluating_requires ->
        (Vc.assume (Encoding.make_in_range result_type applied), store, applied)
    | _ ->
        let entries = List.map (fun passed -> (passed.position, passed.term)) values in
        let entry_clauses = Contracts.select_precondition_clauses contract in
        let entry_sub = definition.substitution_of entry_clauses in
        let req_ctx =
          {
            (Spec.bind_clauses theory entry_clauses ~substitution:entry_sub ~entries ~exits:entries
               ~result:None ~binders:spec_binders ())
            with
            evaluating_requires;
          }
        in
        let filter_capability =
          if is_spec then fun _ -> true
          else fun cap ->
            let base = Types.find_base cap in
            Types.may_use base callee.uses && not (Types.may_use base env.available)
        in
        let req_results, cond_use_results =
          Spec.eval_requirements theory ~location ~callee_path:definition.path ~entry_clauses
            ~entry_sub ~req_ctx ~filter_capability
        in
        let emit_req_results =
          List.concat_map (fun ({ evaluated; check } : Spec.requirement_result) ->
              Vc.of_evaluated evaluated @ Vc.assert_check check)
        in
        let req_vc = emit_req_results req_results in
        let req_terms =
          List.rev_map
            (fun ({ evaluated; _ } : Spec.requirement_result) -> evaluated.term)
            req_results
        in
        let cond_use_vc = emit_req_results cond_use_results in
        let required = Logic.conjunction (List.rev req_terms) in
        let havoc_vc, finalize_havoc, after_store, written =
          if is_spec then ([], (fun s -> ([], s)), store, [])
          else
            havoc_mut theory store values
              ~list_modified:(Contracts.list_modified_parts env definition.path)
        in
        let exits =
          List.map
            (fun (position, entry) ->
              (position, Option.value (List.assoc_opt position written) ~default:entry))
            entries
        in
        let result_term, call_vc =
          match logic_symbol with
          | Some (fn_symbol, can_call_symbol, _, applied) ->
              if is_unspecified_ghost && Option.is_none sequence_at_element then begin
                Theory.note_withheld theory fn_symbol definition.path;
                (applied, [])
              end
              else if Option.is_some sequence_at_element then (applied, [])
              else begin
                Theory.ensure_contract_axiom theory definition contract fn_symbol can_call_symbol;
                (applied, Vc.assume (Logic.Apply (can_call_symbol, arg_terms)))
              end
          | None ->
              let sym = Symbols.fresh symbols "result" (Encoding.sort_of result_type) in
              (Logic.Symbol sym, [])
        in
        let result_valid_vc, after_store =
          let range_vc = Vc.assume (Encoding.make_in_range result_type result_term) in
          if is_unspecified_ghost || is_spec then (range_vc, after_store)
          else
            let valid =
              Theory.make_validity theory ~includes_ranges:false result_type result_term
            in
            let after_store = Store.note_valid after_store result_type result_term in
            (range_vc @ Vc.assume valid, after_store)
        in
        let ensures_vc =
          if is_unspecified_ghost || (is_spec && not (Types.equal result_type Types.unit)) then []
          else
            List.concat_map
              (fun (clauses : Contracts.clauses) ->
                let sub = definition.substitution_of clauses in
                let ind_premise_opt =
                  if is_spec then Some (Logic.Boolean true)
                  else
                    let law_ind =
                      Theory.find_law_induction_premise theory clauses ~substitution:sub
                        ~inputs:arg_terms
                    in
                    let rec_ind =
                      if Env.is_in_recursion_group env definition.path then
                        Theory.find_induction_premise theory ~callee:definition.path clauses
                          ~substitution:sub ~inputs:arg_terms
                      else Some (Logic.Boolean true)
                    in
                    match (law_ind, rec_ind) with
                    | Some a, Some b -> Some (Logic.( &&& ) a b)
                    | _ -> None
                in
                match ind_premise_opt with
                | None -> []
                | Some ind_premise ->
                    let guard =
                      if is_spec then Logic.Boolean true else Logic.( &&& ) required ind_premise
                    in
                    let ctx =
                      Spec.bind_clauses theory clauses ~substitution:sub ~entries ~exits
                        ~result:(Some result_term) ~binders:spec_binders ()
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
              Charges.spend_contract_call tracker ~before:store ~after:after_store ~source ~origin
                callee definition contract (to_charge_passed values) ~changed:written
                ~result:result_term ~result_type:declared_result_type ~final:None ~is_recursive
                ~eval_clause:(fun clauses formula ->
                  let sub = definition.substitution_of clauses in
                  let ctx =
                    Spec.bind_clauses theory clauses ~substitution:sub ~entries ~exits
                      ~result:(Some result_term) ()
                  in
                  (Spec.eval ctx formula).term)
          | _ -> ([], after_store)
        in
        ( req_vc @ cond_use_vc @ havoc_vc @ call_vc @ result_valid_vc @ ensures_vc @ finalize_vc
          @ cost_vc,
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

let find_compiler_given_result theory (callee_trait : Callee.trait_method) operands =
  let env = Theory.env theory in
  let method_ =
    Well_known.find_method
      (Path.Method
         {
           owner = callee_trait.trait.trait;
           name = callee_trait.name;
           receiver = callee_trait.receiver;
         })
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
      (Impl { impl = Derived _; _ } | Derived_for_view { viewed = Derived _; _ }),
      [ left; right ] ) ->
      Some (Theory.make_equality theory callee_trait.self_type left right)
  | _ -> None

let eval_intrinsic_call theory ~source ~is_spec ~origin ~result_type
    (operation : Intrinsic.operation) ~type_arguments ~arg_types ~arg_origins ~arg_terms :
    Vc.evaluated =
  let env = Theory.env theory in
  let location = Env.locate env source origin in
  match operation with
  | Scalar scalar ->
      let types =
        match List.filter_map (function Types.Type ty -> Some ty | _ -> None) type_arguments with
        | [] -> ( match arg_types with [] -> [ result_type ] | operand_types -> operand_types)
        | types -> types
      in
      Operations.eval_primitive ~is_spec theory ~source ~origin scalar types arg_terms
        ~arguments:arg_origins ~fallback:(fun () ->
          let prefix = if is_spec then "spec_op" else "result" in
          Logic.Symbol (Symbols.fresh (Theory.symbols theory) prefix (Encoding.sort_of result_type)))
  | Buffer buffer ->
      Sequences.eval_buffer_intrinsic theory ~source ~origin buffer type_arguments result_type
        arg_terms
  | Runtime runtime ->
      Sequences.eval_runtime_intrinsic theory ~source ~origin runtime result_type arg_terms
  | Lend Storage_at -> (
      match (arg_types, arg_terms) with
      | [ storage_ty; _ ], [ storage; index ] ->
          Sequences.read_element theory ~source ~origin ~is_ghost:is_spec storage_ty storage index
      | _ ->
          Env.raise_unsupported location
            (Intrinsic_at_parameter { operation; parameter = result_type }))

let apply theory ?charges ?(is_recursive = false) ?(is_spec = false) ?(spec_binders = [])
    ?(evaluating_requires = []) ?(arg_origins = []) ~source ~substitution:_ ~is_ghost store ~origin
    ~result_type ~declared_result_type (callee : Callee.t) (values : passed list) =
  let env = Theory.env theory in
  let location = Env.locate env source origin in
  let ruled_out_vc = if is_ghost || is_spec then [] else check_ruled_out_use env location callee in
  let arg_valid_vc, store =
    match callee.target with
    | Intrinsic _ -> ([], store)
    | Definition _ | Function_value ->
        if is_spec then ([], store) else check_argument_invariants theory store ~location values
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
        apply_contract theory ?charges ~is_recursive ~is_spec ~spec_binders ~evaluating_requires
          ~source ~is_ghost store ~origin ~result_type ~declared_result_type callee definition
          contract values
    | None ->
        let havoc_vc, finalize_mut, store, _ =
          if is_spec then ([], (fun s -> ([], s)), store, [])
          else
            havoc_mut theory store values
              ~list_modified:(Contracts.list_modified_parts env definition.path)
        in
        let finalize_vc, store = finalize_mut store in
        let sym =
          Symbols.fresh (Theory.symbols theory)
            (if is_spec then "spec_call" else "result")
            (Encoding.sort_of result_type)
        in
        let result = Logic.Symbol sym in
        let valid_vc =
          if is_spec && Callee.may_abort env definition then []
          else Vc.assume (Theory.make_validity theory result_type result)
        in
        let cost_vc, store = spend_no_contract store in
        (havoc_vc @ finalize_vc @ valid_vc @ cost_vc, store, result)
  in
  let body_vc, store, result =
    match callee.target with
    | Definition ({ trait_method = Some trait_method; _ } as definition) -> (
        let operands = List.map (fun passed -> passed.term) values in
        match find_compiler_given_result theory trait_method operands with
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
          eval_intrinsic_call theory ~source ~is_spec ~origin ~result_type operation ~type_arguments
            ~arg_types:(List.map (fun passed -> passed.type_) values)
            ~arg_origins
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
                let valid_vc, _ =
                  assert_type_invariant ~includes_ranges:true theory end_store ~location
                    ~moment:When_lend_ends part_type final_val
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
      (Vc.of_evaluated read_ev, store, lent_term)
  | Definition definition, _ -> (
      match (mode, definition.contract) with
      | Language.Mode.Mut, Some contract ->
          let arg_valid_vc, store = check_argument_invariants theory store ~location values in
          let entries = List.map (fun passed -> (passed.position, passed.term)) values in
          let entry_clauses = Contracts.select_precondition_clauses contract in
          let entry_sub = definition.substitution_of entry_clauses in
          let req_ctx =
            Spec.bind_clauses theory entry_clauses ~substitution:entry_sub ~entries ~exits:entries
              ~result:None ()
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
          let required =
            Logic.conjunction
              (List.rev_map
                 (fun ({ evaluated; _ } : Spec.requirement_result) -> evaluated.term)
                 req_results)
          in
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
            assume_contract_ensures theory definition contract ~entries ~exits:at_lend_exits
              ~result:(Some lent_term) ~required ~predicate:Spec.holds_where_lent ()
          in
          let lender_values = List.filter (fun passed -> passed.position = 0) values in
          let finish end_store final_val =
            let valid_vc, _ =
              assert_type_invariant ~includes_ranges:true theory end_store ~location
                ~moment:When_lend_ends part_type final_val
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
              assume_contract_ensures theory definition contract ~entries ~exits
                ~result:(Some lent_term) ~final_result:final_val ~required
                ~predicate:Spec.holds_at_lend_end ()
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
                        Spec.bind_clauses theory clauses ~substitution:sub ~entries ~exits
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
