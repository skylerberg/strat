type test = { path : Path.t; module_ : Path.module_; name : string; file : string; line : int }

let select snapshot database packages ~paths ~match_ =
  let names = Database.make_name_lookups database in
  let source_lookups = Database.make_source_lookups database in
  List.concat_map
    (fun (file : Path.file) ->
      let source = Command_packages.read_source snapshot database file in
      List.filter_map
        (fun (declaration : Names.declaration) ->
          match declaration.key.path with
          | Test { name; _ }
            when declaration.key.ordinal = 0
                 && match match_ with Some text -> String.includes ~affix:text name | None -> true
            ->
              let line =
                fst
                  (Source.compute_position source (source_lookups.read_place declaration.key).base)
              in
              Some
                {
                  path = declaration.key.path;
                  module_ = file.module_;
                  name;
                  file = Source.path source;
                  line;
                }
          | _ -> None)
        (names.list_declarations_in file))
    (Command_packages.select_files snapshot packages paths)

let label_test test = Path.show_module test.module_ ^ " " ^ Truss_literal.quote test.name
let show_seconds microseconds = Printf.sprintf "%.1fs" (float microseconds /. 1e6)

let print_indented ?(indent = 4) text =
  let prefix = String.make indent ' ' in
  String.split_on_char '\n' text
  |> List.filter (( <> ) "")
  |> List.iter (fun line -> Output.print_line (prefix ^ line))

let summarize (records : Backend.Test_report.record list) =
  let count outcome =
    List.length
      (List.filter (fun (record : Backend.Test_report.record) -> record.outcome = outcome) records)
  in
  let cached =
    List.length (List.filter (fun (record : Backend.Test_report.record) -> record.cached) records)
  in
  List.filter_map
    (fun outcome ->
      match count outcome with
      | 0 -> None
      | count ->
          let words = Backend.Test_report.show_outcome outcome in
          let words = String.map (function '_' -> ' ' | character -> character) words in
          if outcome = Passed && cached > 0 then
            Some (Printf.sprintf "%d %s (%d cached)" count words cached)
          else Some (Printf.sprintf "%d %s" count words))
    [ Passed; Failed; Panicked; Incomplete; Timed_out; Crashed ]
  |> String.concat ", "

type timings = { check : int; build : int; tests : int; total : int }

let print_report tests (records : Backend.Test_report.record list) ~timings:show_timings timings =
  let is_listed (record : Backend.Test_report.record) =
    record.outcome <> Passed || record.echo <> None
  in
  List.iter2
    (fun test (record : Backend.Test_report.record) ->
      if is_listed record then begin
        Output.printf "%s: %s\n" (label_test test) (Backend.Test_report.show_outcome record.outcome);
        Option.iter print_indented record.message;
        Option.iter print_indented record.echo;
        if record.outcome <> Passed then
          Option.iter
            (fun output ->
              Output.print_line "    output:";
              print_indented ~indent:6 output)
            record.output
      end)
    tests records;
  if List.exists is_listed records then Output.print_line "";
  if show_timings then begin
    let rows =
      List.combine tests records
      |> List.stable_sort
           (fun
             (_, (left : Backend.Test_report.record)) (_, (right : Backend.Test_report.record)) ->
             compare right.microseconds left.microseconds)
    in
    let shown =
      List.map
        (fun (_, (record : Backend.Test_report.record)) -> Output.show_duration record.microseconds)
        rows
    in
    let width = List.fold_left (fun widest name -> max widest (String.length name)) 0 shown in
    List.iter2
      (fun (test, (record : Backend.Test_report.record)) text ->
        Output.printf "%*s  %s%s\n" width text (label_test test)
          (if record.cached then "  cached" else ""))
      rows shown;
    Output.print_line ""
  end;
  Output.printf "%s in %s (check %s, build %s, tests %s)\n"
    (if records = [] then "No tests" else summarize records)
    (show_seconds timings.total) (show_seconds timings.check) (show_seconds timings.build)
    (show_seconds timings.tests)

let test_json test (record : Backend.Test_report.record) =
  Json.Object
    [
      ("module", Json.String (Path.show_module test.module_));
      ("name", Json.String test.name);
      ("file", Json.String test.file);
      ("line", Json.Int test.line);
      ("outcome", Json.String (Backend.Test_report.show_outcome record.outcome));
      ("cached", Json.Bool record.cached);
      ("microseconds", Json.Int record.microseconds);
      ("message", Json.encode_option (fun message -> Json.String message) record.message);
      ("echo", Json.encode_option (fun echo -> Json.String echo) record.echo);
      ("output", Json.encode_option (fun output -> Json.String output) record.output);
    ]

