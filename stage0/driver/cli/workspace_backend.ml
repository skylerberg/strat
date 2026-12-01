let require_lowered_lookups database packages =
  match Database.find_lowered_lookups database packages with
  | Ok lookups -> lookups
  | Error message -> Outcome.raise_cannot_run "%s" message

let make_debug_prefix_map (directory, package) =
  (Path.show_package_directory package ^ "/", Filename.concat directory "")

let show_progress : Backend.progress -> unit = function
  | Compiling { compiled; total } ->
      Output.show_progress "compiling C files" ~completed:compiled ~total
  | Linking { objects } ->
      Output.show_activity ("linking " ^ Diagnostic.show_count objects "object" "objects")
  | Evaluating { evaluations } ->
      Output.show_activity
        ("running " ^ Diagnostic.show_count evaluations "evaluation" "evaluations")
  | Running { tests } ->
      Output.show_activity ("running " ^ Diagnostic.show_count tests "test" "tests")
  | Started _ | Ended _ -> ()

let create ?(report_progress = show_progress) snapshot lookups (profile : Backend.profile) =
  let cache = Workspace.open_cache () in
  let c_compiler =
    match
      C_compiler.find
        ~debug_prefix_maps:(List.map make_debug_prefix_map (Workspace.list_packages snapshot))
        ~x86_64_level:(Workspace.x86_64_level snapshot)
        ~objects:(Cache.make_objects_directory cache)
        ()
    with
    | Ok c_compiler -> c_compiler
    | Error message -> Outcome.raise_cannot_run "%s" message
  in
  Backend.create ~show_file:(Workspace.locate_file snapshot)
    ~programs:(Cache.make_programs_directory cache)
    ~report_progress lookups c_compiler profile
