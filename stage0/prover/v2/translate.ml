let merge_outcomes (outcomes : Obligation.outcome list) : Obligation.outcome =
  {
    obligations =
      List.concat_map (fun (outcome : Obligation.outcome) -> outcome.obligations) outcomes;
    holes =
      List.sort_uniq compare
        (List.concat_map (fun (outcome : Obligation.outcome) -> outcome.holes) outcomes);
    evaluated_constants =
      List.concat_map (fun (outcome : Obligation.outcome) -> outcome.evaluated_constants) outcomes;
  }

let bind_parameters (theory : Theory.t) substitution (parameters : Mir.parameter list)
    ~is_update_step =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  let vc, store =
    List.fold_left
      (fun (vc, store) (parameter : Mir.parameter) ->
        let ty = Encoding.substitute_type env substitution parameter.type_ in
        match parameter.local with
        | Self ->
            let sym = Symbols.fresh symbols "self" (Encoding.sort_of ty) in
            let term = Logic.Symbol sym in
            let valid =
              Theory.make_validity theory ~includes_invariants:(not is_update_step) ty term
            in
            let store = Store.bind_self store ty term in
            let store = if is_update_step then store else Store.note_valid store ty term in
            (vc @ Vc.assume (Encoding.make_in_range ty term) @ Vc.assume valid, store)
        | local ->
            let name = Env.read_parameter_name parameter in
            let sym = Symbols.fresh symbols ("parameter." ^ name) (Encoding.sort_of ty) in
            let term = Logic.Symbol sym in
            let valid = Theory.make_validity theory ty term in
            let store = Store.bind store (Locals.Core_local local) ty term in
            let store = Store.note_valid store ty term in
            (vc @ Vc.assume (Encoding.make_in_range ty term) @ Vc.assume valid, store))
      ([], Store.empty) parameters
  in
  (vc, Store.snapshot_old store)

let read_parameter_value (store : Store.t) (parameter : Mir.parameter) =
  match parameter.local with
  | Self -> store.self
  | local -> Locals.find_opt (Locals.Core_local local) store.locals

let make_clause_context theory (clauses : Contracts.clauses) ~substitution
    ~(entry_parameters : Mir.parameter list) ~(entry_store : Store.t) ~(exit_store : Store.t)
    ~result =
  let env = Theory.env theory in
  let list_values store =
    let raw = List.filter_map (read_parameter_value store) entry_parameters in
    match (entry_parameters, raw) with
    | { local = Self; _ } :: _, _ :: rest
      when not
             (List.exists
                (fun (parameter : Mir.parameter) -> parameter.local = Self)
                clauses.parameters) ->
        rest
    | _ -> raw
  in
  let entry_vals = list_values entry_store in
  let exit_vals = list_values exit_store in
  let self = ref None and old_self = ref None and self_type = ref None in
  let locals, old_locals, types =
    List.fold_left
      (fun (locals, old_locals, types) (index, (parameter : Mir.parameter)) ->
        let ty = Encoding.substitute_type env substitution parameter.type_ in
        let entry_val = List.nth_opt entry_vals index in
        let exit_val = List.nth_opt exit_vals index in
        match parameter.local with
        | Self ->
            self := exit_val;
            old_self := entry_val;
            self_type := Some ty;
            (locals, old_locals, types)
        | local ->
            let key = Locals.Core_local local in
            let locals =
              Option.fold ~none:locals ~some:(fun t -> Locals.add key t locals) exit_val
            in
            let old_locals =
              Option.fold ~none:old_locals ~some:(fun t -> Locals.add key t old_locals) entry_val
            in
            (locals, old_locals, Locals.add key ty types))
      (Locals.empty, Locals.empty, Locals.empty)
      (List.mapi (fun i p -> (i, p)) clauses.parameters)
  in
  {
    Spec.theory;
    source = clauses.callee;
    substitution;
    locals;
    types;
    old_locals;
    self = !self;
    old_self = !old_self;
    self_type = !self_type;
    result;
    binders = [];
    holds_when = [];
  }

