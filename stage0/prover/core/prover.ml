module Obligation = Obligation
module Lookups = Lookups

type proof =
  | Obligations of Obligation.outcome
  | Unsupported of {
      location : Obligation.location;
      construct : Catalog.Prover.construct;
      foreign : Path.t option;
    }
  | Not_proven_here

let translate_impl (lookups : Lookups.t) (key : Names.key) source =
  let interface = Interface.Definition.read_impl_interface lookups.interface key.path in
  match Contracts.list_impl_holes lookups key with
  | _ :: _ as holes ->
      if Contracts.has_impl_obligations lookups interface.implements.trait then
        [ { Obligation.obligations = []; holes; failed_evaluations = [] } ]
      else []
  | [] ->
      [
        Translate.translate_laws lookups source ~impl:key.path ~trait:interface.implements
          ~for_type:interface.for_type
          ~proofs:
            (Contracts.list_law_proofs lookups (Path.locate_package key.path) interface.implements
               interface.for_type)
          ~at:Whole_definition;
      ]

let list_integer_instances (lookups : Lookups.t) (path : Path.t) =
  let generics =
    match Interface.Impls.read_signature lookups.interface path with
    | Some signature ->
        List.filter_map
          (fun (generic : Types.generic) ->
            match generic.kind with
            | Type_generic bounds ->
                Some (generic.generic, Types.find_bound_integer_implementors bounds)
            | Value_generic -> None)
          signature.generics
    | None -> []
  in
  let self =
    match path with
    | Method { owner; _ } ->
        [ (Types.make_self_parameter owner, Types.find_integer_implementors owner) ]
    | _ -> []
  in
  List.fold_left
    (fun instances ((parameter : Types.parameter), implementors) ->
      match implementors with
      | None -> instances
      | Some builtins ->
          List.concat_map
            (fun (shown, substitution) ->
              List.map
                (fun builtin ->
                  ( shown @ [ (parameter.name, builtin) ],
                    Types.bind_argument parameter
                      (Types.Type (Types.make_builtin builtin))
                      substitution ))
                builtins)
            instances)
    [ ([], Types.no_substitution) ]
    (self @ generics)
  |> List.filter (fun (shown, _) -> shown <> [])

let prove (lookups : Lookups.t) (key : Names.key) =
  let interface = lookups.interface.read_interface key
  and source = Contracts.read_source_at_key lookups key in
  try
    match (interface, lazy (Translate.find_circular_proof lookups source ~path:key.path)) with
    | (Function_interface _ | Test_interface _), _
      when Mir.find_code (lookups.mir.read_body_part key) = None -> (
        match Mir.read_defaults lookups.mir key.path with
        | Some { form = _ :: _; _ } ->
            Obligations (Translate.translate_defaults lookups source ~path:key.path)
        | Some { form = []; _ } | None -> Not_proven_here)
    | Trait_interface _, _ -> Not_proven_here
    | _, (lazy (Some circular)) -> Obligations circular
    | Theorem_interface _, _ ->
        Obligations (Translate.translate_function lookups source ~path:key.path)
    | (Function_interface _ | Test_interface _), _ -> (
        let prove_with substitution =
          Translate.translate_function ~substitution lookups source ~path:key.path
        in
        let defaults = Translate.translate_defaults lookups source ~path:key.path in
        match list_integer_instances lookups key.path with
        | [] ->
            Obligations (Translate.merge_outcomes [ prove_with Types.no_substitution; defaults ])
        | instances ->
            let outcomes =
              List.map
                (fun (builtins, substitution) ->
                  let outcome = prove_with substitution in
                  {
                    outcome with
                    Obligation.obligations =
                      List.map
                        (fun (obligation : Obligation.t) ->
                          { obligation with instance = { obligation.instance with builtins } })
                        outcome.obligations;
                  })
                instances
            in
            Obligations (Translate.merge_outcomes (outcomes @ [ defaults ])))
    | Constant_interface _, _ ->
        Obligations (Translate.translate_constant lookups source ~path:key.path)
    | Impl_interface _, _ ->
        let outcomes = translate_impl lookups key source in
        Obligations (Translate.merge_outcomes outcomes)
    | (Law_proof_interface _ | Error_interface _), _ -> Not_proven_here
    | Type_interface _, _ -> (
        let has_defaults () =
          match Mir.read_defaults lookups.mir key.path with
          | Some { form = _ :: _; _ } -> true
          | Some { form = []; _ } | None -> false
        in
        match Mir.read_type_clauses lookups.mir key.path with
        | Some { form = { invariants = _ :: _; _ }; _ } ->
            Obligations (Translate.translate_type lookups source ~path:key.path)
        | Some { form = { potential; _ }; _ } when Option.is_some potential || has_defaults () ->
            Obligations (Translate.translate_type lookups source ~path:key.path)
        | Some _ | None -> Not_proven_here)
  with Facts.Unsupported { location; construct; foreign_definition } ->
    Unsupported { location; construct; foreign = foreign_definition }