let encode_timings timings =
  Json.Object
    [
      ("check", Json.Int timings.check);
      ("build", Json.Int timings.build);
      ("tests", Json.Int timings.tests);
      ("total", Json.Int timings.total);
    ]

type test_run = { since : int; runnable : int; mutable ended : int }

type progress = {
  tests : test array;
  mutable not_passed : int;
  mutable test_run : test_run option;
  running : (int, int) Hashtbl.t;
}

let draw (progress : progress) (test_run : test_run) =
  let now = Output.read_microseconds () in
  let details =
    (if progress.not_passed > 0 then [ Printf.sprintf "%d not passed" progress.not_passed ] else [])
    @ [ show_seconds (now - test_run.since) ]
    @
    match
      Hashtbl.fold
        (fun test start oldest ->
          match oldest with
          | Some (_, oldest_start) when oldest_start <= start -> oldest
          | _ -> Some (test, start))
        progress.running None
    with
    | Some (test, start) ->
        [
          Printf.sprintf "running %s (%s)"
            (label_test progress.tests.(test))
            (show_seconds (now - start));
        ]
    | None -> []
  in
  Output.show_progress ~details "running tests" ~completed:test_run.ended ~total:test_run.runnable

let handle_progress progress ~build_ended (event : Backend.progress) =
  match event with
  | Compiling _ | Linking _ | Evaluating _ -> Workspace_backend.show_progress event
  | Running { tests } ->
      let now = Output.read_microseconds () in
      build_ended := Some now;
      let test_run = { since = now; runnable = tests; ended = 0 } in
      progress.test_run <- Some test_run;
      draw progress test_run
  | Started { test } ->
      Hashtbl.replace progress.running test (Output.read_microseconds ());
      Option.iter (draw progress) progress.test_run
  | Ended { test; record } ->
      Hashtbl.remove progress.running test;
      if record.outcome <> Passed then progress.not_passed <- progress.not_passed + 1;
      Option.iter
        (fun test_run ->
          test_run.ended <- test_run.ended + 1;
          draw progress test_run)
        progress.test_run

let run_tests ?rerun ?report_progress database snapshot packages tests =
  if tests = [] then []
  else
    let backend =
      Workspace_backend.create ?report_progress snapshot
        (Workspace_backend.require_lowered_lookups database packages)
        Development
    in
    let ran =
      Backend.run_tests ?rerun backend
        ~time_limit_ms:(Workspace.time_limit_ms snapshot)
        (List.map (fun test -> test.path) tests)
    in
    Output.end_stage ();
    match ran with
    | Ok records -> records
    | Error failure -> Outcome.raise_cannot_run "%s" (Backend.describe_failure backend failure)

let run ~paths ~match_ ~timings:show_timings ~rerun ~skip_proofs =
  let json = Output.json () in
  let started = Output.read_microseconds () in
  let snapshot, packages = Command_packages.load_current () in
  let database = Workspace.open_database snapshot in
  let report = Report.gather ~proofs:(not skip_proofs) database snapshot packages in
  let tests = select snapshot database packages ~paths ~match_ in
  Report.require_no_errors report;
  let checked = Output.read_microseconds () in
  let progress =
    { tests = Array.of_list tests; not_passed = 0; test_run = None; running = Hashtbl.create 16 }
  in
  let build_ended = ref None in
  let records =
    run_tests ~rerun
      ~report_progress:(handle_progress progress ~build_ended)
      database snapshot packages tests
  in
  let ended = Output.read_microseconds () in
  let build_end = Option.value !build_ended ~default:ended in
  let timings =
    {
      check = checked - started;
      build = build_end - checked;
      tests = ended - build_end;
      total = ended - started;
    }
  in
  if json then
    Json.print
      (Report.make_document report
         [
           ("tests", Json.List (List.map2 test_json tests records));
           ("timings", encode_timings timings);
         ])
  else print_report tests records ~timings:show_timings timings;
  if List.for_all (fun (record : Backend.Test_report.record) -> record.outcome = Passed) records
  then 0
  else 1
