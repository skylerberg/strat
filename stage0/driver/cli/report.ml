type file = { file : Path.file; source : Source.t; diagnostics : Diagnostic.t list }

type t = {
  checked : file list;
  proofs : Proofs.t Lazy.t option;
  proven : file list Lazy.t;
  problems : Project.problem list;
  holes : Holes.t list Lazy.t;
}

let make_shown_file snapshot database file diagnostics =
  match Description.select_shown diagnostics with
  | [] -> None
  | diagnostics ->
      Some { file; source = Command_packages.read_source snapshot database file; diagnostics }

let is_error_problem (problem : Project.problem) = Project_catalog.is_error problem.problem

let gather ~proofs database snapshot packages =
  let program_packages = Command_packages.list_program_packages snapshot packages in
  let files = Command_packages.list_files snapshot program_packages in
  let checked =
    List.filter_map
      (fun file ->
        make_shown_file snapshot database file (Database.list_file_diagnostics database file))
      files
  in
  let problems =
    Workspace.problems snapshot
    @ Workspace.list_dependency_problems snapshot database
    @ List.map
        (fun (file, package, (problem : Database.manifest_problem)) ->
          {
            Project.file;
            line = None;
            problem =
              (match problem with
              | Not_a_capability { dependency; capability } ->
                  Ungranted_capability { dependency; capability }
              | Unused_dependency dependency -> Unused_dependency { package; dependency });
          })
        (Command_packages.list_manifest_problems snapshot database packages)
  in
  let has_checking_errors =
    List.exists is_error_problem problems
    || List.exists (fun file -> List.exists Diagnostic.is_error file.diagnostics) checked
  in
  let proofs =
    if proofs && not has_checking_errors then
      Some (lazy (Proofs.check database snapshot packages (In_packages program_packages)))
    else None
  in
  {
    checked;
    proofs;
    proven =
      lazy
        (match proofs with
        | Some proofs ->
            let proofs = Lazy.force proofs in
            List.filter_map
              (fun file ->
                make_shown_file snapshot database file (Proofs.list_diagnostics proofs file))
              files
        | None -> []);
    problems;
    holes = lazy (Holes.gather snapshot database files);
  }

let of_files files =
  {
    checked = files;
    proofs = None;
    proven = Lazy.from_val [];
    problems = [];
    holes = Lazy.from_val [];
  }

let force_proofs report = Option.map Lazy.force report.proofs
let list_files report = report.checked @ Lazy.force report.proven
let list_diagnostics report = List.concat_map (fun file -> file.diagnostics) (list_files report)

let count_errors report =
  List.length (List.filter is_error_problem report.problems)
  + List.length (List.filter Diagnostic.is_error (list_diagnostics report))

let count_warnings report =
  List.length (List.filter (fun problem -> not (is_error_problem problem)) report.problems)
  + List.length
      (List.filter
         (fun diagnostic -> not (Diagnostic.is_error diagnostic))
         (list_diagnostics report))

let has_errors report = count_errors report > 0

let to_json report =
  List.concat_map
    (fun file ->
      List.map
        (fun diagnostic -> Json.Raw (Diagnostic.to_json_object file.source diagnostic))
        file.diagnostics)
    (list_files report)

let make_document ?(shows_holes = false) report fields =
  Json.make_document ~diagnostics:(to_json report)
    (( "problems",
       Json.List
         (List.map (fun problem -> Json.String (Project.show_problem problem)) report.problems) )
     :: fields
    @
    if shows_holes then [ ("holes", Json.List (List.map Holes.to_json (Lazy.force report.holes))) ]
    else [])

let print ?(shows_holes = false) report =
  let is_colored = Output.is_colored () in
  let print_files =
    List.iter (fun file ->
        List.iter
          (fun diagnostic -> Output.eprint (Diagnostic.render ~is_colored file.source diagnostic))
          file.diagnostics)
  in
  List.iter (fun problem -> Output.eprint (Project.show_problem problem ^ "\n\n")) report.problems;
  print_files report.checked;
  print_files (Lazy.force report.proven);
  let holes = Lazy.force report.holes in
  if shows_holes then List.iter (fun hole -> Output.eprint (Holes.render hole)) holes;
  let paint severity = Diagnostic.paint_severity ~is_colored severity in
  match
    List.filter_map
      (fun (count, singular, plural, paint) ->
        if count = 0 then None else Some (paint (Diagnostic.show_count count singular plural)))
      [
        (count_errors report, "error", "errors", paint Error);
        (count_warnings report, "warning", "warnings", paint Warning);
        (List.length holes, "hole", "holes", Fun.id);
      ]
  with
  | [] -> ()
  | counts -> Output.eprintf "%s\n" (Output.show_list counts)

exception Errors of t

let require_no_errors report =
  if has_errors report then raise (Errors report) else if not (Output.json ()) then print report
