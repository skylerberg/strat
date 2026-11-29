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
    ~result ?final_result () =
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
    final_result;
    visited = None;
    lambdas = [||];
    binders = [];
    holds_when = [];
  }

let translate_function_under ~condition ~only_conditional ~substitution (lookups : Lookups.t)
    (source : Env.source) ~path (contract : Mir.contract) (mir : Mir.t)
    (signature : Types.signature option) : Obligation.outcome =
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
  let available = Conditions.decide_available lookups ~current:path ~condition uses in
  let terminates = is_specification_only || not (Types.may_use (Built_in Run_forever) available) in
  let env =
    Env.make lookups ~home:source.key ~current:path ~condition ~available
      ~node:
        (Mir.Call_edges.resolve_node
           { interface = lookups.interface; mir = lookups.mir }
           path substitution)
      ~terminates ~measures:contract.decreases
      ~inherits_precondition:
        (Option.is_some (Interface.Impls.find_implemented_method lookups.interface path))
  in
  let theory = Theory.create env ~eval_formula:Spec.eval_for_axiom in
  let cycle_vc = if only_conditional then [] else Cycles.check_function env source path in
  if cycle_vc <> [] then
    {
      Obligation.obligations = Vc_gen.generate ~substitution theory cycle_vc;
      holes = [];
      evaluated_constants = [];
    }
  else (
    Theory.ensure_assumed_laws theory;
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
          ~entry_parameters:contract.parameters ~entry_store ~exit_store:entry_store ~result:None ()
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
          let trait_assumes =
            List.concat_map (fun (_, ev) -> Vc.assume_all ev.Spec.assumptions) trait_reqs
          in
          let trait_guard = Logic.conjunction (List.map (fun (_, ev) -> ev.Spec.term) trait_reqs) in
          let impl_checks =
            Vc.scope
              (trait_assumes @ Vc.assume trait_guard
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
            trait_assumes
            @ List.concat_map
                (fun ((req : Mir.requirement), ev) ->
                  Vc.assert_check
                    (Vc.make_check
                       (Env.locate env source first_own.clause.origin)
                       (Trait_precondition
                          { clause = Env.quote trait_clauses.callee req.clause.origin })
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
    let on_return (exit_store : Store.t) (returned : Logic.term option)
        (return_origin : Core.origin) =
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
                ~entry_parameters:contract.parameters ~entry_store ~exit_store ~result:returned ()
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
    let lend_output =
      match signature with
      | Some { output = Lends (mode, ty); _ } ->
          Some (mode, Encoding.substitute_type env substitution ty)
      | _ -> None
    in
    let on_yield (exit_store : Store.t) (mode : Language.Mode.t) (lent_term : Logic.term) write_back
        (yield_origin : Core.origin) =
      let exit_location = Env.locate env source yield_origin in
      let lend_ty = match lend_output with Some (_, ty) -> Some ty | None -> output in
      let part_valid_vc =
        match lend_ty with
        | Some ty
          when Theory.has_invariants theory ty && not (Store.is_known_valid exit_store ty lent_term)
          -> (
            let goal, assumes = Theory.make_validity_with_assumptions theory ty lent_term in
            match goal with
            | Logic.Boolean true -> []
            | goal ->
                Vc.assume_all assumes
                @ Vc.assert_check
                    (Vc.make_check exit_location
                       (Invariant_may_fail { type_ = ty; moment = Part_lent })
                       goal))
        | _ -> []
      in
      let check_ensures_for ~moment ~final_result ~predicate store =
        List.concat_map
          (fun ((clauses : Contracts.clauses), clause_sub) ->
            let ctx =
              make_clause_context theory clauses ~substitution:clause_sub
                ~entry_parameters:contract.parameters ~entry_store ~exit_store:store
                ~result:(Some lent_term) ?final_result ()
            in
            List.concat_map
              (fun (ensured : Mir.formula) ->
                if not (predicate ensured) then []
                else
                  let ev = Spec.eval ctx ensured in
                  let check =
                    Vc.make_check ~holds_when:ensured.holds_when
                      ~cited:(clauses.callee.key, ensured.origin)
                      exit_location
                      (Postcondition
                         {
                           clause = Env.quote clauses.callee ensured.origin;
                           promiser =
                             (if clauses.inherited then
                                Some (Contracts.find_promiser clauses.callee)
                              else None);
                           moment;
                         })
                      ev.term
                  in
                  Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check)
              clauses.ensures)
          all_cases
      in
      let where_lent_vc =
        check_ensures_for ~moment:Where_lent ~final_result:None
          ~predicate:(fun ensured ->
            mode <> Language.Mode.Mut || not (Spec.mentions_final_or_post_self ensured))
          exit_store
      in
      let lend_end_vc =
        if mode <> Language.Mode.Mut then []
        else
          let final_ty = Option.value lend_ty ~default:Types.unit in
          let final_term =
            Logic.Symbol
              (Symbols.fresh (Theory.symbols theory) "final_result" (Encoding.sort_of final_ty))
          in
          let final_valid = Theory.make_validity theory final_ty final_term in
          let write_vc, final_store =
            match write_back with
            | Some write -> write exit_store final_term
            | None -> ([], exit_store)
          in
          let finish_vc, final_store = Store.finish_all_lends final_store in
          let mut_valid_vc =
            List.concat_map
              (fun (parameter : Mir.parameter) ->
                if parameter.mode <> Language.Mode.Mut then []
                else
                  let ty = Encoding.substitute_type env substitution parameter.type_ in
                  if not (Theory.has_invariants theory ty) then []
                  else
                    match (parameter.local, read_parameter_value final_store parameter) with
                    | Self, Some term -> (
                        if Store.is_known_valid final_store ty term then []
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
                        if Store.is_known_valid final_store ty term then []
                        else
                          let goal, assumes =
                            Theory.make_validity_with_assumptions theory ty term
                          in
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
                                            Mut_parameter_at_return
                                              (Env.read_parameter_name parameter);
                                        })
                                     goal))
                    | _, None -> [])
              contract.parameters
          in
          let at_lend_end_vc =
            check_ensures_for ~moment:At_lend_end ~final_result:(Some final_term)
              ~predicate:Spec.mentions_final_or_post_self final_store
          in
          Vc.assume final_valid @ write_vc @ finish_vc @ mut_valid_vc @ at_lend_end_vc
      in
      part_valid_vc @ where_lent_vc @ lend_end_vc
    in
    let term_entry_vc, termination =
      Termination.create theory ~source ~path ~substitution ~entry_store
        ~decreases:contract.decreases ~conditional_uses:contract.conditional_uses
    in
    let callbacks =
      List.filter_map
        (fun (index, cb) ->
          match List.nth_opt contract.parameters index with
          | Some parameter ->
              Some (Locals.Core_local parameter.local, Env.read_parameter_name parameter, cb)
          | None -> None)
        contract.callbacks
    in
    let entry_store =
      List.fold_left
        (fun store (key, name, contract) ->
          Store.record_callable store key (Callback_parameter { name; contract }))
        entry_store callbacks
    in
    let body_vc =
      Lower.lower_body theory ~source ~substitution ~is_ghost:is_specification_only ~is_update_step
        ~lambdas:mir.lambdas ~callbacks ~termination:(Some termination) ~on_return ~on_yield
        entry_store mir.body
    in
    let body_rec_vc = Termination.check_body termination mir.body in
    let full_vc = param_vc @ pre_vc @ term_entry_vc @ body_vc @ body_rec_vc in
    {
      Obligation.obligations = Vc_gen.generate ~substitution ~only_conditional theory full_vc;
      holes = Theory.list_holes theory;
      evaluated_constants = Theory.list_evaluated_constants theory;
    })

