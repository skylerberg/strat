let make_call_edges_lookups (env : Env.t) : Mir.Call_edges.lookups =
  { interface = env.lookups.interface; mir = env.lookups.mir }

let classify_omitted (env : Env.t) (default : Path.t option) : Catalog.Prover.omitted option =
  match default with
  | Some (Path.Default { owner; name; _ }) -> (
      match Interface.Definition.find_interface env.lookups.interface owner with
      | Some (Type_interface _) -> Some (Omitted_field name)
      | _ -> Some (Omitted_argument name))
  | _ -> None

let make_dependency (env : Env.t) (dep : Mir.Call_edges.dependency) : Catalog.Prover.dependency =
  let kind : Catalog.Prover.dependency_kind =
    match dep.kind with Read -> Reads | Direct_call -> Calls | Passed _ -> Uses
  in
  { kind; path = dep.path; omitted = classify_omitted env dep.default }

let is_in_group group path = List.exists (Path.equal path) group

let check_constant (env : Env.t) (source : Env.source) (path : Path.t) (code : Mir.t) : Vc.block =
  let group = env.lookups.list_proof_group path in
  let dependencies =
    Mir.Call_edges.list_dependencies (make_call_edges_lookups env) Types.no_substitution code
  in
  List.concat_map
    (fun (dep : Mir.Call_edges.dependency) ->
      if not (is_in_group group dep.path) then []
      else
        let location = Env.locate env source dep.origin in
        Vc.assert_check
          (Vc.make_check location
             (Constant_cycle { cyclic = path; dependency = make_dependency env dep })
             (Logic.Boolean false)))
    dependencies

let check_instance_uses (env : Env.t) (source : Env.source) (path : Path.t) group : Vc.block =
  let uses = Mir.Call_edges.list_instance_uses (make_call_edges_lookups env) path in
  List.concat_map
    (fun ({ used; dependencies } : Mir.Call_edges.instance_use) ->
      match List.find_opt (is_in_group group) dependencies with
      | None -> []
      | Some dependency ->
          let location =
            match used.origin with
            | Some origin -> Env.locate env source origin
            | None -> Obligation.Whole_definition
          in
          Vc.assert_check
            (Vc.make_check location
               (Circular_proof (Circular_instance { type_ = used.type_; dependency; cyclic = path }))
               (Logic.Boolean false)))
    uses

let check_assumed_laws (env : Env.t) (source : Env.source) (path : Path.t) ~require_callee group :
    Vc.block =
  let laws = Mir.Call_edges.list_assumed_laws (make_call_edges_lookups env) path in
  List.concat_map
    (fun (assumed : Mir.Call_edges.assumed_laws) ->
      if
        (require_callee && not assumed.is_assumed_by_the_callee)
        || not (is_in_group group assumed.impl)
      then []
      else
        let location =
          match assumed.origin with
          | Some origin -> Env.locate env source origin
          | None -> Obligation.Whole_definition
        in
        Vc.assert_check
          (Vc.make_check location
             (Circular_proof (Circular_laws { trait = assumed.trait; type_ = assumed.type_ }))
             (Logic.Boolean false)))
    laws

let check_function (env : Env.t) (source : Env.source) (path : Path.t) : Vc.block =
  let group = env.lookups.list_proof_group path in
  let recursion_group = env.lookups.list_recursion_group path in
  let is_terminating_recursion dep_path =
    is_in_group recursion_group dep_path
    && (env.lookups.find_termination path).calls_without_decrease = []
  in
  let lookups = make_call_edges_lookups env in
  let own_contract =
    List.concat_map
      (fun (dep : Mir.Call_edges.dependency) ->
        if (not (is_in_group group dep.path)) || is_terminating_recursion dep.path then []
        else
          let location = Env.locate env source dep.origin in
          Vc.assert_check
            (Vc.make_check location
               (Circular_proof
                  (Circular_contract { cyclic = path; dependency = make_dependency env dep }))
               (Logic.Boolean false)))
      (Mir.Call_edges.list_contract_dependencies lookups path)
  in
  let inherited_contract =
    List.concat_map
      (fun (dep : Mir.Call_edges.dependency) ->
        if not (is_in_group group dep.path) then []
        else
          let location = Env.locate env source dep.origin in
          Vc.assert_check
            (Vc.make_check location
               (Circular_proof
                  (Circular_inherited_contract
                     { cyclic = path; dependency = make_dependency env dep }))
               (Logic.Boolean false)))
      (Mir.Call_edges.list_inherited_contract_dependencies lookups path)
  in
  let instances = check_instance_uses env source path group in
  let laws = check_assumed_laws env source path ~require_callee:true group in
  own_contract @ inherited_contract @ instances @ laws

let check_type (env : Env.t) (source : Env.source) (path : Path.t) (ty : Types.ty) : Vc.block =
  let group = env.lookups.list_proof_group path in
  let lookups = make_call_edges_lookups env in
  let check_deps clause deps =
    List.concat_map
      (fun (dep : Mir.Call_edges.dependency) ->
        if not (is_in_group group dep.path) then []
        else
          let location = Env.locate env source dep.origin in
          Vc.assert_check
            (Vc.make_check location
               (Circular_proof
                  (Circular_clause { clause; type_ = ty; dependency = make_dependency env dep }))
               (Logic.Boolean false)))
      deps
  in
  check_deps Invariant_clause (Mir.Call_edges.list_invariant_dependencies lookups path)
  @ check_deps Potential_clause (Mir.Call_edges.list_potential_dependencies lookups path)
  @ check_instance_uses env source path group
  @ check_assumed_laws env source path ~require_callee:true group

let check_law_proof (env : Env.t) (source : Env.source) (path : Path.t) : Vc.block =
  let group = env.lookups.list_proof_group path in
  check_instance_uses env source path group
  @ check_assumed_laws env source path ~require_callee:false group