let translate_function ?(substitution = Types.no_substitution) (lookups : Lookups.t)
    (source : Env.source) ~path : Obligation.outcome =
  let contract =
    match Mir.read_contract lookups.mir path with
    | Some { form; _ } -> form
    | None -> Env.raise_bug "`%s` has no MIR of its contract" (Resolve.Names.show_key source.key)
  in
  let mir =
    match Mir.read_code lookups.mir path with
    | Some { form; _ } -> form
    | None -> Env.raise_bug "`%s` has a body and no MIR" (Resolve.Names.show_key source.key)
  in
  let signature =
    Option.map
      (Types.map_signature (Types.substitute_erased substitution))
      (Interface.Impls.read_signature lookups.interface path)
  in
  let is_update_step, is_specification_only =
    match signature with
    | Some signature -> (signature.is_update_step, signature.specification_only)
    | None -> (false, false)
  in
  let uses =
    match signature with
    | Some signature -> signature.uses
    | None -> Types.make_capability_set [ Built_in Run_forever ]
  in
  let available = Conditions.decide_available lookups ~current:path ~condition:[] uses in
  let terminates = is_specification_only || not (Types.may_use (Built_in Run_forever) available) in
  let env =
    Env.make lookups ~home:source.key ~current:path ~available
      ~node:
        (Mir.Call_edges.resolve_node
           { interface = lookups.interface; mir = lookups.mir }
           path substitution)
      ~terminates ~measures:contract.decreases
      ~inherits_precondition:
        (Option.is_some (Interface.Impls.find_implemented_method lookups.interface path))
  in
  let theory = Theory.create env ~eval_formula:Spec.eval_for_axiom in
  let output =
    match signature with
    | Some { output = Returns ty; _ } -> Some (Encoding.substitute_type env substitution ty)
    | _ -> None
  in
  let own =
    match Contracts.find_function_contract env path with
    | Some resolved ->
        Contracts.keep_holding env ~substitution:Types.no_substitution
          { resolved.callee_clauses with callee = source }
    | None -> Env.raise_bug "`%s` has no contract" (Resolve.Names.show_key source.key)
  in
  let inherited =
    Option.map
      (fun (clauses, sub) -> (Contracts.keep_holding env ~substitution:sub clauses, sub))
      (Contracts.find_inherited_clauses env path)
  in
  let added =
    List.map
      (fun (clauses, sub) -> (Contracts.keep_holding env ~substitution:sub clauses, sub))
      (Contracts.list_added_clauses env path)
  in
  let all_cases = ((own, substitution) :: Option.to_list inherited) @ added in
  let param_vc, entry_store =
    bind_parameters theory substitution contract.parameters ~is_update_step
  in
  let eval_reqs (clauses : Contracts.clauses) clause_sub =
    let ctx =
      make_clause_context theory clauses ~substitution:clause_sub
        ~entry_parameters:contract.parameters ~entry_store ~exit_store:entry_store ~result:None
    in
    List.map (fun (req : Mir.requirement) -> (req, Spec.eval ctx req.clause)) clauses.requires
  in
  let pre_vc =
    let own_reqs = eval_reqs own substitution in
    match (inherited, own_reqs) with
    | Some (trait_clauses, trait_sub), [] when env.inherits_precondition ->
        let trait_reqs = eval_reqs trait_clauses trait_sub in
        List.concat_map
          (fun (_, ev) -> Vc.assume_all ev.Spec.assumptions @ Vc.assume ev.term)
          trait_reqs
    | Some (trait_clauses, trait_sub), (first_own, _) :: _ when env.inherits_precondition ->
        let trait_reqs = eval_reqs trait_clauses trait_sub in
        let trait_guard = Logic.conjunction (List.map (fun (_, ev) -> ev.Spec.term) trait_reqs) in
        let impl_checks =
          Vc.scope
            (Vc.assume trait_guard
            @ List.concat_map
                (fun ((req : Mir.requirement), ev) ->
                  Vc.assert_all ev.Spec.checks @ Vc.assume_all ev.assumptions
                  @ Vc.assert_check
                      (Vc.make_check ~holds_when:req.clause.holds_when
                         (Env.locate env source req.clause.origin)
                         (Impl_precondition { clause = Env.quote source req.clause.origin })
                         ev.term))
                own_reqs)
        in
        let own_assumes =
          List.concat_map
            (fun (_, ev) ->
              Vc.assert_all ev.Spec.checks @ Vc.assume_all ev.assumptions @ Vc.assume ev.term)
            own_reqs
        in
        let trait_checks =
          List.concat_map
            (fun ((req : Mir.requirement), ev) ->
              Vc.assert_check
                (Vc.make_check
                   (Env.locate env source first_own.clause.origin)
                   (Trait_precondition { clause = Env.quote trait_clauses.callee req.clause.origin })
                   ev.Spec.term))
            trait_reqs
        in
        impl_checks @ own_assumes @ trait_checks
    | _ ->
        List.concat_map
          (fun (_, ev) ->
            Vc.assert_all ev.Spec.checks @ Vc.assume_all ev.assumptions @ Vc.assume ev.term)
          own_reqs
  in
  let on_return (exit_store : Store.t) (returned : Logic.term option) (return_origin : Core.origin)
      =
    let exit_location = Env.locate env source return_origin in
    let ret_valid_vc =
      match (returned, output) with
      | Some term, Some out_ty
        when Theory.has_invariants theory out_ty
             && not (Store.is_known_valid exit_store out_ty term) -> (
          let goal, assumes = Theory.make_validity_with_assumptions theory out_ty term in
          match goal with
          | Logic.Boolean true -> []
          | goal ->
              Vc.assume_all assumes
              @ Vc.assert_check
                  (Vc.make_check exit_location
                     (Invariant_may_fail { type_ = out_ty; moment = Returned_value })
                     goal))
      | _ -> []
    in
    let mut_valid_vc =
      List.concat_map
        (fun (parameter : Mir.parameter) ->
          if parameter.mode <> Language.Mode.Mut then []
          else
            let ty = Encoding.substitute_type env substitution parameter.type_ in
            if not (Theory.has_invariants theory ty) then []
            else
              match (parameter.local, read_parameter_value exit_store parameter) with
              | Self, Some term -> (
                  if Store.is_known_valid exit_store ty term then []
                  else
                    let goal, assumes =
                      Theory.make_validity_with_assumptions theory
                        ~includes_invariants:(not is_update_step) ty term
                    in
                    match goal with
                    | Logic.Boolean true -> []
                    | goal ->
                        Vc.assume_all assumes
                        @ Vc.assert_check
                            (Vc.make_check exit_location
                               (Invariant_may_fail { type_ = ty; moment = Self_at_return })
                               goal))
              | _, Some term -> (
                  if Store.is_known_valid exit_store ty term then []
                  else
                    let goal, assumes = Theory.make_validity_with_assumptions theory ty term in
                    match goal with
                    | Logic.Boolean true -> []
                    | goal ->
                        Vc.assume_all assumes
                        @ Vc.assert_check
                            (Vc.make_check exit_location
                               (Invariant_may_fail
                                  {
                                    type_ = ty;
                                    moment =
                                      Mut_parameter_at_return (Env.read_parameter_name parameter);
                                  })
                               goal))
              | _, None -> [])
        contract.parameters
    in
    let ensures_vc =
      List.concat_map
        (fun ((clauses : Contracts.clauses), clause_sub) ->
          let ctx =
            make_clause_context theory clauses ~substitution:clause_sub
              ~entry_parameters:contract.parameters ~entry_store ~exit_store ~result:returned
          in
          List.concat_map
            (fun (ensured : Mir.formula) ->
              let ev = Spec.eval ctx ensured in
              let check =
                Vc.make_check ~holds_when:ensured.holds_when
                  ~cited:(clauses.callee.key, ensured.origin)
                  exit_location
                  (Postcondition
                     {
                       clause = Env.quote clauses.callee ensured.origin;
                       promiser =
                         (if clauses.inherited then Some (Contracts.find_promiser clauses.callee)
                          else None);
                       moment = At_return;
                     })
                  ev.term
              in
              Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check)
            clauses.ensures)
        all_cases
    in
    ret_valid_vc @ mut_valid_vc @ ensures_vc
  in
  let body_vc =
    Lower.lower_body theory ~source ~substitution ~is_ghost:is_specification_only ~on_return
      entry_store mir.body
  in
  let full_vc = param_vc @ pre_vc @ body_vc in
  {
    Obligation.obligations = Vc_gen.generate theory full_vc;
    holes = Theory.list_holes theory;
    evaluated_constants = [];
  }