let collect_conditional_runs (lookups : Lookups.t) ~(source : Env.source) ~path ~substitution
    (contract : Mir.contract) (signature : Types.signature option) =
  let base_env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let raw_conditions =
    (match signature with
      | Some signature ->
          List.filter_map
            (function
              | Types.Capability_unless { unless; _ } -> Some (Types.no_substitution, unless)
              | _ -> None)
            (Types.list_capabilities signature.uses)
      | None -> [])
    @ List.map
        (fun (req : Mir.requirement) -> (substitution, req.clause.holds_when))
        contract.requires
    @ List.map (fun (clause : Mir.formula) -> (substitution, clause.holds_when)) contract.ensures
    @ List.concat_map
        (fun ((clauses : Contracts.clauses), sub) ->
          List.map (fun (clause : Mir.formula) -> (sub, clause.holds_when)) clauses.ensures)
        (Contracts.list_added_clauses base_env path)
  in
  List.fold_left
    (fun acc (sub, cond) ->
      match Conditions.decide base_env ~substitution:sub cond with
      | Elsewhere (Some undecided) when not (List.mem undecided acc) -> acc @ [ undecided ]
      | _ -> acc)
    [] raw_conditions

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
  let base =
    translate_function_under ~condition:[] ~only_conditional:false ~substitution lookups source
      ~path contract mir signature
  in
  let extra_conditions =
    collect_conditional_runs lookups ~source ~path ~substitution contract signature
  in
  if extra_conditions = [] then base
  else
    let extras =
      List.map
        (fun condition ->
          translate_function_under ~condition ~only_conditional:true ~substitution lookups source
            ~path contract mir signature)
        extra_conditions
    in
    merge_outcomes (base :: extras)

