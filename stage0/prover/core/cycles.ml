let is_in_recursion_group (environment : State.environment) node =
  let is_inherited_from declaration member =
    match Interface.find_form_origin environment.lookups.interface member with
    | Some (Inherited key, _) -> Path.equal key.path declaration
    | Some (Written _, _) | None -> false
  in
  List.exists (Path.equal node) (environment.lookups.list_recursion_group environment.node)
  ||
  match environment.node with
  | Method { owner; _ }
    when Option.is_some
           (Interface.Definition.find_trait_interface environment.lookups.interface owner) ->
      List.exists
        (is_inherited_from environment.node)
        (environment.lookups.list_recursion_group node)
  | _ -> false

let find_group_member (symbolic_state : State.symbolic_state) callee =
  match
    (Call_edges.resolve_callee symbolic_state.environment.lookups.interface
       symbolic_state.substitution callee)
      .target
  with
  | Some target when is_in_recursion_group symbolic_state.environment target -> Some target
  | Some _ | None -> None

let is_constant_expression (code : Mir.t) =
  let is_made_for_a_literal : Mir.operand Mir.target -> bool = function
    | Function { path; _ } -> Path.equal path (Well_known.make_method_path List_from_storage)
    | Trait_method { trait; _ } ->
        Path.equal trait.trait (Well_known.make_path From_elements)
        || Path.equal trait.trait (Well_known.make_path From_entries)
    | Intrinsic _ -> true
    | Capability_method _ | Indirect _ -> false
  in
  let calls_function = ref false in
  Mir.iter_code
    (fun statement ->
      match Mir.find_callee statement with
      | Some callee when not (is_made_for_a_literal callee.target) -> calls_function := true
      | Some _ | None -> ())
    code;
  not !calls_function

let is_computed_constant (interface : Interface.Lookups.t) path code =
  (not (is_constant_expression code))
  && Option.is_none
       (Types.find_specification_only_type (Interface.Definition.read_constant_type interface path))

let is_evaluated_constant (environment : State.environment) path code =
  is_computed_constant environment.lookups.interface path code
  && environment.lookups.list_recursion_group path = []

let make_catalog_dependency (environment : State.environment) (dependency : Call_edges.dependency) :
    Catalog.Prover.dependency =
  {
    kind = (match dependency.kind with Read -> Reads | Direct_call -> Calls | Passed _ -> Uses);
    path = dependency.path;
    omitted =
      Option.map
        (fun (default : Path.t) : Catalog.Prover.omitted ->
          match default with
          | Default { owner; variant = None; name }
            when Option.is_none
                   (Interface.Definition.find_type_interface environment.lookups.interface owner) ->
              Omitted_argument name
          | _ -> Omitted_field (Path.show_name default))
        dependency.default;
  }

let reject_constant_cycle (symbolic_state : State.symbolic_state) ~is_constant (code : Mir.t) =
  let environment = symbolic_state.environment in
  if environment.lookups.list_recursion_group environment.node <> [] then
    List.iter
      (fun (dependency : Call_edges.dependency) ->
        let reject cyclic =
          Obligations.oblige symbolic_state (Node dependency.origin)
            (Constant_cycle { cyclic; dependency = make_catalog_dependency environment dependency })
            (Logic.Boolean false)
        in
        match
          (is_in_recursion_group environment dependency.path, is_constant, dependency.default)
        with
        | true, true, _ -> reject environment.node
        | true, false, Some default -> reject default
        | true, false, None | false, _, _ -> ())
      (Call_edges.list_dependencies
         { interface = environment.lookups.interface; mir = environment.lookups.mir }
         Types.no_substitution code)

let list_inductive_heads (lookups : Lookups.t) node =
  List.filter_map
    (fun (member : Path.t) ->
      match member with
      | Impl _ -> (
          match Interface.Definition.find_impl_interface lookups.interface member with
          | Some impl when Size_change.holds_itself lookups.interface impl.for_type -> (
              match Types.strip_view impl.for_type with Named { path; _ } -> Some path | _ -> None)
          | Some _ | None -> None)
      | Top _ | Method _ | Member_constant _ | Default _ | Test _ | Law_proof _ | Unresolved _ ->
          None)
    (lookups.list_proof_group node)

let is_proven_by_induction (environment : State.environment) impl =
  match Interface.Definition.find_impl_interface environment.lookups.interface impl with
  | Some { for_type = Named { path; _ }; _ } ->
      List.exists (Path.equal path) environment.inductive_heads
  | Some _ | None -> false

type circular_proof = { location : Obligation.location; proof : Catalog.Prover.circular_proof }

let is_in_proof_cycle (environment : State.environment) path =
  List.exists (Path.equal path) (environment.lookups.list_proof_group environment.node)
  && not (is_in_recursion_group environment path)

let has_proof_cycle (environment : State.environment) =
  List.exists
    (fun member -> not (is_in_recursion_group environment member))
    (environment.lookups.list_proof_group environment.node)

let list_circular_dependencies (environment : State.environment) ~make_proof dependencies =
  List.filter_map
    (fun (dependency : Call_edges.dependency) ->
      if is_in_proof_cycle environment dependency.path then
        Some
          {
            location = Obligation.Node dependency.origin;
            proof = make_proof (make_catalog_dependency environment dependency);
          }
      else None)
    dependencies

