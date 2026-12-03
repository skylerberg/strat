let is_public (lookups : Lookups.t) (module_ : Path.module_) name =
  match lookups.names.symbols.find_entry module_ name with
  | Some entry -> Names.is_public entry.visibility
  | None -> true

let is_declared_public (lookups : Lookups.t) path =
  match lookups.names.find_key path with
  | Some key -> Names.is_public (lookups.names.read_declaration key).visibility
  | None -> true

let rec is_visible_to_other_packages (lookups : Lookups.t) (path : Path.t) =
  match path with
  | Top { module_; name } -> module_ = Well_known.intrinsic_module || is_public lookups module_ name
  | Method { owner; _ } | Member_constant { owner; _ } ->
      is_visible_to_other_packages lookups owner && is_declared_public lookups path
  | Default { owner; _ } -> is_visible_to_other_packages lookups owner
  | Impl _ -> is_declared_public lookups path
  | Test _ | Law_proof _ -> true
  | Unresolved _ -> false

let is_called_from_other_packages (state : State.state) =
  Names.is_public (state.lookups.names.read_declaration state.key).visibility

let find_named_callee (state : State.state) id =
  match state.tables.elaborations.(id) with
  | Some
      ( Call { callee = Function { path; _ }; _ }
      | Specification_call (Callee_cost { callee = Function { path; _ }; _ }) ) ->
      Some path
  | Some (Specification_call (Callee_cost { callee = Trait_method { self_type; _ }; _ })) -> (
      match State.zonk state self_type with Named { path; _ } -> Some path | _ -> None)
  | _ -> None

let find_named_reference (state : State.state) id =
  match state.tables.resolutions.(id) with Some (Global { path; _ }) -> Some path | _ -> None

let find_field_read (state : State.state) id =
  match (state.resolved.names.(id), state.tables.resolutions.(id)) with
  | Some (Field field), _ | _, Some (Field_access { field; _ }) -> Some field
  | _ -> None

let list_nodes_within (state : State.state) ~clauses =
  List.filter
    (fun id -> List.exists (fun clause -> State.contains state ~outer:clause ~inner:id) clauses)
    (List.init (Array.length state.tables.elaborations) Fun.id)

let list_hidden_names (state : State.state) id =
  List.filter_map
    (function
      | Some path when not (is_visible_to_other_packages state.lookups path) -> Some path
      | Some _ | None -> None)
    [ find_named_callee state id; find_named_reference state id ]

let check_clauses (state : State.state) (name : Syntax.name) clauses =
  let requires_and_costs =
    List.filter_map
      (fun (clause : Syntax.clause) ->
        match clause.kind with
        | Requires _ | Cost _ -> Some clause.id
        | Ensures _ | Uses _ | Decreases _ | Modifies _ | Clause_error -> None)
      clauses
  in
  if is_called_from_other_packages state && requires_and_costs <> [] then
    List.iter
      (fun id ->
        List.iter
          (fun hidden ->
            State.report state
              (Hidden_in_public_clause { at = Written id; name = name.text; hidden }))
          (list_hidden_names state id))
      (list_nodes_within state ~clauses:requires_and_costs)

let list_destructured_fields (state : State.state) id =
  let fields_of type_ fields =
    match State.zonk state type_ with
    | Types.Named { path; _ } when Path.equal path state.key.path -> List.map fst fields
    | _ -> []
  in
  match state.tables.patterns.(id) with
  | Some (Variant_pattern { type_; fields; _ } | Record_pattern { type_; fields }) ->
      fields_of type_ fields
  | Some (Binding_pattern _ | Constant_pattern _ | Literal_pattern _) | None -> []

let check_potential_bound (state : State.state) (clause : Syntax.type_clause) =
  List.iter
    (fun id ->
      List.iter
        (fun field -> State.report state (Field_in_potential_bound { at = Written id; field }))
        (Option.to_list (find_field_read state id) @ list_destructured_fields state id);
      List.iter
        (fun hidden -> State.report state (Hidden_in_potential_bound { at = Written id; hidden }))
        (list_hidden_names state id))
    (list_nodes_within state ~clauses:[ clause.id ])

let check (state : State.state) =
  match state.definition.kind with
  | Syntax.Function { signature; _ } | Method_declaration signature ->
      check_clauses state (Names.extract_signature_name signature) signature.clauses
  | Theorem { name; clauses; _ } -> check_clauses state name clauses
  | Type_definition { clauses; _ } ->
      List.iter
        (fun (clause : Syntax.type_clause) ->
          match clause.kind with
          | Potential_bound _ -> check_potential_bound state clause
          | Type_invariant _ | Derives _ | Potential _ -> ())
        clauses
  | _ -> ()