let translate_type (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let theory = Theory.create env ~eval_formula:Spec.eval_for_axiom in
  let interface, ty =
    match Interface.Definition.find_interface lookups.interface path with
    | Some (Interface.Environment.Type_interface interface) ->
        ( interface,
          Types.Named { path; arguments = Types.list_generic_arguments interface.type_generics } )
    | _ -> Env.raise_bug "%s is not a type" (Path.show path)
  in
  let cycle_vc = Cycles.check_type env source path ty in
  if cycle_vc <> [] then
    {
      Obligation.obligations = Vc_gen.generate theory cycle_vc;
      holes = [];
      evaluated_constants = [];
    }
  else (
    Theory.ensure_assumed_laws theory;
    let clause_vc =
      match Mir.read_type_clauses lookups.mir path with
      | Some { form = { invariants; potential }; _ } ->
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
          Vc.scope (Vc.assume valid_fields @ inv_vc @ pot_vc)
      | None -> []
    in
    let defaults_vc =
      match Mir.read_defaults lookups.mir path with
      | Some { form = defaults; _ } ->
          List.concat_map
            (fun ({ variant; name; value = { tree; _ } } : Mir.code Mir.default) ->
              let field_ty = Encoding.find_field_type env ty variant name in
              let on_return exit_store returned return_origin =
                match (returned, field_ty) with
                | Some term, Some field_ty
                  when Theory.has_invariants theory field_ty
                       && not (Store.is_known_valid exit_store field_ty term) -> (
                    let goal, assumes =
                      Theory.make_validity_with_assumptions theory field_ty term
                    in
                    match goal with
                    | Logic.Boolean true -> []
                    | goal ->
                        Vc.assume_all assumes
                        @ Vc.assert_check
                            (Vc.make_check
                               (Env.locate env source return_origin)
                               (Invariant_may_fail { type_ = field_ty; moment = Built_here })
                               goal))
                | _ -> []
              in
              Vc.scope
                (Lower.lower_body theory ~source ~substitution:Types.no_substitution ~is_ghost:false
                   ~is_update_step:false ~termination:None ~on_return Store.empty tree.body))
            defaults
      | None -> []
    in
    let derived_default_vc =
      if
        List.exists (Path.equal (Well_known.make_path Default)) interface.derives
        && Theory.has_invariants theory ty
      then
        let derived_path =
          Path.Method
            {
              owner = Path.Derived { type_ = path; trait = Well_known.make_path Default };
              name = "default";
              receiver = Static;
            }
        in
        match Mir.read_code lookups.mir derived_path with
        | Some { form = code; _ } ->
            let on_return _ _ _ = [] in
            Vc.scope
              (Lower.lower_body theory ~source ~substitution:Types.no_substitution ~is_ghost:false
                 ~is_update_step:false ~derived_default_for:ty ~termination:None ~on_return
                 Store.empty code.body)
        | None -> []
      else []
    in
    let vc = clause_vc @ defaults_vc @ derived_default_vc in
    {
      Obligation.obligations = Vc_gen.generate theory vc;
      holes = Theory.list_holes theory;
      evaluated_constants = Theory.list_evaluated_constants theory;
    })

let translate_constant (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let env =
    Env.make lookups ~home:source.key ~current:path ~terminates:false ~measures:[]
      ~inherits_precondition:false
  in
  let theory = Theory.create env ~eval_formula:Spec.eval_for_axiom in
  match Mir.read_initializer lookups.mir path with
  | Some { form = code; _ } ->
      let cycle_vc = Cycles.check_constant env source path code in
      if cycle_vc <> [] then
        {
          Obligation.obligations = Vc_gen.generate theory cycle_vc;
          holes = [];
          evaluated_constants = [];
        }
      else (
        Theory.ensure_assumed_laws theory;
        let ty =
          Encoding.substitute_type env Types.no_substitution
            (Interface.Definition.read_constant_type lookups.interface path)
        in
        let on_return exit_store returned return_origin =
          match returned with
          | Some term
            when Theory.has_invariants theory ty && not (Store.is_known_valid exit_store ty term)
            -> (
              let goal, assumes = Theory.make_validity_with_assumptions theory ty term in
              match goal with
              | Logic.Boolean true -> []
              | goal ->
                  Vc.assume_all assumes
                  @ Vc.assert_check
                      (Vc.make_check
                         (Env.locate env source return_origin)
                         (Invariant_may_fail { type_ = ty; moment = Returned_value })
                         goal))
          | _ -> []
        in
        let vc =
          Lower.lower_body theory ~source ~substitution:Types.no_substitution ~is_ghost:false
            ~is_update_step:false ~termination:None ~on_return Store.empty code.body
        in
        {
          Obligation.obligations = Vc_gen.generate theory vc;
          holes = Theory.list_holes theory;
          evaluated_constants = Theory.list_evaluated_constants theory;
        })
  | None -> Env.raise_bug "the constant `%s` has no MIR" (Path.show path)

let read_trait_laws (lookups : Lookups.t) (trait : Path.t) : (Env.source * Mir.law list) option =
  match Env.find_source lookups trait with
  | Some (source, _, _) ->
      let contract_part = lookups.mir.read_contract_part source.key in
      if contract_part.laws = [] then None else Some (source, contract_part.laws)
  | None -> None

let bind_law_parameters theory (substitution : Types.substitution)
    ?(body_parameters : (Mir.local_info array * Mir.local list) option)
    (parameters : (Core.local * Types.ty) list) =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  let vc, store =
    List.fold_left
      (fun (vc, store) (index, (local, param_ty)) ->
        let ty = Encoding.substitute_type env substitution param_ty in
        let label = match Mir.find_local_name local with Some name -> name | None -> "law" in
        let term = Logic.Symbol (Symbols.fresh symbols label (Encoding.sort_of ty)) in
        let valid = Theory.make_validity theory ty term in
        let key = Locals.Core_local local in
        let store = Store.note_valid (Store.bind store key ty term) ty term in
        let store =
          match body_parameters with
          | Some (infos, body_params) -> (
              match List.nth_opt body_params index with
              | Some body_local -> Store.bind store (Locals.make_key infos body_local) ty term
              | None -> store)
          | None -> store
        in
        (vc @ Vc.assume valid, store))
      ([], Store.empty)
      (List.mapi (fun index param -> (index, param)) parameters)
  in
  (vc, Store.snapshot_old store)

let translate_impl (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome option =
  match Interface.Definition.find_impl_interface lookups.interface path with
  | None -> None
  | Some interface -> (
      match read_trait_laws lookups interface.implements.trait with
      | None -> None
      | Some (trait_source, laws) ->
          let call_lookups : Mir.Call_edges.lookups =
            { interface = lookups.interface; mir = lookups.mir }
          in
          let explicit_proofs =
            Mir.Call_edges.list_law_proofs call_lookups (Path.locate_package path)
              interface.implements interface.for_type
          in
          let remaining =
            List.filter
              (fun (law : Mir.law) ->
                not (List.exists (fun (name, _, _) -> name = law.name) explicit_proofs))
              laws
          in
          if remaining = [] then None
          else
            let env =
              Env.make lookups ~home:source.key ~current:path
                ~proven_laws:(interface.implements, interface.for_type)
                ~terminates:false ~measures:[] ~inherits_precondition:false
            in
            let theory = Theory.create env ~eval_formula:Spec.eval_for_axiom in
            Theory.ensure_assumed_laws theory;
            let substitution =
              Contracts.make_trait_substitution lookups interface.implements interface.for_type
            in
            let vc =
              List.concat_map
                (fun (law : Mir.law) ->
                  let param_vc, store = bind_law_parameters theory substitution law.parameters in
                  let ctx = Store.to_spec_context theory ~source:trait_source ~substitution store in
                  let req_vc =
                    List.concat_map
                      (fun (req : Mir.formula) ->
                        let ev = Spec.eval ctx req in
                        Vc.assume_all ev.assumptions @ Vc.assume ev.term)
                      law.requires
                  in
                  let states_ev = Spec.eval ctx law.states in
                  let check =
                    Vc.make_check
                      ~cited:(trait_source.key, law.states.origin)
                      Whole_definition
                      (Law_may_fail
                         {
                           trait = interface.implements;
                           law = law.name;
                           for_type = interface.for_type;
                         })
                      states_ev.term
                  in
                  Vc.scope
                    (param_vc @ req_vc @ Vc.assert_all states_ev.checks
                    @ Vc.assume_all states_ev.assumptions
                    @ Vc.assert_check check))
                remaining
            in
            Some
              {
                Obligation.obligations = Vc_gen.generate theory vc;
                holes = Theory.list_holes theory;
                evaluated_constants = Theory.list_evaluated_constants theory;
              })

let translate_law_proof (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome =
  let trait, law_name, for_type =
    match Interface.Definition.find_interface lookups.interface path with
    | Some (Law_proof_interface { trait; law; for_type; _ }) -> (trait, law, for_type)
    | _ -> Env.raise_bug "%s is not a law proof" (Path.show path)
  in
  let env =
    Env.make lookups ~home:source.key ~current:path ~proven_laws:(trait, for_type) ~terminates:true
      ~measures:[] ~inherits_precondition:false
  in
  let theory = Theory.create env ~eval_formula:Spec.eval_for_axiom in
  let cycle_vc = Cycles.check_law_proof env source path in
  if cycle_vc <> [] then
    {
      Obligation.obligations = Vc_gen.generate theory cycle_vc;
      holes = [];
      evaluated_constants = [];
    }
  else (
    Theory.ensure_assumed_laws theory;
    match read_trait_laws lookups trait.trait with
    | None -> Env.raise_bug "trait `%s` has no law `%s`" (Path.show trait.trait) law_name
    | Some (trait_source, laws) -> (
        match List.find_opt (fun (law : Mir.law) -> law.name = law_name) laws with
        | None -> Env.raise_bug "trait `%s` has no law `%s`" (Path.show trait.trait) law_name
        | Some law ->
            let substitution = Contracts.make_trait_substitution lookups trait for_type in
            let code = Mir.read_code lookups.mir path in
            let body_parameters =
              Option.map
                (fun ({ form = mir; _ } : Mir.t Mir.sourced) ->
                  (mir.body.locals, mir.body.parameters))
                code
            in
            let param_vc, entry_store =
              bind_law_parameters theory substitution ?body_parameters law.parameters
            in
            let req_ctx =
              Store.to_spec_context theory ~source:trait_source ~substitution entry_store
            in
            let req_vc =
              List.concat_map
                (fun (req : Mir.formula) ->
                  let ev = Spec.eval req_ctx req in
                  Vc.assume_all ev.assumptions @ Vc.assume ev.term)
                law.requires
            in
            let check_states exit_store location =
              let ctx =
                Store.to_spec_context theory ~source:trait_source ~substitution exit_store
              in
              let ev = Spec.eval ctx law.states in
              Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
              @ Vc.assert_check
                  (Vc.make_check
                     ~cited:(trait_source.key, law.states.origin)
                     location
                     (Law_may_fail { trait; law = law.name; for_type })
                     ev.term)
            in
            let body_vc =
              match code with
              | Some { form = mir; _ } ->
                  let on_return exit_store _ return_origin =
                    check_states exit_store (Env.locate env source return_origin)
                  in
                  Lower.lower_body theory ~source ~substitution ~is_ghost:true ~is_update_step:false
                    ~termination:None ~on_return entry_store mir.body
              | None -> check_states entry_store Whole_definition
            in
            let vc = param_vc @ req_vc @ body_vc in
            {
              Obligation.obligations = Vc_gen.generate theory vc;
              holes = Theory.list_holes theory;
              evaluated_constants = Theory.list_evaluated_constants theory;
            }))
