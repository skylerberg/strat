type target =
  | Definition of Path.t
  | Module of { module_ : Path.module_; imported : Path.module_ option }

type occurrence = { span : Source.Definition_span.t; target : target }

let find_declared_name (definition : Resolve.Definition_tree.t) : Syntax.name option =
  match definition.kind with
  | Function { signature = { name = Plain_name name | Member_name (_, name); _ }; _ }
  | Method { signature = { name; _ }; _ }
  | Constant { name = Plain_name name | Member_name (_, name); _ }
  | Type_definition { name; _ }
  | Trait { name; _ }
  | Capability { name; _ }
  | Theorem { name; _ } ->
      Some name
  | Impl _ | Test _ | Law_proof _ | Method_error _ | Definition_error _ -> None

let list_member_targets (tables : Infer.tables) (definition : Resolve.Definition_tree.t) =
  let members = ref [] in
  let add (name : Syntax.name) path = members := (name, path) :: !members in
  let find_at table id = if id < Array.length table then table.(id) else None in
  Resolve.Definition_tree.walk
    {
      Syntax_walk.ignore_all with
      expression =
        (fun expression ->
          match expression.kind with
          | Call ({ kind = Member (_, name); _ }, _) -> (
              match find_at tables.callees expression.id with
              | Some ((Method _ | Member_constant _) as path) -> add name path
              | _ -> ())
          | Member (_, name) -> (
              match find_at tables.resolutions expression.id with
              | Some (Global { path = (Method _ | Member_constant _) as path; _ }) -> add name path
              | _ -> ())
          | _ -> ());
    }
    definition;
  !members

let list_named_members tables definition =
  List.sort_uniq Path.compare (List.map snd (list_member_targets tables definition))

let list_occurrences ~(path : Path.t) (spans : Source.Definition_span.t array)
    (definition : Resolve.Definition_tree.t) (resolved : Resolve.resolved)
    (tables : Infer.tables option) =
  let make_occurrence span target = { span; target } in
  let resolved_names =
    List.concat_map
      (fun (name : Syntax.name) ->
        match if name.id < Array.length resolved.names then resolved.names.(name.id) else None with
        | Some (Definition (_, path)) -> [ make_occurrence spans.(name.id) (Definition path) ]
        | Some (Module { module_; imported; last_name }) ->
            [
              make_occurrence
                (Source.Definition_span.make spans.(name.id).start spans.(last_name.id).stop)
                (Module { module_; imported });
            ]
        | _ -> [])
      (Resolve.Definition_tree.collect_names spans definition)
  in
  let declared =
    match find_declared_name definition with
    | Some name -> [ make_occurrence spans.(name.id) (Definition path) ]
    | None -> []
  in
  let members =
    match tables with
    | Some tables ->
        List.map
          (fun ((name : Syntax.name), path) -> make_occurrence spans.(name.id) (Definition path))
          (list_member_targets tables definition)
    | None -> []
  in
  List.sort
    (fun left right -> compare left.span.start right.span.start)
    (declared @ resolved_names @ members)

let list_uses ~(resolve_module : Syntax.path -> Path.module_) (uses : Syntax.path list)
    (positions : Syntax.unit_positions list) =
  List.map2
    (fun (path : Syntax.path) (unit_positions : Syntax.unit_positions) ->
      let first = match path.modules with first :: _ -> first | [] -> path.last in
      ( resolve_module path,
        Source.Definition_span.to_file ~base:unit_positions.base
          (Source.Definition_span.make unit_positions.spans.(first.id).start
             unit_positions.spans.(path.last.id).stop) ))
    uses positions

let is_named_by (definition : Path.t) target =
  match target with Definition path -> Path.equal path definition | Module _ -> false
