let parse (file : Path.file) text =
  let tree, diagnostics = Parser.parse_source (Source.create ~path:(Path.show_file file) text) in
  (tree, List.map (fun diagnostic -> Renderer.Syntax diagnostic) diagnostics)

let invalidate_exports (database : Tracker.t) = database.exports := None
let invalidate_module (database : Tracker.t) module_id = Hashtbl.remove database.front_end module_id

let invalidate_packages (database : Tracker.t) packages =
  if packages <> [] then begin
    invalidate_exports database;
    let to_remove =
      Hashtbl.fold
        (fun module_id (data : Tracker.module_front_end) ids ->
          match data.files with
          | (file, _) :: _ when List.mem file.module_.package packages -> module_id :: ids
          | _ -> ids)
        database.front_end []
    in
    List.iter (Hashtbl.remove database.front_end) to_remove
  end

let list_all_packages (database : Tracker.t) =
  List.sort_uniq Path.compare_package
    (Store.list_project database.store
    @ List.concat_map
        (fun path ->
          match Store.locate_attached database.store path with
          | Some schema ->
              List.filter_map Path.parse_package (Store.list_packages database.store schema)
          | None -> [])
        (Store.list_attached database.store))

let load_all_exports (database : Tracker.t) =
  match !(database.exports) with
  | Some snapshot -> snapshot
  | None ->
      let packages = list_all_packages database in
      let schemas =
        List.sort_uniq compare (List.map (Store.locate_schema database.store) packages)
      in
      let module_by_id = Hashtbl.create 64 in
      let modules = ref [] in
      List.iter
        (fun schema ->
          List.iter
            (fun (module_id, key) ->
              let module_ : Path.module_ = Marshal.from_string key 0 in
              if List.mem module_.package packages then begin
                Hashtbl.replace module_by_id module_id module_;
                modules := module_ :: !modules
              end)
            (Store.list_schema_modules database.store schema))
        schemas;
      if List.mem Well_known.intrinsic_module.package packages then
        Hashtbl.replace module_by_id
          (Ids.of_module Well_known.intrinsic_module)
          Well_known.intrinsic_module;
      let entries_by_module = Hashtbl.create 64 in
      List.iter
        (fun schema ->
          List.iter
            (fun (entry : Store.entry) ->
              match Hashtbl.find_opt module_by_id entry.module_ with
              | Some module_ ->
                  let decoded = Declarations.decode_entry entry in
                  begin match Hashtbl.find_opt entries_by_module module_ with
                  | Some bucket -> bucket := decoded :: !bucket
                  | None -> Hashtbl.replace entries_by_module module_ (ref [ decoded ])
                  end
              | None -> ())
            (Store.list_schema_entries database.store schema))
        schemas;
      let entries =
        Hashtbl.fold
          (fun module_ bucket groups -> (module_, List.rev !bucket) :: groups)
          entries_by_module []
      in
      let snapshot = (packages, Resolve.Exports.of_entries ~modules:!modules ~entries) in
      database.exports := Some snapshot;
      snapshot

let load_dependencies_by_package (database : Tracker.t) packages =
  let dependencies = Hashtbl.create (max 4 (List.length packages)) in
  List.iter
    (fun (row : Store.dependency) ->
      match (Path.parse_package row.package, Path.parse_package row.dependency) with
      | Some package, Some dependency -> Hashtbl.add dependencies package dependency
      | _ -> ())
    (Store.list_dependencies_by_packages database.store Main
       ~packages:(List.map Path.show_package (List.sort_uniq Path.compare_package packages)));
  dependencies

let visible_packages_of dependencies package =
  List.sort_uniq Path.compare_package
    (package :: Path.standard_package :: List.rev (Hashtbl.find_all dependencies package))

let outcome_of_section = function
  | Some (Ok ({ resolved; _ } : Resolve.resolution)) -> Tracker.Value resolved
  | Some (Error _) -> Tracker.Failed
  | None -> Tracker.Blocked

let build_module_data (declarations : Resolve.Namespace.module_declarations)
    (resolution : Resolve.module_resolution) : Tracker.module_front_end =
  let definitions = Hashtbl.create (max 8 (List.length resolution.definitions)) in
  List.iter
    (fun (item : Resolve.definition_resolution) ->
      let key = item.declared.declaration.key in
      let trait_header =
        match item.declared.declaration.kind with
        | Trait ->
            Some
              (match item.trait_header with
              | Some header -> Tracker.Value header
              | None -> Tracker.Blocked)
        | _ -> None
      in
      Hashtbl.replace definitions (Ids.of_key key)
        {
          Tracker.key;
          tree = item.declared.item.value;
          spans = item.declared.item.positions.spans;
          broken_parts = item.broken_parts;
          resolved =
            List.map (fun (section, outcome) -> (section, outcome_of_section outcome)) item.sections;
          trait_header;
        })
    resolution.definitions;
  { Tracker.files = declarations.imports; definitions }

