let is_test_file file = Filename.check_suffix file ".tests.truss"

let split_standard_file file =
  let rec strip_to_standard = function
    | "standard" :: rest -> rest
    | _ :: rest -> strip_to_standard rest
    | [] -> failwith ("not under standard/: " ^ file)
  in
  let parts = strip_to_standard (String.split_on_char '/' file) in
  let directories = List.take (List.length parts - 1) parts in
  let name = Filename.chop_suffix (Filename.basename file) ".truss" in
  (directories, name)

let parse_test_prefix name =
  if not (Filename.check_suffix name ".tests") then None
  else
    let base = Filename.chop_suffix name ".tests" in
    match String.split_on_char '.' base with [ prefix ] | [ prefix; _ ] -> Some prefix | _ -> None

let () =
  let all_files = List.sort compare (List.drop 2 (Array.to_list Sys.argv)) in
  let source_set = Hashtbl.create 128 in
  List.iter
    (fun file ->
      if not (is_test_file file) then
        let directories, name = split_standard_file file in
        Hashtbl.replace source_set (directories, name) ())
    all_files;
  let is_selected =
    match Sys.argv.(1) with
    | "sources" -> fun file -> not (is_test_file file)
    | "tests" -> is_test_file
    | selection -> failwith ("expected sources or tests, got " ^ selection)
  in
  let files = List.filter is_selected all_files in
  print_string "let files : (Path.file * string) list = [\n";
  List.iter
    (fun file ->
      let directories, name = split_standard_file file in
      let has_paired_source =
        match parse_test_prefix name with
        | Some prefix -> Hashtbl.mem source_set (directories, prefix)
        | None -> false
      in
      Printf.printf
        "  (Path.make_file ~package:Path.standard_package ~directories:[ %s ] ~name:%S \
         ~has_paired_source:%b, %S);\n"
        (String.concat "; " (List.map (Printf.sprintf "%S") directories))
        name has_paired_source
        (In_channel.with_open_bin file In_channel.input_all))
    files;
  print_string "]\n"
