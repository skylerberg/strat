type unit_id = Of_definition | Of_path

type definition_stage = {
  stage : Kind.stage;
  unit_id : unit_id;
  applies : Store.definition -> bool;
  run : Tracker.t -> Store.definition -> unit;
}

let reads = Kind.encode_markers [ Reads ]
let file_stages : Kind.stage list = [ Parse ]
let references = Kind.encode_markers [ References ]

let parse (file : Path.file) text =
  Parser.parse_source (Source.create ~path:(Path.show_file file) text)

let parse_with_diagnostics file text =
  let tree, diagnostics = parse file text in
  (tree, List.map (fun diagnostic -> Renderer.Syntax diagnostic) diagnostics)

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

let load_exports (database : Tracker.t) packages =
  let packages = List.sort_uniq Path.compare_package packages in
  let schemas = List.sort_uniq compare (List.map (Store.locate_schema database.store) packages) in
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
  Resolve.Exports.of_entries ~modules:!modules ~entries

let load_all_exports database =
  let packages = list_all_packages database in
  (packages, load_exports database packages)

let load_dependencies_and_exports database packages =
  let packages = List.sort_uniq Path.compare_package packages in
  let dependencies = load_dependencies_by_package database packages in
  let all_visible =
    List.sort_uniq Path.compare_package
      (List.concat_map (visible_packages_of dependencies) packages)
  in
  (dependencies, load_exports database all_visible)

let load_modules_by_id (database : Tracker.t) ids =
  let modules_by_id = Hashtbl.create (List.length ids) in
  List.iter
    (fun (id, key) -> Hashtbl.replace modules_by_id id (Marshal.from_string key 0 : Path.module_))
    (Store.list_module_keys_by_id database.store ~ids);
  modules_by_id

let list_packages_of_modules modules_by_id ids =
  List.filter_map
    (fun id ->
      Option.map
        (fun (module_ : Path.module_) -> module_.package)
        (Hashtbl.find_opt modules_by_id id))
    ids

let replace_entries_batch (database : Tracker.t) updates =
  match updates with
  | [] -> []
  | updates ->
      let files = List.map (fun (source, _, _, _) -> source) updates in
      let before_by_file = Hashtbl.create (List.length updates) in
      List.iter
        (fun (entry : Store.entry) ->
          match Hashtbl.find_opt before_by_file entry.file with
          | Some bucket -> bucket := entry :: !bucket
          | None -> Hashtbl.replace before_by_file entry.file (ref [ entry ]))
        (Store.list_file_entries database.store ~files);
      let changed_files = ref [] in
      let changed_entries = ref [] in
      let changed_modules = ref [] in
      let statuses =
        List.map
          (fun (source, module_, file_name, entries) ->
            let encoded =
              List.mapi (Declarations.encode_entry ~source ~module_ ~file_name) entries
            in
            let before =
              match Hashtbl.find_opt before_by_file source with
              | Some bucket -> List.rev !bucket
              | None -> []
            in
            let is_changed = before <> encoded in
            if is_changed then begin
              changed_files := source :: !changed_files;
              changed_entries := List.rev_append encoded !changed_entries;
              changed_modules := Ids.of_module module_ :: !changed_modules
            end;
            (source, is_changed))
          updates
      in
      if !changed_files <> [] then begin
        Store.replace_file_entries database.store ~files:!changed_files (List.rev !changed_entries);
        Tracker.mark_readers_of_all database
          (List.map
             (fun module_id -> (Kind.Lookup Entries, module_id, ""))
             (List.sort_uniq Int.compare !changed_modules))
      end;
      statuses

let replace_builtin_entries (database : Tracker.t) =
  let module_ = Well_known.intrinsic_module in
  let module_id = Ids.of_module module_ in
  match
    replace_entries_batch database [ (module_id, module_, "", Resolve.Namespace.builtin_entries) ]
  with
  | [ (_, true) ] ->
      Tracker.mark_readers database (Lookup Modules) (Ids.of_package module_.package) ""
  | _ -> ()

let drain_parse (database : Tracker.t) ?on_bug ~parsed_files ids =
  if ids <> [] then begin
    let files_by_id = Hashtbl.create (List.length ids) in
    List.iter
      (fun (row : Store.file) ->
        Hashtbl.replace files_by_id row.id (Declarations.decode_file row.key, row.text))
      (Store.list_files_by_id database.store ~ids);
    Tracker.run_batch database ?on_bug Parse ids
      ~compute:(fun id recorder ->
        let file, text =
          match Hashtbl.find_opt files_by_id id with
          | Some row -> row
          | None -> Compiler_bug.raise_bug ~stage:"Database" "a stale file has no row"
        in
        recorder.note Reads (Lookup Source) id "";
        let tree, diagnostics = parse_with_diagnostics file text in
        Option.iter (fun table -> Hashtbl.replace table id tree) parsed_files;
        (file, diagnostics, Resolve.Namespace.list_entries tree))
      ~commit:(fun results ->
        let diagnostic_changes =
          Tracker.replace_file_diagnostics_batch database Parse
            (List.map
               (fun (id, ((file : Path.file), diagnostics, _)) ->
                 (file.module_.package, id, diagnostics))
               results)
        in
        let entry_changes =
          replace_entries_batch database
            (List.map
               (fun (id, ((file : Path.file), _, entries)) ->
                 (id, file.module_, file.name, entries))
               results)
        in
        let modules_with_changed_diagnostics = ref [] in
        List.iter2
          (fun (id, ((file : Path.file), _, _)) ((_, is_diagnosed), (_, is_named)) ->
            if is_diagnosed then
              modules_with_changed_diagnostics :=
                Ids.of_module file.module_ :: !modules_with_changed_diagnostics;
            Tracker.report Parse id ~is_changed:(is_diagnosed || is_named))
          results
          (List.combine diagnostic_changes entry_changes);
        if !modules_with_changed_diagnostics <> [] then
          Store.mark_stale database.store ~stage:(Kind.rank_stage Resolve)
            ~ids:(List.sort_uniq Int.compare !modules_with_changed_diagnostics))
  end

let has_module_files (database : Tracker.t) module_id =
  Store.list_files database.store Main (Of_module module_id) <> []

let write_file (database : Tracker.t) ~package (file : Path.file) text =
  let id = Ids.of_file file and module_id = Ids.of_module file.module_ in
  let existed = has_module_files database module_id in
  let is_new = Option.is_none (Store.find_file database.store Main ~id) in
  Store.replace_file database.store
    { id; package; module_ = module_id; name = file.name; key = Ids.encode file; text };
  Store.replace_module database.store ~id:module_id ~package ~name:(Path.show_module file.module_)
    ~key:(Ids.encode file.module_);
  List.iter (fun stage -> Tracker.mark_stale database stage id) file_stages;
  Tracker.mark_stale database Declare module_id;
  Tracker.mark_readers database (Lookup Source) id "";
  if is_new then begin
    Tracker.mark_readers database (Lookup Files) module_id "";
    Tracker.mark_stale database Resolve module_id
  end;
  if not existed then
    Tracker.mark_readers database (Lookup Modules) (Ids.of_package file.module_.package) ""

let remove_file (database : Tracker.t) (file : Path.file) =
  let id = Ids.of_file file and module_id = Ids.of_module file.module_ in
  if Option.is_some (Store.find_file database.store Main ~id) then begin
    Store.remove_file database.store ~id;
    ignore (replace_entries_batch database [ (id, file.module_, file.name, []) ]);
    Store.replace_imports database.store ~file:id [];
    List.iter (fun stage -> Tracker.forget database stage id) file_stages;
    Tracker.mark_stale database Declare module_id;
    Tracker.mark_readers database (Lookup Source) id "";
    Tracker.mark_readers database (Lookup Files) module_id "";
    if not (has_module_files database module_id) then
      Tracker.mark_readers database (Lookup Modules) (Ids.of_package file.module_.package) ""
  end

let block compute = try compute () with Tracker.Reads_failed_fact -> (Tracker.Blocked, [])

let run_fact database stage fact (row : Store.definition) ~id compute =
  let outcome, diagnostics =
    Tracker.record database stage id (fun recorder -> block (fun () -> compute recorder))
  in
  ignore (Tracker.write database fact ~id (Some outcome));
  Tracker.replace_definition_diagnostics database stage
    ~package:(Declarations.decode_key row.key).module_.package ~definition:id diagnostics