let translate_type (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let theory = Theory.create env ~eval_formula:Spec.eval_for_axiom in
  let vc =
    match Mir.read_type_clauses lookups.mir path with
    | Some { form = { invariants; potential }; _ } ->
        let ty =
          match Interface.Definition.find_interface lookups.interface path with
          | Some (Interface.Environment.Type_interface interface) ->
              Types.Named { path; arguments = Types.list_generic_arguments interface.type_generics }
          | _ -> Env.raise_bug "%s is not a type" (Path.show path)
        in
        let sym = Symbols.fresh (Theory.symbols theory) "value" (Encoding.sort_of ty) in
        let value = Logic.Symbol sym in
        let store = Store.snapshot_old (Store.bind_self Store.empty ty value) in
        let valid_fields = Theory.make_validity theory ~includes_invariants:false ty value in
        let inv_vc =
          List.concat_map
            (fun (invariant : Mir.requirement) ->
              let ctx =
                Store.to_spec_context theory ~source ~substitution:Types.no_substitution store
              in
              let ev = Spec.eval ctx invariant.clause in
              Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assume ev.term)
            invariants
        in
        let pot_vc =
          match potential with
          | Some written ->
              let ctx =
                Store.to_spec_context theory ~source ~substitution:Types.no_substitution store
              in
              let ev = Spec.eval ctx written in
              let check =
                Vc.make_check
                  (Env.locate env source written.origin)
                  (Negative_potential { type_ = ty })
                  (Logic.less_equal (Logic.int 0) ev.term)
              in
              Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check
          | None -> []
        in
        Vc.assume valid_fields @ inv_vc @ pot_vc
    | None -> []
  in
  {
    Obligation.obligations = Vc_gen.generate theory vc;
    holes = Theory.list_holes theory;
    evaluated_constants = [];
  }

let translate_constant (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let theory = Theory.create env ~eval_formula:Spec.eval_for_axiom in
  match Mir.read_initializer lookups.mir path with
  | Some { form = code; _ } ->
      let ty =
        Encoding.substitute_type env Types.no_substitution
          (Interface.Definition.read_constant_type lookups.interface path)
      in
      let on_return _ returned return_origin =
        match returned with
        | Some term -> (
            match Theory.make_validity theory ty term with
            | Logic.Boolean true -> []
            | goal ->
                Vc.assert_check
                  (Vc.make_check
                     (Env.locate env source return_origin)
                     (Invariant_may_fail { type_ = ty; moment = Returned_value })
                     goal))
        | None -> []
      in
      let vc =
        Lower.lower_body theory ~source ~substitution:Types.no_substitution ~is_ghost:false
          ~on_return Store.empty code.body
      in
      {
        Obligation.obligations = Vc_gen.generate theory vc;
        holes = Theory.list_holes theory;
        evaluated_constants = [];
      }
  | None -> Env.raise_bug "the constant `%s` has no MIR" (Path.show path)
