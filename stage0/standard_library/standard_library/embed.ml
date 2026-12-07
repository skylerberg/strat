let is_test_file file = Filename.check_suffix file ".tests.truss"
let is_manifest file = Filename.basename file = "truss.toml"

let list_relative_segments file =
  let rec strip_to_standard = function
    | "standard" :: rest -> rest
    | _ :: rest -> strip_to_standard rest
    | [] -> failwith ("not under standard/: " ^ file)
  in
  strip_to_standard (String.split_on_char '/' file)

let split_parent segments =
  match List.rev segments with
  | [] -> failwith "empty path under standard/"
  | last :: rest -> (List.rev rest, last)

let rec find_package_directory manifests directory =
  match List.assoc_opt directory manifests with
  | Some package -> (directory, package)
  | None -> (
      match List.rev directory with
      | [] -> failwith "no manifest in standard/"
      | _ :: parent -> find_package_directory manifests (List.rev parent))

let drop_prefix prefix segments =
  let rec drop = function
    | [], rest -> rest
    | first :: prefix_rest, head :: rest when first = head -> drop (prefix_rest, rest)
    | _ -> failwith "file is not under its package directory"
  in
  drop (prefix, segments)

let print_string_list strings =
  Printf.printf "[ %s ]" (String.concat "; " (List.map (Printf.sprintf "%S") strings))

let print_capability = function
  | Grant.Prelude name -> Printf.printf "Grant.Prelude %S" name
  | Grant.Full_path { module_path; name } ->
      Printf.printf "Grant.Full_path { module_path = ";
      print_string_list module_path;
      Printf.printf "; name = %S }" name

let print_dependency ({ package; capabilities } : Manifest.dependency) =
  Printf.printf "{ Manifest.package = ";
  print_string_list package;
  Printf.printf "; capabilities = [ ";
  List.iteri
    (fun index capability ->
      if index > 0 then print_string "; ";
      print_capability capability)
    capabilities;
  print_string " ] }"

let print_file_entry (file : Path.file) source_path =
  Printf.printf "({ Path.module_ = { Path.package = ";
  print_string_list file.module_.package;
  Printf.printf "; modules = ";
  print_string_list file.module_.modules;
  Printf.printf " }; name = %S }, %S)" file.name
    (In_channel.with_open_bin source_path In_channel.input_all)

let () =
  let selection = Sys.argv.(1) in
  let inputs = List.sort_uniq compare (List.drop 2 (Array.to_list Sys.argv)) in
  let manifest_paths, source_paths = List.partition is_manifest inputs in
  let manifests =
    List.map
      (fun path ->
        let directory, _ = split_parent (list_relative_segments path) in
        let parsed = Manifest.parse (In_channel.with_open_bin path In_channel.input_all) in
        match parsed.package with
        | Some package -> (directory, package)
        | None -> failwith ("manifest has no [package] table: " ^ path))
      manifest_paths
    |> List.sort (fun (_, (left : Manifest.package)) (_, (right : Manifest.package)) ->
        Path.compare_package left.name right.name)
  in
  let locate_file path =
    let directory, filename = split_parent (list_relative_segments path) in
    let package_dir, (package : Manifest.package) = find_package_directory manifests directory in
    let modules = drop_prefix package_dir directory in
    let name = Filename.chop_suffix filename ".truss" in
    (package.name, ({ Path.module_ = { Path.package = package.name; modules }; name }, path))
  in
  match selection with
  | "sources" ->
      let selected =
        List.filter
          (fun path -> Filename.check_suffix path ".truss" && not (is_test_file path))
          source_paths
      in
      let located = List.map locate_file selected in
      print_string "let packages : Project.package list = [\n";
      List.iter
        (fun (_, (package : Manifest.package)) ->
          let package_files =
            List.filter_map
              (fun (owner, entry) -> if owner = package.name then Some entry else None)
              located
          in
          print_string "  {\n    Project.name = ";
          print_string_list package.name;
          print_string ";\n    dependencies = [ ";
          List.iteri
            (fun index dependency ->
              if index > 0 then print_string "; ";
              print_dependency dependency)
            package.dependencies;
          print_string " ];\n    files = [\n";
          List.iter
            (fun (file, source_path) ->
              print_string "      ";
              print_file_entry file source_path;
              print_string ";\n")
            package_files;
          print_string "    ];\n  };\n")
        manifests;
      print_string "]\n\n";
      print_string
        "let files : (Path.file * string) list =\n\
        \  List.concat_map (fun (package : Project.package) -> package.files) packages\n"
  | "tests" ->
      let selected = List.filter is_test_file source_paths in
      let located = List.map locate_file selected in
      print_string "let files : (Path.file * string) list = [\n";
      List.iter
        (fun (_, (file, source_path)) ->
          print_string "  ";
          print_file_entry file source_path;
          print_string ";\n")
        located;
      print_string "]\n"
  | other -> failwith ("expected sources or tests, got " ^ other)