let run_constant_value database (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  run_fact database Evaluate_constant Facts.constant_value row ~id:row.path (fun recorder ->
      ( Value
          (Interface.Constants.evaluate_constant
             (Lookups.make_interface database recorder ~is_checked:false)
             key.path),
        [] ))

let run_header database (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  run_fact database Elaborate_header Facts.header row ~id:row.id (fun recorder ->
      match
        Interface.Elaborator.elaborate_header
          (Lookups.make_interface database recorder ~is_checked:false)
          key
      with
      | Ok header -> (Value header, [])
      | Error [] -> (Blocked, [])
      | Error descriptions -> (Failed, descriptions))

let run_elaborate database (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  run_fact database Elaborate Facts.elaborated row ~id:row.id (fun recorder ->
      let elaborated =
        Interface.Elaborator.elaborate_definition
          (Lookups.make_interface database recorder ~is_checked:false)
          key
      in
      match (elaborated.diagnostics, elaborated.interface) with
      | [], Error_interface _ -> (Blocked, [])
      | [], _ -> (Value elaborated, [])
      | descriptions, _ -> (Failed, descriptions))

let run_derive_interface database (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  run_fact database Derive_interface Facts.derived_interface row ~id:row.path (fun recorder ->
      match key.path with
      | Derived { type_; trait } -> (
          match
            Interface.Impls.derive_interface
              (Lookups.make_interface database recorder ~is_checked:false)
              ~type_ ~trait
          with
          | Some interface -> (Value interface, [])
          | None -> (Blocked, []))
      | _ -> Compiler_bug.raise_bug ~stage:"Database" "%s is no derived impl" (Path.show key.path))

let find_type_interface lookups path =
  try Interface.Definition.find_type_interface lookups path with Tracker.Reads_failed_fact -> None

let run_type_facts (database : Tracker.t) paths =
  let facts =
    Tracker.record_group database Compute_type_facts (List.map Ids.of_path paths)
      ~own:[ Type_facts ] (fun recorder ->
        let lookups = Lookups.make_interface database recorder ~is_checked:false in
        let interfaces = List.map (fun path -> (path, find_type_interface lookups path)) paths in
        if List.for_all (fun (_, interface) -> Option.is_some interface) interfaces then
          try
            Some
              (Interface.Properties.compute_component_facts lookups
                 (List.filter_map
                    (fun (path, interface) ->
                      Option.map (fun interface -> (path, interface)) interface)
                    interfaces))
          with Tracker.Reads_failed_fact -> None
        else None)
  in
  List.iter
    (fun path ->
      let outcome : _ Tracker.outcome =
        match facts with
        | Some facts -> (
            match List.assoc_opt path facts with
            | Some facts -> Value facts
            | None ->
                Compiler_bug.raise_bug ~stage:"Database" "the type facts of a component omit %s"
                  (Path.show path))
        | None -> Blocked
      in
      ignore (Tracker.write database Facts.type_facts ~id:(Ids.of_path path) (Some outcome)))
    paths

let run_check_signature database (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  run_fact database Check_signature Facts.signature_check row ~id:row.id (fun recorder ->
      match
        Tracker.read database recorder Facts.elaborated.whole key.module_.package ~id:row.id
      with
      | Value _ -> (
          match
            Interface.Check.list_diagnostics
              (Lookups.make_interface database recorder ~is_checked:false)
              key
          with
          | [] -> (Value (), [])
          | descriptions -> (Failed, descriptions))
      | Failed | Blocked -> (Blocked, []))

let check_types check database recorder key : Infer.checked Tracker.outcome * _ =
  match check (Lookups.make_infer database recorder) key with
  | Ok (checked, warnings) -> (Value checked, warnings)
  | Error [] -> (Blocked, [])
  | Error descriptions -> (Failed, descriptions)

let run_check_contract database (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  run_fact database Check_contract Facts.contract row ~id:row.id (fun recorder ->
      match check_types Infer.check_contract database recorder key with
      | Value checked, diagnostics ->
          let type_interface =
            match checked.form.definition with
            | Type _ ->
                Interface.Definition.find_type_interface
                  (Lookups.make_interface database recorder ~is_checked:true)
                  key.path
            | Function _ | Trait _ | Constant _ | Test _ | Law_proof _ | Empty -> None
          in
          let mir = Mir.make_contract_part ?type_interface key.path checked.form in
          (Value { Facts.form = checked.form; mir }, diagnostics)
      | Failed, diagnostics -> (Failed, diagnostics)
      | Blocked, diagnostics -> (Blocked, diagnostics))

let is_checked_for_instantiation (row : Store.definition) =
  row.is_generic && row.ordinal = 0
  && match Declarations.decode_kind row.kind with Function | Method -> true | _ -> false

let run_check_body (database : Tracker.t) (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  let package = Ids.of_package key.module_.package in
  let outcome, diagnostics =
    Tracker.record database Check_body row.id (fun recorder ->
        block (fun () ->
            let outcome, diagnostics = check_types Infer.check_body database recorder key in
            match outcome with
            | Value checked ->
                let interface_lookups = Lookups.make_interface database recorder ~is_checked:true in
                let definition = interface_lookups.names.read_definition key in
                List.iter
                  (fun used ->
                    recorder.note References (Entity Package) package (Path.show_package used))
                  checked.used_packages;
                List.iter
                  (fun path -> recorder.note References (Entity Definition) (Ids.of_path path) "")
                  (Package_checks.list_uses checked.form
                  @ Inspect.References.list_named_members checked.tables definition);
                if is_checked_for_instantiation row then
                  List.iter
                    (fun (callee, grows) ->
                      let note marker =
                        recorder.note marker (Entity Definition) (Ids.of_path callee) ""
                      in
                      note Instantiates;
                      if grows then note Grows)
                    (Package_checks.list_instantiations key checked.form);
                let interface = interface_lookups.read_interface key in
                let mir = Mir.make_body_part ~interface checked.form in
                let usage_diagnostics =
                  try
                    let resolved =
                      Resolve.merge
                        (List.map
                           (fun section -> interface_lookups.read_resolved section key)
                           Resolve.sections)
                    in
                    Usage.check interface_lookups key ~definition ~resolved ~tables:checked.tables
                      ~capability_uses:checked.capability_uses
                  with Tracker.Reads_failed_fact -> []
                in
                (Tracker.Value { Facts.checked; mir }, diagnostics @ usage_diagnostics)
            | Failed -> (Failed, diagnostics)
            | Blocked -> (Blocked, diagnostics)))
  in
  ignore (Tracker.write database Facts.body ~id:row.id (Some outcome));
  Tracker.replace_definition_diagnostics database Check_body ~package:key.module_.package
    ~definition:row.id diagnostics

let run_check_ownership database (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  run_fact database Check_ownership Facts.ownership row ~id:row.id (fun recorder ->
      let result = Ownership.check (Lookups.make_ownership database recorder) key in
      if List.exists Catalog.is_error result.diagnostics then (Failed, result.diagnostics)
      else (Value result.must_be_disjoint, result.diagnostics))

let run_generate_mir (database : Tracker.t) (row : Store.definition) =
  let path = (Declarations.decode_key row.key).path in
  let outcome =
    Tracker.record database Generate_mir row.path (fun recorder ->
        try
          Option.map
            (fun form : _ Tracker.outcome ->
              Value (Mir.make_body_part form, Mir.make_contract_part path form))
            (Infer.derive_form (Lookups.make_infer database recorder) path)
        with Tracker.Reads_failed_fact -> Some Blocked)
  in
  ignore (Tracker.write database Facts.generated_mir ~id:row.path outcome)

let run_list_calls database (row : Store.definition) =
  let path = (Declarations.decode_key row.key).path in
  run_fact database List_calls Facts.call_node row ~id:row.path (fun recorder ->
      let lookups = Lookups.make_call_edges database recorder in
      let callees = Mir.Call_edges.list_path_edges lookups path in
      let note marker target = recorder.note marker (Entity Definition) (Ids.of_path target) "" in
      List.iter (note Calls) callees;
      List.iter (note Assumes) (Mir.Call_edges.list_assumed_paths lookups path);
      (Value { Facts.callees; size_changes = Mir.Size_change.summarize lookups path }, []))

module Integer_node = struct
  type t = int

  let equal = Int.equal
  let hash = Hashtbl.hash
  let compare = Int.compare
end

let group_recursion (database : Tracker.t) ~is_node (rows : Store.definition list) =
  let rank = Kind.rank_stage Group_recursion in
  List.iter
    (fun package ->
      let package_name = Path.show_package package in
      let seeds =
        List.filter_map
          (fun (row : Store.definition) ->
            if row.package = package_name then Some row.path else None)
          rows
      in
      if seeds <> [] then begin
        let nodes = Store.list_cycle_nodes database.store Tracker.proof_graph ~seeds in
        let edges = Store.list_proof_edges database.store Tracker.proof_graph ~nodes in
        let group ~follows =
          let successors = Hashtbl.create 64 in
          List.iter
            (fun (edge : Store.proof_edge) ->
              if follows edge.markers then Hashtbl.add successors edge.source edge.target)
            edges;
          let members_of = Hashtbl.create 64 in
          List.iter
            (fun component ->
              match component with
              | [ single ] ->
                  if List.mem single (Hashtbl.find_all successors single) then
                    Hashtbl.replace members_of single component
              | members ->
                  List.iter (fun member -> Hashtbl.replace members_of member members) members)
            (Strongly_connected.list_components
               (module Integer_node)
               ~list_successors:(Hashtbl.find_all successors) nodes);
          members_of
        in
        let recursion_groups = group ~follows:(fun markers -> Kind.has_marker markers Calls)
        and proof_groups = group ~follows:(fun _ -> true) in
        let paths = Hashtbl.create 64 in
        List.iter
          (fun (id, key) -> Hashtbl.replace paths id (Declarations.decode_key key).path)
          (Store.list_keys_of_paths database.store
             ~paths:
               (List.sort_uniq Int.compare
                  (Hashtbl.fold (fun _ members ids -> members @ ids) proof_groups [])));
        let targets =
          List.sort_uniq Int.compare
            (seeds @ List.filter (fun node -> is_node ~package:package_name node) nodes)
        in
        Tracker.report_computed Group_recursion targets;
        let write fact groups node =
          ignore
            (Tracker.write database fact ~id:node
               (Option.map
                  (fun members : Path.t list Tracker.outcome ->
                    Value
                      (List.sort Path.compare (List.filter_map (Hashtbl.find_opt paths) members)))
                  (Hashtbl.find_opt groups node)))
        in
        let verdicts = Hashtbl.create 16 in
        let decide members =
          match Hashtbl.find_opt verdicts members with
          | Some decided -> decided
          | None ->
              let decided =
                Mir.Size_change.decide
                  (List.filter_map
                     (fun member ->
                       Option.map
                         (fun path ->
                           ( path,
                             match
                               Tracker.find database Tracker.untracked Facts.size_changes
                                 (Path.locate_package path) ~id:member
                             with
                             | Some (Value summary) -> summary
                             | Some (Failed | Blocked) | None ->
                                 { Mir.Size_change.sites = []; ranked_parameters = [] } ))
                         (Hashtbl.find_opt paths member))
                     members)
              in
              Hashtbl.replace verdicts members decided;
              decided
        in
        let write_termination node =
          ignore
            (Tracker.write database Facts.termination ~id:node
               (Option.bind (Hashtbl.find_opt recursion_groups node) (fun members ->
                    Option.bind (Hashtbl.find_opt paths node) (fun path ->
                        Option.map
                          (fun verdict : Mir.Size_change.verdict Tracker.outcome -> Value verdict)
                          (Option.map snd
                             (List.find_opt
                                (fun (member, _) -> Path.equal member path)
                                (decide members)))))))
        in
        List.iter
          (fun node ->
            ignore (Store.unmark_stale database.store ~stage:rank ~id:node);
            write Facts.recursion_group recursion_groups node;
            write Facts.proof_group proof_groups node;
            write_termination node)
          targets
      end)
    (Store.list_project database.store)

let replace_placed (database : Tracker.t) stage ~package ~unit placed =
  Tracker.report stage unit
    ~is_changed:(Tracker.replace_placed_diagnostics database stage ~package ~unit placed)

let check_package_units database stage ~unit checks =
  Tracker.record database stage unit (fun recorder ->
      let lookups = Lookups.make_package_checks database recorder in
      List.concat_map
        (fun check ->
          try
            List.map
              (fun ({ key; diagnostic } : Package_checks.placed) -> (Ids.of_key key, diagnostic))
              (Package_checks.run lookups check)
          with Tracker.Reads_failed_fact -> [])
        checks)

let check_package_unit database stage ~unit check =
  check_package_units database stage ~unit [ check ]

let run_definition_checks stage make_checks database (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  let package = key.module_.package in
  replace_placed database stage ~package ~unit:row.id
    (check_package_units database stage ~unit:row.id (make_checks key))

let run_definition_check stage make_check =
  run_definition_checks stage (fun key -> [ make_check key ])

let replace_classified (database : Tracker.t) stage classified =
  let placed_by_unit =
    List.map
      (fun ((key : Resolve.Names.key), unit, reported) ->
        let package = key.module_.package in
        (package, unit, Option.map (check_package_unit database stage ~unit) reported))
      classified
  in
  List.iter
    (fun (package, unit, placed) ->
      match placed with
      | Some placed -> replace_placed database stage ~package ~unit placed
      | None ->
          if Store.has_diagnostic database.store ~stage:(Kind.rank_stage stage) ~unit then
            Tracker.forget database stage unit)
    placed_by_unit

let classify_together (database : Tracker.t) classify (rows : Store.definition list) =
  classify
    (Lookups.make_package_checks database Tracker.untracked)
    (List.map Declarations.decode_declaration rows)

let classify_uses database rows =
  replace_classified database Check_unexported
    (List.map
       (fun ((declaration : Resolve.Names.declaration), (use : Package_checks.use)) ->
         ( declaration.key,
           Ids.of_path declaration.key.path,
           match use with
           | Unused _ -> Some (Package_checks.Unexported (declaration.key, use))
           | Used -> None ))
       (classify_together database Package_checks.classify_uses rows))

let find_growing_cycles database rows =
  replace_classified database Check_instantiation
    (List.map
       (fun ((key : Resolve.Names.key), grows_on_a_cycle) ->
         ( key,
           Ids.of_key key,
           if grows_on_a_cycle then Some (Package_checks.Instantiation key) else None ))
       (classify_together database Package_checks.find_growing_cycles rows))

let item_kind = Kind.rank_target (Entity Item)

let item_stages : Kind.stage list =
  [ Lower; Key_tests; Evaluate; Run_test; Render Development; Render Release ]

let item_graph : Store.item_graph =
  {
    lower_kind = Kind.rank_stage Lower;
    evaluate_kind = Kind.rank_stage Evaluate;
    item_kind;
    references = Kind.encode_markers [ References ];
    roots = Kind.encode_markers [ Roots ];
    rooting_stages =
      [ (Kind.rank_stage Declare, Module_unit); (Kind.rank_stage Prove, Definition_unit) ];
  }

let evaluation_graph =
  { item_graph with rooting_stages = [ (Kind.rank_stage Prove, Definition_unit) ] }

let ensure_item (database : Tracker.t) (item : Lowered.Item.t) =
  let id = Ids.of_item item in
  if
    Store.insert_item database.store
      {
        id;
        key = Ids.encode item;
        label = Lowered.Item.to_string item;
        definition = Option.map Ids.of_path (Lowered.Item.find_definition item);
      }
  then List.iter (fun stage -> Tracker.mark_stale database stage id) item_stages

let list_item_targets (database : Tracker.t) stage id =
  List.filter_map
    (fun (edge : Store.edge) -> if edge.target.kind = item_kind then Some edge.target.id else None)
    (Store.list_edges database.store Main ~source:(Tracker.locate_unit stage id))

let rec collect_items (database : Tracker.t) candidates =
  List.iter
    (fun id ->
      if
        Option.is_some (Store.find_item_key database.store ~id)
        && not (Store.is_item_live database.store item_graph ~item:id ~over:Every_edge)
      then begin
        let referenced = list_item_targets database Lower id in
        List.iter (fun stage -> Tracker.forget database stage id) item_stages;
        Store.remove_item database.store ~id;
        collect_items database referenced
      end)
    candidates

let follow_item_edges database ~items (changes : Store.edge_change list) =
  let items_by_id = Hashtbl.create 16 in
  List.iter (fun item -> Hashtbl.replace items_by_id (Ids.of_item item) item) items;
  collect_items database
    (List.filter_map
       (fun (change : Store.edge_change) ->
         if change.changed.kind <> item_kind then None
         else if change.after = 0 then Some change.changed.id
         else begin
           Option.iter (ensure_item database) (Hashtbl.find_opt items_by_id change.changed.id);
           None
         end)
       changes)

let read_host_system () =
  match Libc.host with
  | Ok system -> system
  | Error _ ->
      Compiler_bug.raise_bug ~stage:"Database"
        "code is lowered on a host that Stage0 does not build for"

let make_evaluation_root : Prover.Obligation.evaluation -> Lowered.Item.t = function
  | Constant_value path -> Lowered.Item.make_constant path
  | Assertion { definition; condition } -> Assertion { definition; condition }

let run_prove (database : Tracker.t) (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  let (outcome, roots, holes), changes =
    Tracker.record_observed database Prove row.id (fun recorder ->
        let lookups = Lookups.make_proof database recorder in
        match Prover.prove lookups key with
        | proof -> (
            let roots =
              if Result.is_ok Libc.host then
                List.map make_evaluation_root (Prover.list_evaluations proof)
              else []
            in
            List.iter (fun root -> recorder.note Roots (Entity Item) (Ids.of_item root) "") roots;
            ( Tracker.Value proof,
              roots,
              match proof with
              | Obligations outcome ->
                  List.map
                    (fun ((home : Resolve.Names.key), location) : Store.hole ->
                      { home = Ids.of_key home; location = Marshal.to_string location [] })
                    outcome.holes
              | Unsupported _ | Not_proven_here -> [] ))
        | exception Tracker.Reads_failed_fact -> (Blocked, [], []))
  in
  ignore (Tracker.write database Facts.proof ~id:row.id (Some outcome));
  Store.replace_holes database.store ~definition:row.id holes;
  follow_item_edges database ~items:roots changes

type posed_unit = { posed : Prover.posed; has_unfinished_run : bool }

let rec make_value : Lowered.static_value -> Prover.Obligation.value = function
  | Static_scalar (Bool holds) -> Boolean holds
  | Static_scalar (Integer (_, number)) -> Integer number
  | Static_scalar (Character scalar) -> Integer (Z.of_int scalar)
  | Static_scalar (Float32 bits) -> Float (Int32.float_of_bits bits)
  | Static_scalar (Float64 bits) -> Float (Int64.float_of_bits bits)
  | Static_scalar _ ->
      Compiler_bug.raise_bug ~stage:"Database" "an evaluation gave a scalar that is no value"
  | Static_record fields -> Constructed { variant = None; fields = make_fields fields }
  | Static_variant (variant, fields) ->
      Constructed { variant = Some variant; fields = make_fields fields }
  | Static_array elements | Static_storage { elements; _ } ->
      Elements (List.map make_value elements)

and make_fields fields = List.map (fun (name, value) -> (name, make_value value)) fields

let find_run (database : Tracker.t) (recorder : Tracker.recorder) (lookups : Prover.Lookups.t)
    evaluation : Prover.Obligation.run option =
  let id = Ids.of_item (make_evaluation_root evaluation) in
  let find_settled view =
    Tracker.find_settled database recorder view (Lookups.locate_items database) ~id
  in
  recorder.note Reads (Fact Test_key) id "";
  match (find_settled Facts.lowered.whole, find_settled Facts.evaluation.whole) with
  | Some (Value (Ok (Folded (data, _)))), _ -> Some (Evaluated (make_value data.value))
  | Some (Value (Ok (Evaluate (_, ty)))), Some (Value (Ran encoded)) ->
      let env = Lowering.make_env (read_host_system ()) lookups.interface in
      Some (Evaluated (make_value (Lowering.Encoding.decode env ty encoded)))
  | _, Some (Value (Unfinished report)) -> Some (Unfinished report)
  | _, Some (Value (Stopped report)) -> Some (Failed report)
  | _, (Some (Value (Ran _) | Failed | Blocked) | None) -> None

let list_runs database recorder lookups proof =
  List.filter_map
    (fun evaluation ->
      Option.map (fun run -> (evaluation, run)) (find_run database recorder lookups evaluation))
    (Prover.list_evaluations proof)

let pose_unit (database : Tracker.t) (recorder : Tracker.recorder) (row : Store.definition) =
  let key = Declarations.decode_key row.key in
  match Tracker.find database recorder Facts.proof.whole key.module_.package ~id:row.id with
  | Some (Value proof) ->
      let lookups = Lookups.make_proof database recorder in
      let runs = list_runs database recorder lookups proof in
      Some
        {
          posed = Prover.pose ~runs proof;
          has_unfinished_run =
            List.exists
              (function
                | _, (Prover.Obligation.Unfinished _ | Failed _) -> true | _, Evaluated _ -> false)
              runs;
        }
  | Some (Failed | Blocked) | None -> None

type note = Kind.marker * Kind.target * int * string

type answered_unit = {
  unit : posed_unit option;
  notes : note list;
  answers : Solver.answer list;
  refutations : Solver.answer list;
  solver_runs : Store.solver_run list;
}

let hash_solver_input = Blake3.derive_key ~context:"truss 2026-11-25 solver input"

let list_distinct_solver_runs (solved : Solver.solved list) =
  let listed = Hashtbl.create 16 in
  List.concat_map
    (fun (solved : Solver.solved) ->
      List.filter_map
        (fun (run : Solver.run) : Store.solver_run option ->
          let input_hash = hash_solver_input run.input in
          if Hashtbl.mem listed input_hash then None
          else begin
            Hashtbl.replace listed input_hash ();
            Some { input_hash; output = run.output }
          end)
        solved.runs)
    solved

let split_by_counts counts values =
  let remaining = ref values in
  List.map
    (fun count ->
      let own = List.take count !remaining in
      remaining := List.drop count !remaining;
      own)
    counts

let solve_units (database : Tracker.t) solver (rows : Store.definition list) =
  let posed =
    List.map
      (fun (row : Store.definition) ->
        let notes = ref [] in
        let recorder : Tracker.recorder =
          { note = (fun marker target id name -> notes := (marker, target, id, name) :: !notes) }
        in
        match pose_unit database recorder row with
        | unit -> (row.id, Ok (unit, List.rev !notes))
        | exception ((Compiler_bug.Bug _ | Interface.Properties.Recursion_limit _) as raised) ->
            (row.id, Error raised))
      rows
  in
  let list_of_posed list_requests =
    List.map
      (fun (_, unit) ->
        match unit with
        | Ok (Some { posed; _ }, _) -> list_requests posed
        | Ok (None, _) | Error _ -> [])
      posed
  in
  let outputs = Hashtbl.create 64 in
  List.iter
    (fun (row : Store.definition) ->
      List.iter
        (fun (run : Store.solver_run) -> Hashtbl.replace outputs run.input_hash run.output)
        (Store.list_solver_runs database.store ~definition:row.id))
    rows;
  let find_output input = Hashtbl.find_opt outputs (hash_solver_input input) in
  let solve_each requests =
    split_by_counts (List.map List.length requests)
      (Solver.solve_all ~find_output solver (List.concat requests))
  in
  let list_answers = List.map (fun (solved : Solver.solved) -> solved.answer) in
  let solved_requests = solve_each (list_of_posed Prover.list_requests) in
  let solved_refutations =
    solve_each
      (List.map2
         (fun (_, unit) solved ->
           match unit with
           | Ok (Some { posed; _ }, _) ->
               Prover.list_refutation_requests posed (list_answers solved)
           | Ok (None, _) | Error _ -> [])
         posed solved_requests)
  in
  let answered = Hashtbl.create (List.length rows) in
  List.iter2
    (fun (id, unit) (requests, refutations) ->
      Hashtbl.replace answered id
        (Result.map
           (fun (unit, notes) ->
             {
               unit;
               notes;
               answers = list_answers requests;
               refutations = list_answers refutations;
               solver_runs = list_distinct_solver_runs (requests @ refutations);
             })
           unit))
    posed
    (List.combine solved_requests solved_refutations);
  answered

let run_decide (database : Tracker.t) answered (row : Store.definition) =
  let states, has_unfinished_run, solver_runs =
    Tracker.record database Decide row.id (fun recorder ->
        match Hashtbl.find answered row.id with
        | Error raised -> raise raised
        | Ok { unit; notes; answers; refutations; solver_runs } -> (
            List.iter (fun (marker, target, id, name) -> recorder.note marker target id name) notes;
            match unit with
            | Some { posed; has_unfinished_run } ->
                (Prover.list_states posed ~answers ~refutations, has_unfinished_run, solver_runs)
            | None -> ([], false, [])))
  in
  Store.replace_solver_runs database.store ~definition:row.id solver_runs;
  Tracker.report Decide row.id
    ~is_changed:
      (Store.replace_verdicts database.store ~definition:row.id
         (List.map
            (fun ({ site; is_proven; trusts_compiled_code; failure } : Prover.state) : Store.verdict
               ->
              {
                code = Diagnostic.Code.name (Catalog.describe (Prover site)).code;
                site = Marshal.to_string site [];
                is_proven;
                trusts_compiled_code;
                failure = Option.map (fun failure -> Marshal.to_string failure []) failure;
              })
            states));
  if has_unfinished_run then Tracker.mark_stale database Decide row.id

let read_item (database : Tracker.t) id : Lowered.Item.t =
  match Store.find_item_key database.store ~id with
  | Some key -> Marshal.from_string key 0
  | None -> Compiler_bug.raise_bug ~stage:"Database" "a stale item has no row"

let find_call_edges (database : Tracker.t) (recorder : Tracker.recorder) path =
  let node = Ids.of_path path in
  match Tracker.find database recorder Facts.callees (Path.locate_package path) ~id:node with
  | Some (Value callees) -> Some callees
  | Some (Failed | Blocked) -> Some []
  | None -> None

let run_find_aborts database (row : Store.definition) =
  let path = (Declarations.decode_key row.key).path in
  run_fact database Find_aborts Facts.aborts_outside_group row ~id:row.path (fun recorder ->
      let lookups = Lookups.make_call_edges database recorder in
      ignore
        (Tracker.find_value database recorder Facts.callees (Path.locate_package path) ~id:row.path);
      let has_aborting_callee () =
        let members =
          Option.value ~default:[]
            (Tracker.find_value database recorder Facts.recursion_group.whole
               (Path.locate_package path) ~id:row.path)
        in
        List.exists
          (fun callee ->
            (not (List.exists (Path.equal callee) members))
            && (not (Path.equal callee path))
            && Lookups.may_abort database recorder callee)
          (Mir.Call_edges.list_callees_that_run lookups path)
      in
      ( Value
          ((not (Mir.Call_edges.is_specification_only lookups path))
          && (Mir.Call_edges.has_abort_site lookups path || has_aborting_callee ())),
        [] ))

let write_lowered (database : Tracker.t) ~id outcome =
  if snd (Tracker.write_observed database Facts.lowered ~id (Some outcome)) then
    Tracker.mark_stale database Key_tests id

let supply_lowered (database : Tracker.t) item lowered =
  let id = Ids.of_item item and references = Lowering.list_references lowered in
  ensure_item database item;
  ignore (Store.unmark_stale database.store ~stage:(Kind.rank_stage Lower) ~id);
  let (), changes =
    Tracker.record_observed database Lower id (fun recorder ->
        List.iter
          (fun referenced -> recorder.note References (Entity Item) (Ids.of_item referenced) "")
          references)
  in
  write_lowered database ~id (Value (Ok lowered));
  follow_item_edges database ~items:references changes

let run_lower (database : Tracker.t) id =
  let item = read_item database id in
  let (outcome, references), changes =
    Tracker.record_observed database Lower id (fun recorder ->
        let lookups = Lookups.make_lowering database recorder in
        match Lowering.lower (read_host_system ()) lookups item with
        | Ok lowered as code ->
            Lowering.check_calls lookups.interface
              ~find_call_edges:(find_call_edges database recorder)
              item lowered;
            let references = Lowering.list_references lowered in
            List.iter
              (fun referenced -> recorder.note References (Entity Item) (Ids.of_item referenced) "")
              references;
            (Tracker.Value code, references)
        | Error _ as code -> (Value code, [])
        | exception Tracker.Reads_failed_fact -> (Blocked, [])
        | exception Lowering.Infinite_size _ -> (Failed, []))
  in
  write_lowered database ~id outcome;
  follow_item_edges database ~items:references changes;
  references

let run_key_tests (database : Tracker.t) ids =
  let items = List.map (fun id -> (id, read_item database id)) ids in
  let project = Lookups.locate_items database in
  let read view item =
    Tracker.read_value database Tracker.untracked view project ~id:(Ids.of_item item)
  in
  let outcome : _ Tracker.outcome =
    match
      Lowering.derive_test_keys ~read_lowered:(read Facts.lowered.whole)
        ~read_known_key:(read Facts.test_key.whole) (List.map snd items)
    with
    | keys -> Value keys
    | exception Tracker.Reads_failed_fact -> Blocked
  in
  Tracker.report_computed Key_tests ids;
  let rank = Kind.rank_stage Key_tests in
  let changed =
    List.filter
      (fun (id, item) ->
        let key : _ Tracker.outcome =
          match outcome with
          | Value (Ok keys) -> Value (Ok (List.assoc item keys))
          | Value (Error unbuildable) -> Value (Error unbuildable)
          | Failed | Blocked -> Blocked
        in
        snd (Tracker.write_observed database Facts.test_key ~id (Some key)))
      items
  in
  List.iter
    (fun (id, _) ->
      Store.mark_stage_of_sources_stale database.store
        ~target:(Tracker.locate (Entity Item) id "")
        ~source_kind:(Kind.rank_stage Lower) ~markers:references ~stage:rank)
    changed;
  if changed <> [] then
    List.iter (fun id -> ignore (Store.unmark_stale database.store ~stage:rank ~id)) ids

let render_unit (database : Tracker.t) recorder profile item =
  let project = Lookups.locate_items database in
  let find_lowered read =
    match Tracker.find database recorder Facts.lowered.whole project ~id:(Ids.of_item read) with
    | Some (Value (Ok lowered)) -> Some lowered
    | Some (Value (Error _) | Failed | Blocked) | None -> None
  in
  let interface = Lookups.make_interface database recorder ~is_checked:true in
  Option.map
    (Lowering.render_unit (read_host_system ()) interface
       ~source:(Lookups.make_source database recorder)
       profile
       ~read_source:(Lookups.read_source database recorder)
       ~is_worked_on:(Lookups.is_worked_on database) ~find_lowered)
    (match find_lowered item with
    | Some (Compiled fragment | Folded (_, fragment)) -> Some fragment
    | Some (Evaluate (_, ty)) -> (
        match
          Tracker.find database recorder Facts.evaluation.whole project ~id:(Ids.of_item item)
        with
        | Some (Value (Ran encoded)) ->
            Some
              (Lowering.make_data
                 (Lowering.make_env (read_host_system ()) interface)
                 item ty encoded)
        | Some (Value (Unfinished _ | Stopped _) | Failed | Blocked) | None -> None)
    | None -> None)

let record_evaluation (database : Tracker.t) item (result : Lowering.evaluation) =
  let id = Ids.of_item item in
  Tracker.record database Evaluate id (fun recorder ->
      match
        ( Tracker.read database recorder Facts.lowered.whole (Lookups.locate_items database) ~id,
          result )
      with
      | Value (Ok (Evaluate (evaluator, ty))), Ran encoded ->
          recorder.note Reads (Fact Test_key) (Ids.of_item evaluator) "";
          let env =
            Lowering.make_env (read_host_system ())
              (Lookups.make_interface database recorder ~is_checked:true)
          in
          List.iter
            (fun referenced -> recorder.note References (Entity Item) (Ids.of_item referenced) "")
            (Lowering.list_references (Compiled (Lowering.make_data env item ty encoded)))
      | Value (Ok (Evaluate (evaluator, _))), (Unfinished _ | Stopped _) ->
          recorder.note Reads (Fact Test_key) (Ids.of_item evaluator) ""
      | (Value (Ok (Compiled _ | Folded _) | Error _) | Failed | Blocked), _ -> ());
  ignore (Tracker.write database Facts.evaluation ~id (Some (Value result)));
  ignore (Store.unmark_stale database.store ~stage:(Kind.rank_stage Evaluate) ~id)

let record_test_run (database : Tracker.t) item (pass : Lowering.test_pass option) =
  let id = Ids.of_item item in
  match pass with
  | None -> Tracker.forget database Run_test id
  | Some pass ->
      Tracker.record database Run_test id (fun recorder ->
          recorder.note Reads (Fact Test_key) id "");
      ignore (Tracker.write database Facts.test_run ~id (Some (Value pass)));
      ignore (Store.unmark_stale database.store ~stage:(Kind.rank_stage Run_test) ~id)

let run_render profile (database : Tracker.t) id =
  let item = read_item database id in
  let text =
    Tracker.record database (Render profile) id (fun recorder ->
        match render_unit database recorder profile item with
        | text -> Option.map (fun text -> Tracker.Value text) text
        | exception Tracker.Reads_failed_fact -> Some Blocked)
  in
  let text_hash =
    Option.map
      (function
        | Tracker.Value text -> Tracker.Value (C_compiler.hash_text text)
        | (Failed | Blocked) as outcome -> outcome)
      text
  in
  ignore (Tracker.write database (Facts.unit profile) ~id text_hash);
  ignore (Tracker.write database (Facts.unit_text profile) ~id text)

let list_linked (database : Tracker.t) profile ~roots =
  Store.list_linked database.store item_graph ~profile:(Facts.rank_profile profile)
    ~unit_kind:(Kind.rank_stage (Render profile))
    ~roots:(List.map Ids.of_item roots)

let decode_kind (row : Store.definition) = Declarations.decode_kind row.kind
let is_written (row : Store.definition) = row.origin = Declarations.written_origin
let is_proven_definition = is_written
let is_first (row : Store.definition) = row.ordinal = 0

let has_call_node (row : Store.definition) =
  (is_written row && is_first row)
  || row.origin = Declarations.inherited_method_origin
  || row.origin = Declarations.derived_impl_origin
  || row.origin = Declarations.derived_method_origin

let definition_stages =
  [
    {
      stage = Evaluate_constant;
      unit_id = Of_path;
      applies =
        (fun row ->
          is_written row && is_first row
          && match decode_kind row with Constant | Member_constant -> true | _ -> false);
      run = run_constant_value;
    };
    {
      stage = Elaborate_header;
      unit_id = Of_definition;
      applies =
        (fun row ->
          is_written row
          && match decode_kind row with Trait | Impl | Capability -> true | _ -> false);
      run = run_header;
    };
    { stage = Elaborate; unit_id = Of_definition; applies = is_written; run = run_elaborate };
    {
      stage = Derive_interface;
      unit_id = Of_path;
      applies = (fun row -> row.origin = Declarations.derived_impl_origin);
      run = run_derive_interface;
    };
    {
      stage = Compute_type_facts;
      unit_id = Of_path;
      applies = (fun row -> is_written row && is_first row && decode_kind row = Type);
      run = (fun database row -> run_type_facts database [ (Declarations.decode_key row.key).path ]);
    };
    {
      stage = Check_signature;
      unit_id = Of_definition;
      applies = is_written;
      run = run_check_signature;
    };
    {
      stage = Check_contract;
      unit_id = Of_definition;
      applies = is_written;
      run = run_check_contract;
    };
    { stage = Check_body; unit_id = Of_definition; applies = is_written; run = run_check_body };
    {
      stage = Generate_mir;
      unit_id = Of_path;
      applies = (fun row -> row.origin = Declarations.derived_method_origin);
      run = run_generate_mir;
    };
    { stage = List_calls; unit_id = Of_path; applies = has_call_node; run = run_list_calls };
    {
      stage = Group_recursion;
      unit_id = Of_path;
      applies = has_call_node;
      run =
        (fun database row -> group_recursion database ~is_node:(fun ~package:_ _ -> false) [ row ]);
    };
    { stage = Find_aborts; unit_id = Of_path; applies = has_call_node; run = run_find_aborts };
    {
      stage = Check_ownership;
      unit_id = Of_definition;
      applies = is_written;
      run = run_check_ownership;
    };
    {
      stage = Check_impl;
      unit_id = Of_definition;
      applies = (fun row -> is_written row && is_first row && decode_kind row = Impl);
      run = run_definition_checks Check_impl (fun key -> [ Sealed key; Impl key ]);
    };
    {
      stage = Check_type;
      unit_id = Of_definition;
      applies = (fun row -> is_written row && is_first row && decode_kind row = Type);
      run = run_definition_check Check_type (fun key -> Type key);
    };
    {
      stage = Check_instantiation;
      unit_id = Of_definition;
      applies = (fun row -> is_written row && is_checked_for_instantiation row);
      run = (fun database row -> find_growing_cycles database [ row ]);
    };
    {
      stage = Check_test;
      unit_id = Of_definition;
      applies = (fun row -> is_written row && is_first row && decode_kind row = Test);
      run = run_definition_check Check_test (fun key -> Test key);
    };
    {
      stage = Check_unexported;
      unit_id = Of_path;
      applies =
        (fun row ->
          is_written row && is_first row
          &&
          match decode_kind row with
          | Function | Method | Constant | Member_constant -> true
          | _ -> false);
      run = (fun database row -> classify_uses database [ row ]);
    };
    { stage = Prove; unit_id = Of_definition; applies = is_proven_definition; run = run_prove };
  ]

let identify_unit recipe (row : Store.definition) =
  match recipe.unit_id with Of_definition -> row.id | Of_path -> row.path

let is_impl (row : Store.definition) =
  (is_written row && is_first row && decode_kind row = Impl)
  || row.origin = Declarations.derived_impl_origin

let is_synthesized_method (row : Store.definition) =
  row.origin = Declarations.inherited_method_origin
  || row.origin = Declarations.derived_method_origin

let list_synthesized_methods (database : Tracker.t) (impl : Store.definition) =
  List.filter is_synthesized_method
    (Store.list_definitions database.store Main (Of_container impl.id))

let rec forget_definition (database : Tracker.t) (row : Store.definition) =
  let evaluations = list_item_targets database Prove row.id in
  if is_written row then begin
    List.iter
      (fun section -> ignore (Tracker.write database (Facts.resolved section) ~id:row.id None))
      Resolve.sections;
    if decode_kind row = Trait then
      ignore (Tracker.write database Facts.trait_header ~id:row.id None)
  end;
  List.iter
    (fun recipe ->
      if recipe.applies row then Tracker.forget database recipe.stage (identify_unit recipe row))
    definition_stages;
  if is_proven_definition row then begin
    Tracker.forget database Decide row.id;
    Store.replace_holes database.store ~definition:row.id [];
    ignore (Store.replace_verdicts database.store ~definition:row.id []);
    Store.replace_solver_runs database.store ~definition:row.id []
  end;
  collect_items database evaluations;
  if is_impl row then begin
    List.iter
      (fun (synthesized : Store.definition) ->
        Store.remove_definition database.store ~id:synthesized.id;
        forget_definition database synthesized)
      (list_synthesized_methods database row);
    Tracker.forget database Synthesize row.id
  end

let create_units_batch (database : Tracker.t) rows =
  if rows <> [] then begin
    let by_stage = Hashtbl.create 32 in
    List.iter
      (fun (row : Store.definition) ->
        List.iter
          (fun recipe ->
            if recipe.applies row then Hashtbl.add by_stage recipe.stage (identify_unit recipe row))
          definition_stages;
        if is_proven_definition row then Hashtbl.add by_stage Decide row.id;
        if is_impl row then Hashtbl.add by_stage Synthesize row.id)
      rows;
    let stages =
      List.sort_uniq compare (Hashtbl.fold (fun stage _ stages -> stage :: stages) by_stage [])
    in
    List.iter
      (fun stage ->
        Store.mark_stale database.store ~stage:(Kind.rank_stage stage)
          ~ids:(List.sort_uniq Int.compare (Hashtbl.find_all by_stage stage)))
      stages
  end

let create_units database row = create_units_batch database [ row ]

let run_synthesize (database : Tracker.t) (impl : Store.definition) =
  let key = Declarations.decode_key impl.key in
  let trait =
    match key.path with
    | Impl { trait; _ } -> Some trait.path
    | Derived { trait; _ } -> Some trait
    | Top _ | Method _ | Member_constant _ | Default _ | Test _ | Law_proof _ | Unresolved _ -> None
  in
  let synthesized =
    Tracker.record database Synthesize impl.id (fun recorder ->
        let names = Lookups.make_names database recorder in
        match Option.bind trait names.find_key with
        | Some trait_key when (names.read_declaration trait_key).kind = Trait ->
            List.filter_map
              (fun (member : Resolve.Names.key) ->
                match member.path with
                | Method { name; receiver; _ } ->
                    let method_ = Path.Method { owner = key.path; name; receiver } in
                    if Option.is_some (names.find_key method_) then None
                    else
                      Some
                        (Declarations.encode_synthesized
                           ~origin:
                             (if Infer.is_derived_method method_ then
                                Declarations.derived_method_origin
                              else Declarations.inherited_method_origin)
                           ~kind:Method
                           { module_ = key.module_; path = method_; ordinal = 0 }
                           ~synthesized_from:(Ids.of_key member) ~container:(Some impl.id))
                | _ -> None)
              (names.list_contained trait_key)
        | Some _ | None -> [])
  in
  let synthesized_before = list_synthesized_methods database impl in
  let has_row rows (row : Store.definition) =
    List.exists (fun (candidate : Store.definition) -> candidate.id = row.id) rows
  in
  List.iter
    (fun (row : Store.definition) ->
      if not (has_row synthesized row) then begin
        Store.remove_definition database.store ~id:row.id;
        forget_definition database row
      end)
    synthesized_before;
  List.iter
    (fun (row : Store.definition) ->
      if not (List.mem row synthesized_before) then Store.replace_definition database.store row;
      if not (has_row synthesized_before row) then create_units database row)
    synthesized

let list_roots (declarations : Resolve.Namespace.module_declarations) =
  if Result.is_error Libc.host then []
  else
    let list_paths is_root =
      List.filter_map
        (fun ({ declaration; _ } : Resolve.Namespace.declared_definition) ->
          if is_root declaration then Some declaration.key.path else None)
        declarations.definitions
    in
    Lowering.list_roots
      ~tests:(list_paths (fun declaration -> declaration.kind = Test))
      ~mains:
        (list_paths (fun declaration ->
             declaration.kind = Function && Path.is_entry_point declaration.key.path))

let drain_declare (database : Tracker.t) ?on_bug ~parsed_files ids =
  if ids <> [] then begin
    let modules_by_id = load_modules_by_id database ids in
    let files_by_module = Hashtbl.create (List.length ids) in
    List.iter
      (fun (row : Store.file) ->
        Hashtbl.add files_by_module row.module_ (row.id, Declarations.decode_file row.key, row.text))
      (Store.list_files_by_modules database.store ~modules:ids);
    let dependencies, exports =
      load_dependencies_and_exports database (list_packages_of_modules modules_by_id ids)
    in
    Tracker.run_batch_observed database ?on_bug Declare ids
      ~compute:(fun id recorder ->
        let module_ =
          match Hashtbl.find_opt modules_by_id id with
          | Some module_ -> module_
          | None -> Compiler_bug.raise_bug ~stage:"Database" "a stale module has no row"
        in
        let files = List.rev (Hashtbl.find_all files_by_module id) in
        recorder.note Reads (Lookup Files) id "";
        recorder.note Reads (Lookup Dependencies) (Ids.of_package module_.package) "";
        List.iter (fun (file_id, _, _) -> recorder.note Reads (Lookup Source) file_id "") files;
        let visible_packages = visible_packages_of dependencies module_.package in
        List.iter
          (fun package -> recorder.note Reads (Lookup Modules) (Ids.of_package package) "")
          visible_packages;
        let parsed =
          List.map
            (fun (file_id, file, text) ->
              let tree =
                match Option.bind parsed_files (fun table -> Hashtbl.find_opt table file_id) with
                | Some tree -> tree
                | None -> fst (parse file text)
              in
              (file, tree, text))
            files
        in
        let declarations, read_modules =
          Resolve.Namespace.declare ~exports ~visible_packages parsed
        in
        List.iter
          (fun read_module -> recorder.note Reads (Lookup Entries) (Ids.of_module read_module) "")
          read_modules;
        let roots = list_roots declarations in
        List.iter (fun root -> recorder.note Roots (Entity Item) (Ids.of_item root) "") roots;
        (module_, List.map (fun (_, file, text) -> (file, text)) files, declarations, roots))
      ~commit:(fun results ->
        List.iter
          (fun (_, (_, _, _, roots), changes) -> follow_item_edges database ~items:roots changes)
          results;
        let written_by_module =
          Declarations.write_modules database.store
            (List.map
               (fun (id, (module_, files, declarations, _), _) ->
                 (id, module_, files, declarations))
               results)
        in
        let readers_to_mark = ref [] in
        let unexported_to_mark = ref [] in
        let resolve_to_mark = ref [] in
        let all_added = ref [] in
        let all_removed = ref [] in
        let empty_modules = ref [] in
        List.iter2
          (fun (id, (_, files, _, _), _) (_, (written : Declarations.written)) ->
            let is_added definition_id =
              List.exists (fun (row : Store.definition) -> row.id = definition_id) written.added
            in
            List.iter
              (fun ({ lookup; scope; name; is_spans_only } : Declarations.change) ->
                if is_spans_only then
                  Tracker.mark_position_holders database (Lookup lookup) scope name
                else begin
                  readers_to_mark := (Kind.Lookup lookup, scope, name) :: !readers_to_mark;
                  match lookup with
                  | (Declaration | Container) when not (is_added scope) ->
                      Option.iter
                        (fun (row : Store.definition) ->
                          unexported_to_mark := row.path :: !unexported_to_mark)
                        (Store.find_definition database.store Main ~id:scope)
                  | _ -> ()
                end)
              written.changes;
            let needs_resolve =
              written.has_changed_imports || written.added <> [] || written.removed <> []
              || List.exists
                   (fun ({ lookup; is_spans_only; _ } : Declarations.change) ->
                     (not is_spans_only)
                     &&
                     match lookup with
                     | Declaration | Tree | Container | File_declarations -> true
                     | _ -> false)
                   written.changes
            in
            if needs_resolve && files <> [] then resolve_to_mark := id :: !resolve_to_mark;
            all_removed := List.rev_append written.removed !all_removed;
            all_added := List.rev_append written.added !all_added;
            Tracker.report Declare id
              ~is_changed:(written.changes <> [] || written.added <> [] || written.removed <> []);
            if files = [] then empty_modules := id :: !empty_modules)
          results written_by_module;
        if !readers_to_mark <> [] then Tracker.mark_readers_of_all database !readers_to_mark;
        if !unexported_to_mark <> [] then
          Store.mark_stale database.store
            ~stage:(Kind.rank_stage Check_unexported)
            ~ids:(List.sort_uniq Int.compare !unexported_to_mark);
        List.iter (forget_definition database) !all_removed;
        create_units_batch database !all_added;
        if !resolve_to_mark <> [] then
          Store.mark_stale database.store ~stage:(Kind.rank_stage Resolve)
            ~ids:(List.sort_uniq Int.compare !resolve_to_mark);
        List.iter
          (fun id ->
            Store.remove_module database.store ~id;
            Tracker.forget database Declare id;
            Tracker.forget database Resolve id)
          !empty_modules)
  end

let drain_resolve (database : Tracker.t) ?on_bug ids =
  if ids <> [] then begin
    let modules_by_id = load_modules_by_id database ids in
    let files_by_module = Hashtbl.create (List.length ids) in
    let file_by_id = Hashtbl.create (List.length ids) in
    let file_ids = ref [] in
    List.iter
      (fun (row : Store.file) ->
        let file = Declarations.decode_file row.key in
        Hashtbl.add files_by_module row.module_ (row.id, file);
        Hashtbl.replace file_by_id row.id file;
        file_ids := row.id :: !file_ids)
      (Store.list_files_by_modules database.store ~modules:ids);
    let imports_by_file = Hashtbl.create (max 8 (List.length !file_ids)) in
    List.iter
      (fun (file_id, import) ->
        Hashtbl.add imports_by_file file_id (Declarations.decode_import import))
      (Store.list_imports_by_files database.store Main ~files:!file_ids);
    let files_with_parse_errors = Hashtbl.create 8 in
    List.iter
      (fun file_id -> Hashtbl.replace files_with_parse_errors file_id ())
      (Store.list_diagnostic_units database.store ~stage:(Kind.rank_stage Parse) ~units:!file_ids);
    let definitions_by_module = Hashtbl.create (List.length ids) in
    let definition_by_id = Hashtbl.create 64 in
    List.iter
      (fun ({ definition; syntax } : Store.definition_syntax) ->
        if is_written definition then begin
          let decoded_tree : Syntax.definition = Marshal.from_string syntax.tree 0 in
          let spans : Source.Definition_span.t array = Marshal.from_string syntax.spans 0 in
          let syntax_errors : Source.Definition_span.t list =
            Marshal.from_string syntax.syntax_errors 0
          in
          let broken_parts = Resolve.Parts.list_broken_parts ~spans ~syntax_errors decoded_tree in
          let entry = (definition, decoded_tree, Array.length spans, broken_parts) in
          Hashtbl.add definitions_by_module definition.module_ entry;
          Hashtbl.replace definition_by_id definition.id entry
        end)
      (Store.list_definition_syntax_by_modules database.store ~modules:ids);
    let dependencies, exports =
      load_dependencies_and_exports database (list_packages_of_modules modules_by_id ids)
    in
    let inputs_by_module = Hashtbl.create (List.length ids) in
    let law_traits_by_module = Hashtbl.create 8 in
    let all_law_traits = ref [] in
    List.iter
      (fun id ->
        match Hashtbl.find_opt modules_by_id id with
        | None -> ()
        | Some module_ ->
            let files =
              List.map
                (fun (file_id, file) : Resolve.module_file ->
                  {
                    file;
                    imports = List.rev (Hashtbl.find_all imports_by_file file_id);
                    has_parse_errors = Hashtbl.mem files_with_parse_errors file_id;
                  })
                (List.rev (Hashtbl.find_all files_by_module id))
            in
            let definitions =
              List.filter_map
                (fun ((row : Store.definition), tree, node_count, broken_parts) ->
                  Option.bind row.file (fun file_id ->
                      Option.map
                        (fun file : Resolve.module_definition ->
                          let container =
                            Option.bind row.container (fun container_id ->
                                Option.map
                                  (fun ( (container_row : Store.definition),
                                         container_tree,
                                         _,
                                         container_broken ) : Resolve.container ->
                                    {
                                      path = (Declarations.decode_key container_row.key).path;
                                      definition = container_tree;
                                      is_header_broken =
                                        List.mem Resolve.Parts.Header container_broken;
                                    })
                                  (Hashtbl.find_opt definition_by_id container_id))
                          in
                          {
                            key = Declarations.decode_key row.key;
                            definition = tree;
                            node_count;
                            broken_parts;
                            container;
                            file;
                            position = Option.value ~default:0 row.position;
                          })
                        (Hashtbl.find_opt file_by_id file_id)))
                (List.rev (Hashtbl.find_all definitions_by_module id))
            in
            let input : Resolve.module_input = { module_; files; definitions } in
            Hashtbl.replace inputs_by_module id input;
            let visible_packages = visible_packages_of dependencies module_.package in
            let law_traits = Resolve.list_law_proof_traits ~exports ~visible_packages input in
            if law_traits <> [] then begin
              Hashtbl.replace law_traits_by_module id law_traits;
              all_law_traits := List.rev_append law_traits !all_law_traits
            end)
      ids;
    let find_top_key : Path.t -> Resolve.Names.key option = function
      | Top { module_; _ } as path -> Some { module_; path; ordinal = 0 }
      | Method _ | Member_constant _ | Default _ | Impl _ | Derived _ | Test _ | Law_proof _
      | Unresolved _ ->
          None
    in
    let law_parameters_by_trait = Hashtbl.create (max 4 (List.length !all_law_traits)) in
    let distinct_law_traits = List.sort_uniq Path.compare !all_law_traits in
    if distinct_law_traits <> [] then begin
      let routed_ids =
        List.filter_map
          (fun path ->
            Option.map
              (fun (key : Resolve.Names.key) -> (path, key.module_.package, Ids.of_key key))
              (find_top_key path))
          distinct_law_traits
      in
      let trees_by_id = Hashtbl.create (List.length routed_ids) in
      List.iter
        (fun (definition_id, bytes) ->
          Hashtbl.replace trees_by_id definition_id
            (Marshal.from_string bytes 0 : Syntax.definition))
        (Store.list_trees_routed database.store
           ~ids:(List.map (fun (_, package, definition_id) -> (package, definition_id)) routed_ids));
      List.iter
        (fun (path, _, definition_id) ->
          Option.iter
            (fun tree ->
              Hashtbl.replace law_parameters_by_trait path (Resolve.extract_trait_laws tree))
            (Hashtbl.find_opt trees_by_id definition_id))
        routed_ids
    end;
    Tracker.run_batch database ?on_bug Resolve ids
      ~compute:(fun id recorder ->
        let input =
          match Hashtbl.find_opt inputs_by_module id with
          | Some input -> input
          | None -> Compiler_bug.raise_bug ~stage:"Database" "a stale module has no row"
        in
        let package = input.module_.package in
        let package_dependencies = List.rev (Hashtbl.find_all dependencies package) in
        let visible_packages = visible_packages_of dependencies package in
        recorder.note Reads (Lookup Files) id "";
        recorder.note Reads (Lookup Dependencies) (Ids.of_package package) "";
        List.iter
          (fun visible -> recorder.note Reads (Lookup Modules) (Ids.of_package visible) "")
          visible_packages;
        let module_law_traits =
          Option.value ~default:[] (Hashtbl.find_opt law_traits_by_module id)
        in
        let law_parameters =
          List.filter_map
            (fun path ->
              Option.iter
                (fun trait_key -> recorder.note Reads (Lookup Tree) (Ids.of_key trait_key) "")
                (find_top_key path);
              Option.map (fun laws -> (path, laws)) (Hashtbl.find_opt law_parameters_by_trait path))
            module_law_traits
        in
        let resolution =
          Resolve.resolve_module ~exports ~visible_packages ~dependencies:package_dependencies
            ~law_parameters input
        in
        List.iter
          (fun read_module -> recorder.note Reads (Lookup Entries) (Ids.of_module read_module) "")
          resolution.read_modules;
        let referenced_definitions =
          List.sort_uniq Path.compare
            (List.concat_map
               (fun (item : Resolve.definition_resolution) -> item.referenced_definitions)
               resolution.definitions)
        in
        List.iter
          (fun path -> recorder.note References (Entity Definition) (Ids.of_path path) "")
          referenced_definitions;
        let referenced_modules =
          List.sort_uniq compare
            (List.concat_map
               (fun (item : Resolve.definition_resolution) -> item.referenced_modules)
               resolution.definitions
            @ List.concat_map
                (fun (file : Resolve.module_file) ->
                  List.map (fun (import : Resolve.Namespace.import) -> import.module_) file.imports)
                input.files)
        in
        List.iter
          (fun ref_module -> recorder.note References (Entity Module) (Ids.of_module ref_module) "")
          referenced_modules;
        (input.module_, resolution))
      ~commit:(fun results ->
        let all_definitions =
          List.concat_map
            (fun (_, (_, (resolution : Resolve.module_resolution))) -> resolution.definitions)
            results
        in
        List.iter
          (fun section ->
            let writes =
              List.filter_map
                (fun (item : Resolve.definition_resolution) ->
                  Option.map
                    (fun outcome ->
                      let value : Resolve.resolved Tracker.outcome =
                        match outcome with
                        | Some (Ok ({ resolved; _ } : Resolve.resolution)) -> Value resolved
                        | Some (Error _) -> Failed
                        | None -> Blocked
                      in
                      (Ids.of_key item.key, Some value))
                    (List.assoc_opt section item.sections))
                all_definitions
            in
            ignore (Tracker.write_batch database (Facts.resolved section) writes))
          Resolve.sections;
        let trait_writes =
          List.filter_map
            (fun (item : Resolve.definition_resolution) ->
              if not item.is_trait then None
              else
                let value : Resolve.trait_header Tracker.outcome =
                  match item.trait_header with Some header -> Value header | None -> Blocked
                in
                Some (Ids.of_key item.key, Some value))
            all_definitions
        in
        if trait_writes <> [] then
          ignore (Tracker.write_batch database Facts.trait_header trait_writes);
        let diagnostic_batches =
          List.map
            (fun (module_id, ((module_ : Path.module_), (resolution : Resolve.module_resolution)))
               ->
              let definition_diagnostics =
                List.concat_map
                  (fun (item : Resolve.definition_resolution) ->
                    let definition_id = Ids.of_key item.key in
                    List.concat_map
                      (function
                        | _, Some (Error diagnostics) ->
                            List.map (fun diagnostic -> (definition_id, diagnostic)) diagnostics
                        | _, (Some (Ok _) | None) -> [])
                      item.sections)
                  resolution.definitions
              in
              let file_diagnostics =
                List.concat_map
                  (fun (file, imports) ->
                    let file_id = Ids.of_file file in
                    List.map (fun import -> (file_id, Renderer.Import import)) imports)
                  resolution.file_diagnostics
              in
              (module_.package, module_id, definition_diagnostics, file_diagnostics))
            results
        in
        ignore (Tracker.replace_module_diagnostics_batch database Resolve diagnostic_batches))
  end

let parse_package_name name =
  match Path.parse_package name with
  | Some package -> package
  | None -> Compiler_bug.raise_bug ~stage:"Database" "a dependency names no package"

let drain_grants (database : Tracker.t) ?on_bug ids =
  if ids <> [] then begin
    let rows_by_id = Hashtbl.create (List.length ids) in
    let packages = ref [] in
    List.iter
      (fun (row : Store.dependency) ->
        let package = parse_package_name row.package in
        Hashtbl.replace rows_by_id row.id (row, package);
        packages := package :: !packages)
      (Store.list_dependencies_by_id database.store ~ids);
    let dependencies, exports = load_dependencies_and_exports database !packages in
    let all_packages = list_all_packages database in
    Tracker.run_batch database ?on_bug Resolve_grant ids
      ~compute:(fun id recorder ->
        let row, package =
          match Hashtbl.find_opt rows_by_id id with
          | Some row -> row
          | None -> Compiler_bug.raise_bug ~stage:"Database" "a stale dependency has no row"
        in
        recorder.note Reads (Lookup Dependencies) (Ids.of_package package) "";
        recorder.note Reads (Lookup Packages) 0 "";
        let package_dependencies = List.rev (Hashtbl.find_all dependencies package) in
        let visible_packages = visible_packages_of dependencies package in
        List.iter
          (fun visible -> recorder.note Reads (Lookup Modules) (Ids.of_package visible) "")
          visible_packages;
        let grant, read_modules =
          Interface.Grants.resolve_grant ~exports ~all_packages ~package
            ~dependencies:package_dependencies
            (Marshal.from_string row.capabilities 0)
        in
        List.iter
          (fun read_module -> recorder.note Reads (Lookup Entries) (Ids.of_module read_module) "")
          read_modules;
        grant)
      ~commit:(fun results ->
        ignore
          (Tracker.write_batch database Facts.grant
             (List.map (fun (id, grant) -> (id, Some (Tracker.Value grant))) results)))
  end

let dependency_stages : Kind.stage list = [ Resolve_grant ]

let forget_dependency database id =
  List.iter (fun stage -> Tracker.forget database stage id) dependency_stages

let read_first_definition (database : Tracker.t) recipe id =
  let row =
    match recipe.unit_id with
    | Of_definition -> Store.find_definition database.store Main ~id
    | Of_path ->
        List.find_opt recipe.applies (Store.list_definitions database.store Main (Of_path id))
  in
  match row with
  | Some row -> row
  | None -> Compiler_bug.raise_bug ~stage:"Database" "a stale definition has no row"

let find_recipe stage = List.find (fun recipe -> recipe.stage = stage) definition_stages

let drain_type_facts (database : Tracker.t) ~guard stale =
  let recipe = find_recipe Compute_type_facts in
  let rank = Kind.rank_stage Compute_type_facts in
  let closure = Hashtbl.create 64 in
  let rec close id =
    if not (Hashtbl.mem closure id) then begin
      Hashtbl.replace closure id ();
      List.iter
        (fun (reader : Store.endpoint) -> if reader.kind = rank then close reader.id)
        (Store.list_sources database.store
           ~target:(Tracker.locate (Fact Type_facts) id "")
           ~markers:reads)
    end
  in
  List.iter close stale;
  let paths =
    Hashtbl.fold
      (fun id () paths ->
        (Declarations.decode_key (read_first_definition database recipe id).key).path :: paths)
      closure []
  in
  let lookups = Lookups.make_interface database Tracker.untracked ~is_checked:false in
  List.iter
    (fun package ->
      let is_in_closure path = Hashtbl.mem closure (Ids.of_path path) in
      List.iter
        (fun component ->
          let was_stale =
            List.map
              (fun path -> Store.unmark_stale database.store ~stage:rank ~id:(Ids.of_path path))
              component
          in
          if List.exists Fun.id was_stale then
            guard (List.map Ids.of_path component) (fun () -> run_type_facts database component))
        (Strongly_connected.list_components
           (module Path)
           ~list_successors:(fun path ->
             match find_type_interface lookups path with
             | Some interface ->
                 List.filter is_in_closure
                   (Interface.Properties.list_field_type_paths ~package interface)
             | None -> [])
           (List.sort Path.compare
              (List.filter (fun path -> Path.locate_package path = package) paths))))
    (Lookups.sort_in_dependency_order database
       (List.sort_uniq Path.compare_package (List.map Path.locate_package paths)))

let list_definition_facts () =
  List.map Tracker.describe (Tracker.list_facts Resolve)
  @ List.concat_map
      (fun recipe -> List.map Tracker.describe (Tracker.list_facts recipe.stage))
      definition_stages

let locate_entity (stage : Kind.stage) : Store.unit_entity =
  match stage with
  | Lower | Key_tests | Evaluate | Run_test | Render _ -> Item_unit
  | Parse -> File_unit
  | Declare | Resolve -> Module_unit
  | Resolve_grant -> Dependency_unit
  | Synthesize | Decide -> Definition_unit
  | Evaluate_constant | Elaborate_header | Elaborate | Derive_interface | Compute_type_facts
  | Check_signature | Check_contract | Check_body | Generate_mir | List_calls | Group_recursion
  | Find_aborts | Check_ownership | Check_impl | Check_type | Check_instantiation | Check_test
  | Check_unexported | Prove -> (
      match (find_recipe stage).unit_id with
      | Of_definition -> Definition_unit
      | Of_path -> Path_unit)

let list_stale_units (database : Tracker.t) (stage : Kind.stage) ~scope =
  List.filter
    (fun id -> not (Tracker.is_broken database stage id))
    (Store.list_stale database.store ~stage:(Kind.rank_stage stage) ~entity:(locate_entity stage)
       ~scope)

let guard_units (database : Tracker.t) ?on_bug (stage : Kind.stage) ids run =
  let mark_stale () = List.iter (Tracker.mark_stale database stage) ids in
  let fail bug =
    mark_stale ();
    Tracker.record_bug database stage ids bug;
    match on_bug with Some on_bug -> on_bug bug | None -> raise (Compiler_bug.Bug bug)
  in
  match
    Tracker.fail_for_test stage ids;
    run ()
  with
  | () -> ()
  | exception Compiler_bug.Bug bug -> fail bug
  | exception Interface.Properties.Recursion_limit _ ->
      fail
        {
          stage = "Database";
          message = "a stage after the checks reached a recursion limit";
          doing = [];
        }
  | exception raised ->
      let backtrace = Printexc.get_raw_backtrace () in
      mark_stale ();
      Printexc.raise_with_backtrace raised backtrace

let run_units (database : Tracker.t) ?on_bug (stage : Kind.stage) ids run =
  List.iter
    (fun id ->
      if
        (not (Tracker.is_broken database stage id))
        && Store.unmark_stale database.store ~stage:(Kind.rank_stage stage) ~id
      then guard_units database ?on_bug stage [ id ] (fun () -> run database id))
    ids

let drain_decide (database : Tracker.t) ?on_bug ~scope solver =
  match
    List.filter_map
      (fun id -> Store.find_definition database.store Main ~id)
      (list_stale_units database Decide ~scope)
  with
  | [] -> ()
  | rows ->
      let answered = solve_units database (Lazy.force solver) rows in
      List.iter
        (fun (row : Store.definition) ->
          if Store.unmark_stale database.store ~stage:(Kind.rank_stage Decide) ~id:row.id then
            guard_units database ?on_bug Decide [ row.id ] (fun () ->
                run_decide database answered row))
        rows

let drain_stage (database : Tracker.t) ?on_bug ?parsed_files (stage : Kind.stage) ~scope =
  let rank = Kind.rank_stage stage in
  let stale = list_stale_units database stage ~scope in
  let guard = guard_units database ?on_bug stage in
  let run_each = run_units database ?on_bug stage stale in
  (match stage with
  | Parse -> drain_parse database ?on_bug ~parsed_files stale
  | Declare -> drain_declare database ?on_bug ~parsed_files stale
  | Resolve -> drain_resolve database ?on_bug stale
  | Resolve_grant -> drain_grants database ?on_bug stale
  | Compute_type_facts -> if stale <> [] then drain_type_facts database ~guard stale
  | Check_contract ->
      let recipe = find_recipe stage in
      let constants, others =
        List.partition
          (fun row -> Resolve.Names.is_constant (decode_kind row))
          (List.map (read_first_definition database recipe) stale)
      in
      List.iter
        (fun (row : Store.definition) ->
          if Store.unmark_stale database.store ~stage:rank ~id:row.id then
            guard [ row.id ] (fun () -> run_check_contract database row))
        (constants @ others)
  | Group_recursion ->
      let recipe = find_recipe stage in
      let find_node id =
        List.find_opt recipe.applies (Store.list_definitions database.store Main (Of_path id))
      in
      let rows = List.filter_map find_node stale in
      List.iter
        (fun id ->
          if Option.is_none (find_node id) then
            ignore (Store.unmark_stale database.store ~stage:rank ~id))
        stale;
      if rows <> [] then
        guard
          (List.map (fun (row : Store.definition) -> row.path) rows)
          (fun () ->
            group_recursion database
              ~is_node:(fun ~package id ->
                match find_node id with Some row -> row.package = package | None -> false)
              rows)
  | Synthesize ->
      run_each (fun database id ->
          match Store.find_definition database.store Main ~id with
          | Some impl -> run_synthesize database impl
          | None -> Compiler_bug.raise_bug ~stage:"Database" "a stale impl has no row")
  | Check_instantiation | Check_unexported ->
      let recipe = find_recipe stage in
      let find_unit id =
        match recipe.unit_id with
        | Of_definition ->
            Option.bind (Store.find_definition database.store Main ~id) (fun row ->
                if recipe.applies row then Some row else None)
        | Of_path ->
            List.find_opt recipe.applies (Store.list_definitions database.store Main (Of_path id))
      in
      let rows =
        List.filter_map
          (fun id ->
            if Store.unmark_stale database.store ~stage:rank ~id then begin
              let row = find_unit id in
              if Option.is_none row then Tracker.forget database stage id;
              row
            end
            else None)
          stale
      in
      if rows <> [] then
        guard
          (List.map (identify_unit recipe) rows)
          (fun () ->
            if stage = Check_unexported then classify_uses database rows
            else find_growing_cycles database rows)
  | Lower | Key_tests ->
      Compiler_bug.raise_bug ~stage:"Database"
        "an item is lowered and keyed from the roots that reach it"
  | Render _ ->
      Compiler_bug.raise_bug ~stage:"Database" "a unit is rendered when its item is linked"
  | Evaluate ->
      Compiler_bug.raise_bug ~stage:"Database"
        "an evaluation is recorded by the command that runs it"
  | Run_test ->
      Compiler_bug.raise_bug ~stage:"Database" "a test run is recorded by the command that runs it"
  | Decide -> Compiler_bug.raise_bug ~stage:"Database" "Decide is drained with a solver"
  | Find_aborts ->
      let recipe = find_recipe stage in
      let visiting = Hashtbl.create 64 in
      let read_untracked (view : Path.t list Tracker.view) path =
        match
          Tracker.find database Tracker.untracked view (Path.locate_package path)
            ~id:(Ids.of_path path)
        with
        | Some (Value paths) -> paths
        | Some (Failed | Blocked) | None -> []
      in
      let rec run_after_callees id =
        if Store.is_stale database.store ~stage:rank ~id && not (Hashtbl.mem visiting id) then begin
          let path =
            (Declarations.decode_key (read_first_definition database recipe id).key).path
          in
          let members =
            match read_untracked Facts.recursion_group.whole path with
            | [] -> [ path ]
            | members -> members
          in
          let member_ids = List.map Ids.of_path members in
          List.iter (fun member -> Hashtbl.replace visiting member ()) member_ids;
          List.iter
            (fun member ->
              List.iter
                (fun callee -> run_after_callees (Ids.of_path callee))
                (read_untracked Facts.callees member))
            members;
          List.iter (Hashtbl.remove visiting) member_ids;
          run_units database ?on_bug stage member_ids (fun database id ->
              run_find_aborts database (read_first_definition database recipe id));
          let aborts_outside member =
            match
              Tracker.find database Tracker.untracked Facts.aborts_outside_group.whole
                (Path.locate_package member) ~id:(Ids.of_path member)
            with
            | Some (Value aborts) -> aborts
            | Some (Failed | Blocked) -> true
            | None -> false
          in
          let may_abort : bool Tracker.outcome = Value (List.exists aborts_outside members) in
          List.iter
            (fun member ->
              ignore
                (Tracker.write database Facts.may_abort ~id:(Ids.of_path member) (Some may_abort)))
            members
        end
      in
      List.iter run_after_callees stale
  | Evaluate_constant | Elaborate_header | Elaborate | Derive_interface | Check_signature
  | Check_body | Generate_mir | List_calls | Check_ownership | Check_impl | Check_type | Check_test
  | Prove ->
      let recipe = find_recipe stage in
      run_each (fun database id -> recipe.run database (read_first_definition database recipe id)));
  stale <> []

let drain_test_keys (database : Tracker.t) ?on_bug ~graph packages =
  let rank = Kind.rank_stage Key_tests in
  let candidates = Hashtbl.create 64 in
  let lower_rank = Kind.rank_stage Lower in
  let rec add_referrers id =
    if not (Hashtbl.mem candidates id) then begin
      Hashtbl.replace candidates id ();
      List.iter
        (fun (referrer : Store.endpoint) ->
          if referrer.kind = lower_rank then add_referrers referrer.id)
        (Store.list_sources database.store
           ~target:(Tracker.locate (Entity Item) id "")
           ~markers:references)
    end
  in
  List.iter add_referrers (list_stale_units database Key_tests ~scope:Everything);
  let list_sorted_ids table =
    List.sort Int.compare (Hashtbl.fold (fun id _ ids -> id :: ids) table [])
  in
  if Hashtbl.length candidates > 0 then begin
    let targets = Hashtbl.create 64 in
    let list_candidate_targets id =
      match Hashtbl.find_opt targets id with
      | Some candidate_targets -> candidate_targets
      | None ->
          let candidate_targets =
            List.filter (Hashtbl.mem candidates) (list_item_targets database Lower id)
          in
          Hashtbl.replace targets id candidate_targets;
          candidate_targets
    in
    let unsettled = Hashtbl.create 16 in
    List.iter
      (fun id -> Hashtbl.replace unsettled id ())
      (Store.list_stale database.store ~stage:(Kind.rank_stage Lower) ~entity:Item_unit
         ~scope:Everything);
    let reached = Hashtbl.create 64 in
    let rec reach id =
      if not (Hashtbl.mem reached id || Hashtbl.mem unsettled id) then begin
        Hashtbl.replace reached id ();
        List.iter reach (list_candidate_targets id)
      end
    in
    List.iter reach
      (Store.list_roots_among database.store graph ~items:(list_sorted_ids candidates) ~packages);
    List.iter
      (fun component ->
        let was_stale =
          List.map (fun id -> Store.unmark_stale database.store ~stage:rank ~id) component
        in
        if List.exists Fun.id was_stale then
          guard_units database ?on_bug Key_tests component (fun () ->
              run_key_tests database component))
      (Strongly_connected.list_components
         (module Integer_node)
         ~list_successors:(fun id -> List.filter (Hashtbl.mem reached) (list_candidate_targets id))
         (list_sorted_ids reached))
  end

let drain_items_live_in (database : Tracker.t) ?on_bug ~graph packages =
  let rec lower_each = function
    | [] -> ()
    | id :: pending ->
        let referenced = ref [] in
        run_units database ?on_bug Lower [ id ] (fun database id ->
            referenced := List.map Ids.of_item (run_lower database id));
        lower_each (!referenced @ pending)
  in
  let rec lower_live () =
    match
      List.filter
        (fun item ->
          Store.is_item_live database.store graph ~item ~over:(Settled_edges { packages }))
        (list_stale_units database Lower ~scope:Everything)
    with
    | [] -> ()
    | live ->
        lower_each live;
        lower_live ()
  in
  lower_live ();
  drain_test_keys database ?on_bug ~graph packages

let drain_live_items database ?on_bug packages =
  drain_items_live_in database ?on_bug ~graph:item_graph packages

let drain_evaluated_items database ?on_bug packages =
  drain_items_live_in database ?on_bug ~graph:evaluation_graph packages

let render_units (database : Tracker.t) ?on_bug profile items =
  run_units database ?on_bug (Render profile) items (run_render profile)
