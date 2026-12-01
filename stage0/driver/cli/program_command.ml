let list_mains snapshot packages =
  List.filter_map (Database.find_main (Workspace.open_database snapshot)) packages

let require_main database packages =
  let package = Command_packages.require_one packages in
  match Database.find_main database package with
  | Some main -> main
  | None ->
      Outcome.raise_cannot_run
        "The package %s has no `main` in its root module, a file in its top directory, so it has \
         no program."
        (Path.show_package package)

let refuse_unshippable snapshot lookups main proofs =
  let in_code =
    List.map
      (fun ({ failure; location = { file; line; column }; way } : Backend.unshippable) ->
        ( Workspace.locate_file snapshot file,
          line,
          column,
          Project_catalog.Problem.Reached (match failure with `Todo -> Todo | `Echo -> Echo),
          way ))
      (Backend.list_unshippable lookups ~main)
  in
  let refused_positions = Hashtbl.create 16 in
  List.iter
    (fun (file, line, column, _, _) -> Hashtbl.replace refused_positions (file, line, column) ())
    in_code;
  let in_proofs =
    match proofs with
    | None -> []
    | Some proofs ->
        List.filter_map
          (fun (file, line, column, way) ->
            if Hashtbl.mem refused_positions (file, line, column) then None
            else begin
              Hashtbl.replace refused_positions (file, line, column) ();
              Some (file, line, column, Project_catalog.Problem.Unfinished_proof, way)
            end)
          (Proofs.list_holes snapshot proofs
             ~reached:(Backend.list_reached_definitions lookups main))
  in
  match List.sort compare (in_code @ in_proofs) with
  | [] -> ()
  | refusals ->
      let show_kind : Project_catalog.Problem.unshippable -> string = function
        | Reached Todo -> "todo"
        | Reached Echo -> "echo"
        | Unfinished_proof -> "proof hole"
      in
      if Output.json () then
        Json.print
          (Json.make_document ~diagnostics:[]
             [
               ( "unshippable",
                 Json.List
                   (List.map
                      (fun (file, line, column, failure, way) ->
                        Json.Object
                          [
                            ("kind", Json.String (show_kind failure));
                            ("file", Json.String file);
                            ("line", Json.Int line);
                            ("column", Json.Int column);
                            ( "way",
                              Json.List (List.map (fun path -> Json.String (Path.show path)) way) );
                          ])
                      refusals) );
             ])
      else
        List.iter
          (fun (path, line, column, unshippable, way) ->
            Output.eprint_line
              (Project_catalog.describe
                 (Unshippable { unshippable; location = { path; line; column }; way })))
          refusals;
      raise (Outcome.Stop 1)

let build_program ?output snapshot packages (profile : Backend.profile) ~skip_proofs ~is_kept =
  let database = Workspace.open_database snapshot in
  let report = Report.gather ~proofs:(not skip_proofs) database snapshot packages in
  Report.require_no_errors report;
  let main = require_main database packages in
  let lookups = Workspace_backend.require_lowered_lookups database packages in
  (match profile with
  | Release -> refuse_unshippable snapshot lookups main (Report.force_proofs report)
  | Development -> ());
  let backend = Workspace_backend.create snapshot lookups profile in
  let output = Option.value output ~default:(Backend.make_program_path backend) in
  let built = Backend.build_program backend ~main ~output ~is_kept in
  Output.end_stage ();
  match built with
  | Error failure -> Outcome.raise_cannot_run "%s" (Backend.describe_failure backend failure)
  | Ok () -> (output, report)

let run ~release ~skip_proofs ~arguments =
  let snapshot, packages = Command_packages.load_current () in
  let program, _ =
    build_program snapshot packages
      (if release then Release else Development)
      ~skip_proofs ~is_kept:false
  in
  Outcome.Run_program { program; arguments }

let build ~dev ~skip_proofs ~output =
  let snapshot, packages = Command_packages.load_current () in
  let package = Command_packages.require_one packages in
  let output = Shown_path.normalize (Option.value output ~default:(Path.show_package package)) in
  let profile : Backend.profile = if dev then Development else Release in
  let _, report = build_program snapshot packages profile ~skip_proofs ~output ~is_kept:true in
  if Output.json () then
    Json.print
      (Report.make_document report [ ("output", Json.String (Shown_path.show_path output)) ])
  else Output.printf "Built %s.\n" (Shown_path.show_path output);
  Outcome.Exit 0

let read_nonempty_env variable =
  match Sys.getenv_opt variable with Some value when value <> "" -> Some value | _ -> None

let resolve_install_bin_directory ~root =
  match root with
  | Some directory -> Filename.concat (Shown_path.normalize directory) "bin"
  | None -> (
      match read_nonempty_env "TRUSS_BIN" with
      | Some directory -> Shown_path.normalize directory
      | None -> (
          match read_nonempty_env "TRUSS_HOME" with
          | Some directory -> Filename.concat (Shown_path.normalize directory) "bin"
          | None -> (
              match read_nonempty_env "HOME" with
              | Some home -> Filename.concat (Filename.concat home ".truss") "bin"
              | None ->
                  Outcome.raise_cannot_run
                    "No install directory: set HOME, TRUSS_HOME, or TRUSS_BIN, or pass --root.")))

let validate_binary_name name =
  if name = "" || name = "." || name = ".." || String.contains name '/' then
    Outcome.raise_cannot_run "Invalid binary name `%s`." name;
  name

let is_directory_on_path directory =
  let target = Shown_path.resolve_real_path directory in
  match read_nonempty_env "PATH" with
  | None -> false
  | Some path_value ->
      List.exists
        (fun entry -> entry <> "" && Shown_path.resolve_real_path entry = target)
        (String.split_on_char ':' path_value)

let default_binary_name package =
  String.map (function '_' -> '-' | character -> character) (Path.show_package package)

let install ~path ~root ~name =
  let snapshot, packages = Command_packages.load (Option.value path ~default:".") in
  let package = Command_packages.require_one packages in
  let binary_name =
    validate_binary_name (Option.value name ~default:(default_binary_name package))
  in
  let bin_directory = resolve_install_bin_directory ~root in
  File_system.make_directory bin_directory;
  let destination = Filename.concat bin_directory binary_name in
  let staging =
    Filename.concat bin_directory (Printf.sprintf ".%s.%d.partial" binary_name (Unix.getpid ()))
  in
  let report =
    Fun.protect
      ~finally:(fun () -> File_system.remove staging)
      (fun () ->
        let _, report =
          build_program snapshot packages Release ~skip_proofs:false ~output:staging ~is_kept:false
        in
        Sys.rename staging destination;
        report)
  in
  if Output.json () then
    Json.print (Report.make_document report [ ("output", Json.String destination) ])
  else begin
    Output.printf "Installed %s.\n" destination;
    if not (is_directory_on_path bin_directory) then
      Output.eprintf "Note: %s is not in PATH. Add it to PATH to run %s directly.\n" bin_directory
        binary_name
  end;
  Outcome.Exit 0