let rec materialize_module ~visiting (database : Tracker.t) (module_ : Path.module_) =
  let module_id = Ids.of_module module_ in
  let schema = Store.locate_schema database.store module_.package in
  let files =
    List.map
      (fun (row : Store.file) ->
        let file = Declarations.decode_file row.key in
        let tree, diagnostics = parse file row.text in
        (file, tree, row.text, diagnostics <> []))
      (Store.list_files database.store schema (Of_module module_id))
  in
  let _, exports = load_all_exports database in
  let dependencies =
    List.filter_map
      (fun (row : Store.dependency) -> Path.parse_package row.dependency)
      (Store.list_dependencies database.store schema ~package:(Path.show_package module_.package))
  in
  let visible_packages =
    List.sort_uniq Path.compare_package (module_.package :: Path.standard_package :: dependencies)
  in
  let parsed = List.map (fun (file, tree, text, _) -> (file, tree, text)) files in
  let parse_error_files =
    List.filter_map (fun (file, _, _, has_errors) -> if has_errors then Some file else None) files
  in
  let declarations, _ = Resolve.Namespace.declare ~exports ~visible_packages parsed in
  let find_law_parameters (trait_path : Path.t) law =
    match trait_path with
    | Top { module_ = trait_module; _ } ->
        if trait_module = module_ then
          List.find_map
            (fun (declared : Resolve.Namespace.declared_definition) ->
              if
                declared.declaration.key.ordinal = 0
                && Path.equal declared.declaration.key.path trait_path
              then Resolve.find_law_parameters declared.item.value law
              else None)
            declarations.definitions
        else if List.mem trait_module visiting then None
        else
          let trait_key : Resolve.Names.key =
            { module_ = trait_module; path = trait_path; ordinal = 0 }
          in
          let (trait_module_data : Tracker.module_front_end) =
            require_module_inner ~visiting:(module_ :: visiting) ~allow_stale:false database
              trait_module
          in
          Option.bind
            (Hashtbl.find_opt trait_module_data.definitions (Ids.of_key trait_key))
            (fun (data : Tracker.definition_front_end) -> Resolve.find_law_parameters data.tree law)
    | _ -> None
  in
  let resolution =
    Resolve.resolve_module ~exports ~visible_packages ~dependencies ~parse_error_files
      ~find_law_parameters ~module_ declarations
  in
  let data = build_module_data declarations resolution in
  Hashtbl.replace database.front_end module_id data;
  data

and require_module_inner ~visiting ~allow_stale (database : Tracker.t) (module_ : Path.module_) =
  let module_id = Ids.of_module module_ in
  if
    (not allow_stale)
    && Store.locate_schema database.store module_.package = Main
    && Store.is_stale database.store ~stage:(Kind.rank_stage Resolve) ~id:module_id
  then
    match Hashtbl.find_opt database.bugs (Kind.rank_stage Resolve, module_id) with
    | Some bug -> raise (Compiler_bug.Bug bug)
    | None ->
        Compiler_bug.raise_bug ~stage:"Database"
          "a module's front-end is read while its Resolve unit is stale"
  else
    match Hashtbl.find_opt database.front_end module_id with
    | Some data -> data
    | None -> materialize_module ~visiting database module_

let require_definition ?(allow_stale = false) database (key : Resolve.Names.key) =
  let module_data = require_module_inner ~visiting:[] ~allow_stale database key.module_ in
  match Hashtbl.find_opt module_data.definitions (Ids.of_key key) with
  | Some data -> data
  | None ->
      Compiler_bug.raise_bug ~stage:"Database" "%s is not declared" (Resolve.Names.show_key key)

let read_definition database key = (require_definition database key).tree
let read_spans database ?allow_stale key = (require_definition ?allow_stale database key).spans
let list_broken_parts database key = (require_definition database key).broken_parts

let read_resolved database section key =
  match List.assoc_opt section (require_definition database key).resolved with
  | Some outcome -> outcome
  | None -> Tracker.Blocked

let find_trait_header database key = (require_definition database key).trait_header

let find_resolved_merged database key =
  match
    List.filter_map
      (fun section ->
        match read_resolved database section key with
        | Tracker.Value resolved -> Some resolved
        | Failed | Blocked -> None)
      Resolve.sections
  with
  | [] -> None
  | sections -> Some (Resolve.merge sections)

let list_module_imports database module_ =
  (require_module_inner ~visiting:[] ~allow_stale:false database module_).files
