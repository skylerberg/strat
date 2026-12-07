let is_restricted_module ~(from : Path.module_) (module_ : Path.module_) =
  module_ = Well_known.intrinsic_module && from.package <> Path.standard_package

let split_full_module ~visible_packages first rest : Path.module_ =
  match
    Path.split_module ~is_package:(fun package -> List.mem package visible_packages) (first :: rest)
  with
  | Some module_ -> module_
  | None -> Path.make_module ~package:[ first ] rest

let resolve_used_module ~visible_packages (path : Syntax.path) =
  let list_texts = List.map (fun (name : Syntax.name) -> name.text) in
  match path.modules with
  | [] -> split_full_module ~visible_packages path.last.text []
  | first :: rest ->
      split_full_module ~visible_packages first.text (list_texts rest @ [ path.last.text ])

type module_lookup =
  | Found_module of { module_ : Path.module_; imported : Path.module_ option }
  | Restricted_module
  | Ambiguous_module of Path.module_ * Path.module_
  | No_module
  | No_package

let lookup_module (symbols : Names.symbol_table) ~visible_packages ~(from : Path.module_) ~imports
    first rest =
  let imported = List.assoc_opt first imports in
  let through_import =
    Option.map
      (fun (module_ : Path.module_) : Path.module_ ->
        { module_ with modules = module_.modules @ rest })
      imported
  in
  let package = split_full_module ~visible_packages first rest in
  let exists (module_ : Path.module_) =
    List.mem module_.package visible_packages && symbols.module_exists module_
  in
  match through_import with
  | Some module_ when exists module_ && exists package && module_ <> package ->
      Ambiguous_module (module_, package)
  | Some module_ when exists module_ -> Found_module { module_; imported }
  | _ when exists package ->
      if is_restricted_module ~from package then Restricted_module
      else Found_module { module_ = package; imported = None }
  | None when not (List.mem package.package visible_packages) -> No_package
  | _ -> No_module

let find_bare_type (symbols : Names.symbol_table) ~(from : Path.module_) name =
  let find_type module_ =
    match symbols.find_entry module_ name with
    | Some (item : Names.entry) when Names.is_type_kind item.kind ->
        Some (item, (Top { module_; name } : Path.t))
    | _ -> None
  in
  match find_type from with
  | Some _ as declared -> declared
  | None -> (
      match Option.bind (Path.find_paired_module from) find_type with
      | Some _ as declared -> declared
      | None -> Option.bind (Prelude.find_type name) find_type)
