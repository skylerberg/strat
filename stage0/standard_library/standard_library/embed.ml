let is_test_file file = Filename.check_suffix file ".tests.truss"

let list_module_names file =
  let rec strip_to_standard = function
    | "standard" :: rest -> rest
    | _ :: rest -> strip_to_standard rest
    | [] -> failwith ("not under standard/: " ^ file)
  in
  let names = strip_to_standard (String.split_on_char '/' file) in
  List.take (List.length names - 1) names

let () =
  let is_selected =
    match Sys.argv.(1) with
    | "sources" -> fun file -> not (is_test_file file)
    | "tests" -> is_test_file
    | selection -> failwith ("expected sources or tests, got " ^ selection)
  in
  let files = List.sort compare (List.filter is_selected (List.drop 2 (Array.to_list Sys.argv))) in
  print_string "let files : (Path.file * string) list = [\n";
  List.iter
    (fun file ->
      Printf.printf "  ({ Path.module_ = Path.make_standard_module [ %s ]; name = %S }, %S);\n"
        (String.concat "; " (List.map (Printf.sprintf "%S") (list_module_names file)))
        (Filename.chop_suffix (Filename.basename file) ".truss")
        (In_channel.with_open_bin file In_channel.input_all))
    files;
  print_string "]\n"