type proof_state = {
  site : Catalog.Prover.t;
  is_proven : bool;
  trusts_compiled_code : bool;
  failure : Catalog.Prover.t option;
}

let list_owned_evaluations (interface : Interface.Lookups.t) path ~(body : Mir.body_part)
    ~(defaults : Mir.code Mir.default list) : Catalog.Codegen.evaluated list =
  let initializer_evaluations =
    match body with
    | Initializer code when Cycles.is_computed_constant interface path code.tree ->
        [ Catalog.Codegen.Constant path ]
    | Initializer _ | Body _ | No_code -> []
  in
  let default_evaluations =
    if Translate.is_generic_owner interface path then []
    else
      List.filter_map
        (fun (default : Mir.code Mir.default) ->
          let default_path =
            Path.Default { owner = path; variant = default.variant; name = default.name }
          in
          if Cycles.is_computed_constant interface default_path default.value.tree then
            Some (Catalog.Codegen.Constant default_path)
          else None)
        defaults
  in
  let assertion_evaluations =
    match body with
    | Body code | Initializer code ->
        List.map
          (fun (condition, _) -> Catalog.Codegen.Assertion { definition = path; condition })
          code.evaluated_asserts
    | No_code -> []
  in
  initializer_evaluations @ default_evaluations @ assertion_evaluations

let list_obligations = function
  | Obligations outcome -> outcome.obligations
  | Unsupported _ | Not_proven_here -> []

let list_requests proof =
  List.map
    (fun (obligation : Obligation.t) -> Solver.make_request obligation.query)
    (list_obligations proof)

let find_refutation (obligation : Obligation.t) : Solver.answer -> Logic.term option = function
  | Proven -> None
  | Falsifiable | Unknown _ -> obligation.refutation

let list_refutation_requests proof answers =
  List.filter_map
    (fun ((obligation : Obligation.t), answer) ->
      Option.map
        (fun refutation ->
          Solver.make_refutation_request { obligation.query with goal = refutation })
        (find_refutation obligation answer))
    (List.combine (list_obligations proof) answers)

let explain_failure (obligation : Obligation.t) answer ~is_refuted : Catalog.Prover.failure option =
  match answer with
  | Solver.Proven -> None
  | (Falsifiable | Unknown _) when is_refuted -> Some Refuted
  | Falsifiable -> Some (Falsifiable { failed_runs = obligation.failed_runs })
  | Unknown unknown ->
      Some
        (Undecided
           {
             unknown =
               (match unknown with
               | Solver.Out_of_steps -> Out_of_steps
               | Incomplete reason -> Incomplete reason);
             has_untriggered_fact = obligation.has_untriggered_written_fact;
             failed_runs = obligation.failed_runs;
           })

let fail_site failure =
  { site = failure; is_proven = false; trusts_compiled_code = false; failure = Some failure }

let state_claim : Catalog.Prover.obligation -> Catalog.Prover.obligation = function
  | Generated_check_may_fail { check; moment = Some _ } ->
      Generated_check_may_fail { check; moment = None }
  | claim -> claim

let locate_site (obligation : Obligation.t) : Catalog.Prover.t =
  Proves
    {
      location = obligation.location;
      instance = obligation.instance;
      obligation = state_claim obligation.obligation;
    }

let list_proof_states proof ~answers ~refutations =
  match proof with
  | Unsupported { location; construct; foreign } ->
      [ fail_site (Catalog.Prover.Unreadable { location; construct; foreign }) ]
  | Not_proven_here -> []
  | Obligations outcome ->
      let refutations = Queue.of_seq (List.to_seq refutations) in
      List.map2
        (fun (obligation : Obligation.t) answer ->
          let is_refuted =
            Option.is_some (find_refutation obligation answer)
            && Queue.pop refutations = Solver.Proven
          in
          let explained = explain_failure obligation answer ~is_refuted in
          {
            site = locate_site obligation;
            is_proven = explained = None;
            trusts_compiled_code = answer = Solver.Proven && obligation.has_run_result;
            failure =
              Option.map
                (fun failure ->
                  Catalog.Prover.Unproven
                    {
                      location = obligation.location;
                      instance = obligation.instance;
                      obligation = obligation.obligation;
                      failure;
                      withheld = obligation.withheld;
                      cited =
                        Option.map
                          (fun ((key : Names.key), origin) : Catalog.Prover.quoted ->
                            { key; origin })
                          obligation.cited;
                    })
                explained;
          })
        outcome.obligations answers
      @ List.map fail_site outcome.failed_evaluations

module For_testing = struct
  let list_queries proof =
    List.map
      (fun (obligation : Obligation.t) ->
        (locate_site obligation, Solver.show_input (Solver.make_request obligation.query)))
      (list_obligations proof)
end
