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
  let vc, store, values =
    List.fold_left
      (fun (vc, store, values) (index, (local, param_ty)) ->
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
        (vc @ Vc.assume valid, store, (ty, term) :: values))
      ([], Store.empty, [])
      (List.mapi (fun index param -> (index, param)) parameters)
  in
  (vc, Store.snapshot_old store, List.rev values)

let translate_impl (lookups : Lookups.t) (source : Env.source) ~path : Obligation.outcome option =
  match Interface.Definition.find_impl_interface lookups.interface path with
  | None -> None
  | Some interface -> (
      match read_trait_laws lookups interface.implements.trait with
      | None -> None
      | Some (trait_source, laws) -> (
          match Contracts.list_impl_holes lookups source.key with
          | _ :: _ as holes -> Some { Obligation.obligations = []; holes; evaluated_constants = [] }
          | [] ->
              let explicit_proofs =
                Contracts.list_law_proofs lookups (Path.locate_package path) interface.implements
                  interface.for_type
              in
              let env =
                Env.make lookups ~home:source.key ~current:path
                  ~proven_laws:(interface.implements, interface.for_type)
                  ~terminates:false ~measures:[] ~inherits_precondition:false
              in
              let cycle_vc =
                Vc.scope (Cycles.check_impl env source path)
                @ List.concat_map
                    (fun (_, ((proof_source : Env.source), _)) ->
                      let proof_env = { env with node = proof_source.key.path } in
                      Vc.scope (Cycles.check_impl proof_env proof_source proof_source.key.path))
                    explicit_proofs
              in
              let substitution =
                Contracts.make_trait_substitution lookups interface.implements interface.for_type
              in
              let prove_law (law : Mir.law) is_first =
                let theory = Translate.make_theory env in
                let param_vc, store, bound_values =
                  bind_law_parameters theory substitution law.parameters
                in
                let bound = Termination.find_induction_bound theory bound_values in
                Theory.set_induction_bound theory bound;
                Theory.ensure_assumed_laws theory;
                let ctx = Store.to_spec_context theory ~source:trait_source ~substitution store in
                let req_vc =
                  List.concat_map
                    (fun (req : Mir.formula) ->
                      let ev = Spec.eval ctx req in
                      Vc.assume_all ev.assumptions @ Vc.assume ev.term)
                    law.requires
                in
                let matching_proofs =
                  List.filter_map
                    (fun (name, proof) -> if name = law.name then Some proof else None)
                    explicit_proofs
                in
                let proof_vc, has_unfinished_return =
                  match matching_proofs with
                  | [] -> ([], false)
                  | proofs ->
                      let returned_any = ref false in
                      let vc =
                        List.concat_map
                          (fun ((proof_source : Env.source), renaming) ->
                            match Mir.find_code (lookups.mir.read_body_part proof_source.key) with
                            | None -> []
                            | Some mir ->
                                let body_params =
                                  List.map
                                    (fun param_local ->
                                      match mir.body.locals.(param_local) with
                                      | { kind = Source { local; _ }; type_; _ } -> (local, type_)
                                      | { kind = Temporary | Lent _; _ } ->
                                          Env.raise_bug
                                            "a parameter of the proof `%s` is a temporary"
                                            (Resolve.Names.show_key proof_source.key))
                                    mir.body.parameters
                                in
                                let proof_store =
                                  List.fold_left2
                                    (fun s (local, param_ty) (_, term) ->
                                      let ty = Encoding.substitute_type env renaming param_ty in
                                      Store.note_valid
                                        (Store.bind s (Locals.Core_local local) ty term)
                                        ty term)
                                    Store.empty body_params
                                    (List.take (List.length body_params) bound_values)
                                in
                                let proof_store = Store.snapshot_old proof_store in
                                let raw_vc =
                                  Lower.lower_body theory ~source:proof_source
                                    ~substitution:renaming ~is_ghost:true ~lambdas:mir.lambdas
                                    ~termination:None
                                    ~on_return:(fun _ _ _ ->
                                      returned_any := true;
                                      [])
                                    proof_store mir.body
                                in
                                Vc.keep_only_bit_vector_checks ~cited_key:proof_source.key raw_vc)
                          proofs
                      in
                      (vc, not !returned_any)
                in
                let states_vc =
                  if has_unfinished_return then []
                  else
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
                    Vc.assert_all states_ev.checks
                    @ Vc.assume_all states_ev.assumptions
                    @ Vc.assert_check check
                in
                let vc =
                  (if is_first then cycle_vc else []) @ param_vc @ req_vc @ proof_vc @ states_vc
                in
                {
                  Obligation.obligations = Vc_gen.generate theory vc;
                  holes = Theory.list_holes theory;
                  evaluated_constants = Theory.list_evaluated_constants theory;
                }
              in
              let outcomes = List.mapi (fun idx law -> prove_law law (idx = 0)) laws in
              Some (Translate.merge_outcomes outcomes)))
