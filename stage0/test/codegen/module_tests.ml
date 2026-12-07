let root = Harness.make_workspace_path "stage0/test/codegen/modules"
let list_entries directory = List.sort compare (Array.to_list (Sys.readdir directory))
let is_in_share ((file : Path.file), _) = Harness.is_in_share (Path.show_module file.module_)

let example_files =
  List.concat_map
    (fun topic ->
      List.filter_map
        (fun entry ->
          if Filename.check_suffix entry ".truss" then
            let name = Filename.chop_suffix entry ".truss" in
            let file : Path.file =
              {
                module_ = Path.make_module ~package:Codegen_support.example.package [ topic; name ];
                directories = [ topic ];
                name;
              }
            in
            Some (file, Filename.concat (Filename.concat root topic) entry)
          else None)
        (list_entries (Filename.concat root topic)))
    (list_entries root)
  |> List.filter is_in_share
  |> List.map (fun (file, path) -> (file, In_channel.with_open_bin path In_channel.input_all))

let standard_files = List.filter is_in_share Standard_tests.files

let modules =
  List.sort_uniq compare
    (List.map (fun ((file : Path.file), _) -> file.module_) (standard_files @ example_files))

let name_of (path : Path.t) =
  match path with
  | Test { module_; name } -> Printf.sprintf "%s: %s" (Path.show_module module_) name
  | _ -> Path.show path

let fail_unbuilt message =
  Harness.test_always "the modules' tests build" (fun () -> Codegen_support.fail "%s" message)

let find_expected_panic (path : Path.t) =
  match path with
  | Test { module_ = { modules = [ "library"; "panics" ]; _ }; name } -> Some name
  | _ -> None

let () =
  let loaded = ref None in
  let load () =
    loaded := Some (Codegen_support.load_files ~standard:standard_files example_files)
  in
  let checking = "the modules check cleanly" in
  if Harness.is_wanted checking then Harness.test_always checking load else load ();
  match !loaded with
  | None -> ()
  | Some (database, backend) -> (
      let tests =
        List.concat_map (Codegen_support.list_tests_in database) modules
        |> List.filter (fun path -> Harness.is_wanted (name_of path))
      in
      match Backend.run_tests backend ~time_limit_ms:10000 tests with
      | exception Compiler_bug.Bug bug -> fail_unbuilt (Compiler_bug.to_string bug)
      | Error failure -> fail_unbuilt (Codegen_support.describe_failure failure)
      | Ok records ->
          List.iter2
            (fun path (record : Backend.Test_report.record) ->
              Harness.test_always (name_of path) (fun () ->
                  match (find_expected_panic path, record.outcome, record.message) with
                  | None, Passed, _ -> ()
                  | Some expected, Panicked, Some message
                    when String.includes ~affix:expected message ->
                      ()
                  | _, outcome, message ->
                      Codegen_support.fail "%s%s"
                        (Backend.Test_report.show_outcome outcome)
                        (match message with Some message -> ": " ^ message | None -> "")))
            tests records)
