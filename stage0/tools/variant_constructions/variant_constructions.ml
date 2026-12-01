let exit_with_error format =
  Printf.ksprintf
    (fun message ->
      prerr_endline message;
      exit 2)
    format

let compare_variant (left_type, left_name) (right_type, right_name) =
  match Path.compare left_type right_type with
  | 0 -> String.compare left_name right_name
  | order -> order

let list_constructed_variants (checked : Infer.checked) =
  let constructed = ref [] in
  Core_walk.walk_definition
    {
      Core_walk.ignore_all with
      expression =
        (fun (node : Core.expression) ->
          match (node.kind, node.type_) with
          | Construct { variant = Some name; _ }, Named { path; _ } ->
              constructed := (path, name) :: !constructed
          | _ -> ());
    }
    checked.form.definition;
  List.sort_uniq compare_variant !constructed

let print_declared_variants snapshot database (names : Names.lookups) (source : Names.source)
    (declaration : Names.declaration) =
  match (names.read_definition declaration.key).kind with
  | Type_definition { body = Variants variants; _ } ->
      let place = source.read_place declaration.key in
      let spans = source.read_spans declaration.key in
      let text = Database.read_source database place.file in
      let file =
        Filename.concat (Workspace.locate_root snapshot) (Workspace.locate_file snapshot place.file)
      in
      List.iter
        (fun (variant : Syntax.variant) ->
          let span = Source.Definition_span.to_file ~base:place.base spans.(variant.name.id) in
          let line, _ = Source.compute_position text span.start in
          Printf.printf "declared\t%s\t%s\t%s\t%d\n" (Path.show declaration.key.path)
            variant.name.text file line)
        variants
  | _ -> ()

let print_constructions database (declaration : Names.declaration) =
  Option.iter
    (fun checked ->
      List.iter
        (fun (type_path, name) ->
          Printf.printf "constructed\t%s\t%s\t%s\n" (Path.show declaration.key.path)
            (Path.show type_path) name)
        (list_constructed_variants checked))
    (Database.read_checked_body database declaration.key)

let () =
  let directory =
    match Sys.argv with
    | [| _; directory |] -> directory
    | _ -> exit_with_error "usage: variant_constructions PROJECT_DIRECTORY"
  in
  match Workspace.take_snapshot directory with
  | Error message -> exit_with_error "%s" message
  | Ok (snapshot, _) ->
      let database = Workspace.open_database snapshot in
      let names = Database.make_name_lookups database in
      let source = Database.make_source_lookups database in
      List.iter
        (fun (_, package) ->
          List.iter
            (fun declaration ->
              print_declared_variants snapshot database names source declaration;
              print_constructions database declaration)
            (names.list_package_declarations package))
        (Workspace.list_packages snapshot)