let list_circular_instance_uses (symbolic_state : State.symbolic_state) lookups =
  let reported = ref [] in
  List.filter_map
    (fun (instance : Call_edges.instance_use) ->
      match List.find_opt (is_in_proof_cycle symbolic_state.environment) instance.dependencies with
      | Some dependency when not (List.exists (Path.equal dependency) !reported) ->
          reported := dependency :: !reported;
          Some
            {
              location =
                (match instance.used.origin with
                | Some origin -> Facts.locate symbolic_state origin
                | None -> Whole_definition);
              proof =
                Circular_instance
                  {
                    type_ = instance.used.type_;
                    dependency;
                    cyclic = symbolic_state.environment.node;
                  };
            }
      | Some _ | None -> None)
    (Call_edges.list_instance_uses lookups symbolic_state.environment.node)

let list_impls_of_required_traits (environment : State.environment) =
  match Interface.Definition.find_impl_interface environment.lookups.interface environment.node with
  | Some impl ->
      List.filter_map
        (fun required -> Option.map fst (Encoding.find_impl environment required impl.for_type))
        (Interface.Properties.list_bound_closure environment.lookups.interface ~self:impl.for_type
           impl.implements)
  | None -> []

let proves_laws (environment : State.environment) =
  match Interface.Definition.find_interface environment.lookups.interface environment.node with
  | Some (Interface.Environment.Law_proof_interface _) -> true
  | Some _ | None ->
      Option.is_some
        (Interface.Definition.find_impl_interface environment.lookups.interface environment.node)

let list_circular_laws (symbolic_state : State.symbolic_state) =
  let lookups : Call_edges.lookups =
    {
      interface = symbolic_state.environment.lookups.interface;
      mir = symbolic_state.environment.lookups.mir;
    }
  in
  let required = list_impls_of_required_traits symbolic_state.environment in
  let assumes_its_own = proves_laws symbolic_state.environment in
  List.filter_map
    (fun (laws : Call_edges.assumed_laws) ->
      if
        is_in_proof_cycle symbolic_state.environment laws.impl
        && (not (is_proven_by_induction symbolic_state.environment laws.impl))
        && (laws.is_assumed_by_the_callee
           || (assumes_its_own && not (List.exists (Path.equal laws.impl) required)))
      then
        Some
          {
            location =
              (match laws.origin with
              | Some origin -> Facts.locate symbolic_state origin
              | None -> Whole_definition);
            proof = Circular_laws { trait = laws.trait; type_ = laws.type_ };
          }
      else None)
    (Call_edges.list_assumed_laws lookups symbolic_state.environment.node)

let list_circular_clauses (symbolic_state : State.symbolic_state) ~type_ =
  let lookups : Call_edges.lookups =
    {
      interface = symbolic_state.environment.lookups.interface;
      mir = symbolic_state.environment.lookups.mir;
    }
  in
  let make_proof clause dependency : Catalog.Prover.circular_proof =
    Circular_clause { clause; type_; dependency }
  in
  if has_proof_cycle symbolic_state.environment then
    list_circular_dependencies symbolic_state.environment ~make_proof:(make_proof Invariant_clause)
      (Call_edges.list_invariant_dependencies lookups symbolic_state.environment.node)
    @ list_circular_dependencies symbolic_state.environment
        ~make_proof:(make_proof Potential_clause)
        (Call_edges.list_potential_dependencies lookups symbolic_state.environment.node)
    @ list_circular_instance_uses symbolic_state lookups
  else []

let has_circular_clause lookups group member =
  List.exists
    (fun (dependency : Call_edges.dependency) -> List.exists (Path.equal dependency.path) group)
    (Call_edges.list_invariant_dependencies lookups member
    @ Call_edges.list_potential_dependencies lookups member)

let list_circular_contracts (symbolic_state : State.symbolic_state) =
  if not (has_proof_cycle symbolic_state.environment) then []
  else
    let lookups : Call_edges.lookups =
      {
        interface = symbolic_state.environment.lookups.interface;
        mir = symbolic_state.environment.lookups.mir;
      }
    in
    let written = Call_edges.list_contract_dependencies lookups symbolic_state.environment.node in
    let is_written (inherited : Call_edges.dependency) =
      List.exists
        (fun (dependency : Call_edges.dependency) -> Path.equal dependency.path inherited.path)
        written
    in
    match
      list_circular_dependencies symbolic_state.environment
        ~make_proof:(fun dependency ->
          Circular_contract { cyclic = symbolic_state.environment.node; dependency })
        written
      @ List.map
          (fun (circular : circular_proof) -> { circular with location = Whole_definition })
          (list_circular_dependencies symbolic_state.environment
             ~make_proof:(fun dependency ->
               Circular_inherited_contract { cyclic = symbolic_state.environment.node; dependency })
             (List.filter
                (fun inherited -> not (is_written inherited))
                (Call_edges.list_inherited_contract_dependencies lookups
                   symbolic_state.environment.node)))
      @ list_circular_instance_uses symbolic_state lookups
    with
    | [] -> []
    | circular ->
        let group =
          symbolic_state.environment.lookups.list_proof_group symbolic_state.environment.node
        in
        if List.exists (has_circular_clause lookups group) group then [] else circular

let list_circular_proofs (symbolic_state : State.symbolic_state) =
  list_circular_laws symbolic_state
  @ if proves_laws symbolic_state.environment then [] else list_circular_contracts symbolic_state

let reject_circular_proof symbolic_state (circular : circular_proof) =
  Obligations.oblige symbolic_state circular.location (Circular_proof circular.proof)
    (Logic.Boolean false)
