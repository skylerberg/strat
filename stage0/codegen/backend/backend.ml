type profile = Profile.t = Development | Release
type lowered_lookups = Lowering.lowered_lookups

let raise_bug format = Compiler_bug.raise_bug ~stage:"Backend" format

module Item_table = Hashtbl.Make (Lowered.Item)

type 'value ran = 'value Lowering.ran =
  | Ran of 'value
  | Unfinished of Catalog.Codegen.stop
  | Stopped of Catalog.Codegen.stop
  | Computed_at_start

type progress =
  | Compiling of { compiled : int; total : int }
  | Linking of { objects : int }
  | Evaluating of { evaluations : int }
  | Running of { tests : int }
  | Started of { test : int }
  | Ended of { test : int; record : Test_report.record }

type t = {
  lookups : lowered_lookups;
  positions : Lowering.Positions.t;
  c_compiler : C_compiler.t;
  profile : profile;
  show_file : Path.file -> string;
  evaluation_cpu_time_limit_ms : int;
  programs : string;
  lowered : Lowering.lowered Item_table.t;
  attempted : unit Item_table.t;
  report_progress : progress -> unit;
}

let make_positions (lookups : lowered_lookups) =
  Lowering.Positions.create ~find_key:lookups.interface.find_key ~source:lookups.source
    ~read_source:lookups.read_source

let make_env backend = Lowering.make_env backend.lookups.system backend.lookups.interface

exception Cannot_build of Catalog.Codegen.failure

let raise_cannot_build failure = raise (Cannot_build failure)

let make_evaluated : Lowered.Item.t -> Catalog.Codegen.evaluated = function
  | Constant { path; _ } -> Constant path
  | Assertion { definition; condition } -> Assertion { definition; condition }
  | item -> raise_bug "%s is not evaluated" (Lowered.Item.to_string item)

let stop_evaluation evaluated stop =
  Catalog.Codegen.Evaluation_stopped { evaluated = make_evaluated evaluated; stop }

type location = Lowering.Positions.location = { file : Path.file; line : int; column : int }

let locate_todo_type (lookups : lowered_lookups) positions (path : Path.t) =
  match lookups.find_type_name_offset path with
  | Some offset -> Lowering.Positions.locate positions path offset
  | None ->
      raise_bug "%s is reached as a type defined as todo, and has no definition" (Path.show path)

let resolve_position backend site : Emit_c.position =
  let { file; line; column } = Lowering.Positions.locate_site backend.positions site in
  { file = backend.show_file file; line; column }

let describe_failure backend failure =
  Catalog.Codegen_description.describe_failure ~show_file:backend.show_file failure

let raise_unsupported backend (unsupported : Lowering.unsupported) =
  raise_cannot_build
    (Unsupported
       {
         construct = unsupported.construct;
         location = Option.map (Lowering.Positions.locate_site backend.positions) unsupported.at;
       })

let locate_todo_types backend todo_types =
  List.map
    (fun path : Catalog.Codegen.todo_type ->
      { type_ = path; location = locate_todo_type backend.lookups backend.positions path })
    todo_types

let raise_unbuildable backend : Lowering.unbuildable -> 'never = function
  | Unsupported unsupported -> raise_unsupported backend unsupported
  | Todo_types todo_types -> raise_cannot_build (Todo_types (locate_todo_types backend todo_types))

let list_todo_types (lookups : lowered_lookups) root =
  match lookups.read_test_key root with
  | Error (Todo_types todo_types) -> todo_types
  | Ok _ | Error (Unsupported _) -> []

let read_lowered backend item =
  match Item_table.find_opt backend.lowered item with
  | Some lowered -> lowered
  | None -> (
      match backend.lookups.find_lowered item with
      | Some (Ok lowered) ->
          Item_table.replace backend.lowered item lowered;
          lowered
      | Some (Error unbuildable) -> raise_unbuildable backend unbuildable
      | None -> raise_bug "%s is requested from code with errors" (Lowered.Item.to_string item))

let programs_built = Atomic.make 0

let make_program_path backend =
  Filename.concat backend.programs
    (Printf.sprintf "program-%d-%d" (Unix.getpid ()) (Atomic.fetch_and_add programs_built 1))

let wall_clock_factor = 30

let list_needed_evaluators backend roots =
  List.filter_map
    (function
      | Lowering.Evaluated { evaluator; _ } -> Some evaluator
      | Unit _ -> None
      | Unbuildable unbuildable -> raise_unbuildable backend unbuildable)
    (backend.lookups.list_linked backend.profile roots)

let reads_seed backend evaluator =
  List.exists
    (fun (fragment, _) -> Emit_c.reads_seed fragment)
    (Emit_c.trace_reachable
       ~lookup:(fun item ->
         match backend.lookups.find_lowered item with
         | Some (Ok (Compiled fragment | Folded (_, fragment))) -> Some fragment
         | Some (Ok (Evaluate (evaluator, _))) -> (
             match backend.lookups.find_lowered evaluator with
             | Some (Ok (Compiled fragment)) -> Some fragment
             | Some (Ok (Folded _ | Evaluate _) | Error _) | None -> None)
         | Some (Error _) | None -> None)
       [ evaluator ])

let read_evaluated : Lowered.Item.t -> Lowered.Item.t = function
  | Evaluator evaluated -> evaluated
  | item -> raise_bug "%s is no evaluator" (Lowered.Item.to_string item)

let find_run backend evaluator =
  let evaluated = read_evaluated evaluator in
  match backend.lookups.find_evaluation evaluated with
  | Some (Ran _ | Computed_at_start) as run -> run
  | Some (Unfinished _ | Stopped _) as run when Item_table.mem backend.attempted evaluated -> run
  | Some (Unfinished _ | Stopped _) | None -> None

let record_run backend evaluator run =
  let evaluated = read_evaluated evaluator in
  Item_table.replace backend.attempted evaluated ();
  backend.lookups.record_evaluation evaluated run

let compile_fragment backend item =
  let compiled =
    match read_lowered backend item with
    | Compiled fragment | Folded (_, fragment) -> fragment
    | Evaluate (evaluator, ty) -> (
        match find_run backend evaluator with
        | Some (Ran encoded) -> Lowering.make_data (make_env backend) item ty encoded
        | Some Computed_at_start -> Lowering.make_computed_at_start (make_env backend) item ty
        | Some (Unfinished stop | Stopped stop) -> raise_cannot_build (stop_evaluation item stop)
        | None -> raise_bug "%s is compiled before it is evaluated" (Lowered.Item.to_string item))
  in
  if not (Lowered.Item.equal (Emit_c.item compiled) item) then
    raise_bug "%s compiled to %s" (Lowered.Item.to_string item)
      (Lowered.Item.to_string (Emit_c.item compiled));
  compiled

module Test_report = Test_report

let run_test_program ?on_start program ~count on_record =
  let is_reported = Array.make count false in
  let reader =
    Test_report.make_reader ~tests:count ?on_start (fun number record ->
        is_reported.(number) <- true;
        on_record number record)
  in
  let status, _, errors =
    Fun.protect
      ~finally:(fun () -> try Sys.remove program with Sys_error _ -> ())
      (fun () -> Process.run ~input:"" ~on_output:(Test_report.feed reader) program [])
  in
  if Array.mem false is_reported then raise_cannot_build (Test_program_ended { status; errors })

let make_run (record : Test_report.record) =
  let end_with ending =
    Catalog.Codegen.Ended { ending; message = Option.value record.message ~default:"" }
  in
  match record.outcome with
  | Passed -> Ran (Option.value record.output ~default:"")
  | Incomplete -> Unfinished (end_with Incomplete)
  | Panicked -> Stopped (end_with Panicked)
  | Failed -> Stopped (end_with Assertion_failed)
  | Timed_out -> Stopped (end_with Timed_out)
  | Crashed -> Stopped (end_with Crashed)

let unit_texts_read = Atomic.make 0
let batch_size = 64

let split_batches size items =
  let rec partition batches current count = function
    | [] -> List.rev (if current = [] then batches else List.rev current :: batches)
    | item :: rest ->
        if count = size then partition (List.rev current :: batches) [ item ] 1 rest
        else partition batches (item :: current) (count + 1) rest
  in
  partition [] [] 0 items

let make_batch_source backend ~lock ~make_worker_env ~use_shared_header index items :
    C_compiler.source =
  match items with
  | [ (item, text_hash) ] ->
      {
        name = Lowered.Item.to_string item;
        contents = Code;
        uses_header = false;
        text_hash;
        read_text =
          (fun () ->
            Atomic.incr unit_texts_read;
            Mutex.protect lock (fun () -> backend.lookups.read_unit_text backend.profile item));
      }
  | _ ->
      let batch_prefix = if use_shared_header then "batch-v2:" else "batch-v1:" in
      let text_hash =
        C_compiler.hash_text (String.concat "" (batch_prefix :: List.map snd items))
      in
      {
        name = Printf.sprintf "batch %d (%d items)" index (List.length items);
        contents = Code;
        uses_header = use_shared_header;
        text_hash;
        read_text =
          (fun () ->
            Atomic.incr unit_texts_read;
            let fragments =
              Mutex.protect lock (fun () ->
                  List.map (fun (item, _) -> compile_fragment backend item) items)
            in
            Emit_c.render_units ~shared_types:use_shared_header (make_worker_env ()) backend.profile
              ~resolve_position:(fun site ->
                Mutex.protect lock (fun () -> resolve_position backend site))
              ~is_worked_on:(fun package ->
                Mutex.protect lock (fun () -> backend.lookups.is_worked_on package))
              ~find_fragment:(fun called ->
                Mutex.protect lock (fun () ->
                    match backend.lookups.find_lowered called with
                    | Some (Ok (Compiled copy | Folded (_, copy))) -> Some copy
                    | Some (Ok (Evaluate _) | Error _) | None -> None))
              fragments);
      }

let rec build ?(tests = false) ?dsym_bundle backend ~roots ~startup ~output =
  let linked = list_linked backend roots in
  let uses_sqlite = List.exists (fun (_, _, _, uses_sqlite) -> uses_sqlite) linked in
  let startup = startup ~initializers:(order_initializers backend linked) in
  let sorted_units =
    List.sort
      (fun (left_item, _, _, _) (right_item, _, _, _) ->
        String.compare (Emit_c.make_symbol left_item) (Emit_c.make_symbol right_item))
      linked
  in
  let batches =
    split_batches batch_size
      (List.map (fun (item, text_hash, _, _) -> (item, text_hash)) sorted_units)
  in
  let lock = Mutex.create () in
  let base_env = make_env backend in
  let make_worker_env () =
    Memory_layout.create backend.lookups.system ~compute_shape:(fun _ ty ->
        Mutex.protect lock (fun () -> Memory_layout.compute_shape base_env ty))
  in
  let shared_header () =
    let fragments =
      Mutex.protect lock (fun () ->
          List.map (fun (item, _, _, _) -> compile_fragment backend item) sorted_units)
    in
    Emit_c.render_types_header (make_worker_env ()) backend.profile fragments
  in
  let use_shared_header =
    List.length (List.filter (function [ _ ] -> false | _ -> true) batches) > 1
  in
  let sqlite_sources =
    if uses_sqlite then
      [ C_compiler.make_source ~name:"sqlite runtime" Code Startup.render_sqlite_runtime ]
    else []
  in
  let libraries = if uses_sqlite then [ "-lsqlite3" ] else [] in
  let sources =
    C_compiler.make_source ~name:"the runtime" Code (Startup.render_runtime ~tests)
    :: sqlite_sources
    @ List.mapi (make_batch_source backend ~lock ~make_worker_env ~use_shared_header) batches
    @ [
        C_compiler.make_source ~name:"startup" Code startup;
        C_compiler.make_source ~name:"sites" Data
          (Emit_c.render_sites_file ~resolve_position:(resolve_position backend)
             (List.concat_map (fun (_, _, sites, _) -> sites) linked));
      ]
  in
  match
    C_compiler.build_executable
      ~report_progress:(function
        | C_compiler.Compiling { compiled; total } ->
            backend.report_progress (Compiling { compiled; total })
        | C_compiler.Linking { objects } -> backend.report_progress (Linking { objects }))
      ?dsym_bundle ~shared_header ~libraries backend.c_compiler backend.profile ~sources ~output
  with
  | Ok () -> ()
  | Error message -> raise_cannot_build (C_compiler_failed message)

and order_initializers backend linked =
  let initialized =
    List.filter_map
      (fun (item, _, _, _) ->
        match item with Lowered.Item.Initializer constant -> Some constant | _ -> None)
      linked
  in
  let reads_constants constant =
    List.filter
      (fun read ->
        (not (Lowered.Item.equal read constant))
        && List.exists (Lowered.Item.equal read) initialized)
      (Emit_c.references (compile_fragment backend (Initializer constant)))
  in
  let rec order ordered pending =
    match
      List.partition
        (fun constant ->
          List.for_all
            (fun read -> List.exists (Lowered.Item.equal read) ordered)
            (reads_constants constant))
        pending
    with
    | [], [] -> List.rev ordered
    | [], _ :: _ -> raise_bug "constants computed at the start read each other"
    | ready, rest -> order (List.rev_append ready ordered) rest
  in
  List.map
    (fun constant -> Emit_c.make_symbol (Initializer constant))
    (order [] (List.sort Lowered.Item.compare initialized))

and list_linked backend roots =
  let linked = backend.lookups.list_linked backend.profile roots in
  match
    List.filter_map
      (function
        | Lowering.Evaluated { evaluator; _ } when Option.is_none (find_run backend evaluator) ->
            Some evaluator
        | Evaluated _ | Unit _ | Unbuildable _ -> None)
      linked
  with
  | _ :: _ as evaluators ->
      run_evaluators backend evaluators;
      list_linked backend roots
  | [] ->
      List.map
        (function
          | Lowering.Unit { item; text_hash; sites; uses_sqlite } ->
              (item, text_hash, sites, uses_sqlite)
          | Evaluated { item; evaluator } -> (
              match find_run backend evaluator with
              | Some (Unfinished stop | Stopped stop) ->
                  raise_cannot_build (stop_evaluation item stop)
              | Some (Ran _ | Computed_at_start) | None ->
                  raise_bug "%s is evaluated, and has no unit" (Lowered.Item.to_string item))
          | Unbuildable unbuildable -> raise_unbuildable backend unbuildable)
        linked

and build_test_program ?(cpu_time_limit_ms = 0) backend ~time_limit_ms ~is_evaluation ~roots ~output
    =
  build backend ~tests:true ~roots:(Lowering.test_runner :: roots)
    ~startup:
      (Startup.render_tests_start ~time_limit_ms ~cpu_time_limit_ms ~is_evaluation
         ~runner:(Emit_c.make_symbol Lowering.test_runner)
         (List.map Emit_c.make_symbol roots))
    ~output

and run_evaluators backend evaluators =
  let backend = { backend with profile = Development } in
  let has_run evaluator = Option.is_some (find_run backend evaluator) in
  let dependencies = Item_table.create 16 in
  let rec note_dependencies dependents evaluator =
    if List.exists (Lowered.Item.equal evaluator) dependents then
      match evaluator with
      | Evaluator (Constant { path; _ }) ->
          record_run backend evaluator (Unfinished (Depends_on_itself path))
      | _ ->
          raise_bug "%s is evaluated by code that reads its result"
            (Lowered.Item.to_string evaluator)
    else if not (has_run evaluator || Item_table.mem dependencies evaluator) then
      match list_needed_evaluators backend [ evaluator; Lowering.test_runner ] with
      | needed ->
          Item_table.replace dependencies evaluator needed;
          List.iter (note_dependencies (evaluator :: dependents)) needed
      | exception Cannot_build failure ->
          record_run backend evaluator (Stopped (Unbuildable failure))
  in
  List.iter (note_dependencies []) evaluators;
  let start_or_stop : Lowered.Item.t -> Lowering.evaluation = function
    | Evaluator (Constant _) -> Computed_at_start
    | _ -> Stopped Depends_on_seed
  in
  let find_run_without_a_program evaluator =
    List.find_map
      (fun needed ->
        match find_run backend needed with
        | Some (Ran _) -> None
        | Some Computed_at_start -> Some (start_or_stop evaluator)
        | Some (Unfinished stop) -> Some (Unfinished stop)
        | Some (Stopped stop) ->
            Some (Stopped (Unbuildable (stop_evaluation (read_evaluated needed) stop)))
        | None -> raise_bug "%s is needed before it is evaluated" (Lowered.Item.to_string needed))
      (Item_table.find dependencies evaluator)
  in
  let run_in_one_program ready =
    let runnable =
      Array.of_list
        (List.filter
           (fun evaluator ->
             match find_run_without_a_program evaluator with
             | Some run ->
                 record_run backend evaluator run;
                 false
             | None when reads_seed backend evaluator ->
                 record_run backend evaluator (start_or_stop evaluator);
                 false
             | None -> true)
           ready)
    in
    if Array.length runnable > 0 then begin
      let cpu_time_limit_ms = max 1 backend.evaluation_cpu_time_limit_ms in
      let program = make_program_path backend in
      build_test_program backend ~cpu_time_limit_ms ~is_evaluation:true
        ~time_limit_ms:(wall_clock_factor * cpu_time_limit_ms)
        ~roots:(Array.to_list runnable) ~output:program;
      backend.report_progress (Evaluating { evaluations = Array.length runnable });
      run_test_program program ~count:(Array.length runnable) (fun number record ->
          record_run backend runnable.(number) (make_run record))
    end
  in
  let rec run_ready () =
    let pending =
      Item_table.fold
        (fun evaluator needed pending ->
          if has_run evaluator then pending else (evaluator, needed) :: pending)
        dependencies []
    in
    match
      List.filter_map
        (fun (evaluator, needed) -> if List.for_all has_run needed then Some evaluator else None)
        pending
    with
    | [] -> if pending <> [] then raise_bug "evaluations wait for each other's results"
    | ready ->
        run_in_one_program (List.sort Lowered.Item.compare ready);
        run_ready ()
  in
  run_ready ()

let capture_failure work =
  match work () with
  | result -> Ok result
  | exception Cannot_build failure -> Error failure
  | exception Test_report.Malformed message ->
      Error (Catalog.Codegen.Unreadable_test_report message)

let is_silent_pass (record : Test_report.record) =
  record.outcome = Passed && record.message = None && record.echo = None && record.output = None

let make_cached_record (pass : Lowering.test_pass) =
  {
    Test_report.outcome = Passed;
    message = None;
    echo = None;
    output = None;
    microseconds = pass.microseconds;
    cached = true;
  }

let make_incomplete_record backend failure =
  {
    Test_report.outcome = Incomplete;
    message = Some (describe_failure backend failure);
    echo = None;
    output = None;
    microseconds = 0;
    cached = false;
  }

let rec read_executed_fragment (lookups : lowered_lookups) item =
  match lookups.find_lowered item with
  | Some (Ok (Compiled fragment | Folded (_, fragment))) -> Some fragment
  | Some (Ok (Evaluate (evaluator, _))) -> read_executed_fragment lookups evaluator
  | Some (Error _) | None -> None

let trace_item lookups item =
  Emit_c.trace_reachable ~lookup:(read_executed_fragment lookups) [ item ]

let find_unfinished backend evaluators =
  List.find_map
    (fun evaluator ->
      match find_run backend evaluator with
      | Some (Unfinished stop) -> Some (read_evaluated evaluator, stop)
      | Some (Ran _ | Stopped _ | Computed_at_start) | None -> None)
    evaluators

let run_tests ?(rerun = false) backend ~time_limit_ms tests =
  capture_failure @@ fun () ->
  let report_progress = backend.report_progress in
  let compiler_fingerprint = C_compiler.make_fingerprint backend.c_compiler backend.profile in
  let roots = List.map Lowering.make_root tests in
  let find_pass root =
    match backend.lookups.find_test_pass root with
    | Some pass when pass.compiler_fingerprint = compiler_fingerprint -> Some pass
    | Some _ | None -> None
  in
  let known =
    List.mapi
      (fun index (test, root) ->
        match list_todo_types backend.lookups root with
        | _ :: _ as todo_types ->
            ( index,
              root,
              false,
              Some
                (make_incomplete_record backend (Todo_types (locate_todo_types backend todo_types)))
            )
        | [] ->
            let is_recordable =
              not (Interface.Definition.is_external_test backend.lookups.interface test)
            in
            let known_record =
              if is_recordable && not rerun then Option.map make_cached_record (find_pass root)
              else None
            in
            (index, root, is_recordable, known_record))
      (List.combine tests roots)
  in
  List.iter
    (fun (index, _, _, known_record) ->
      Option.iter (fun record -> report_progress (Ended { test = index; record })) known_record)
    known;
  let fresh = Hashtbl.create 16 in
  let end_test index record =
    Hashtbl.replace fresh index record;
    report_progress (Ended { test = index; record })
  in
  let missing = List.filter (fun (_, _, _, known_record) -> known_record = None) known in
  let needed = list_needed_evaluators backend (List.map (fun (_, root, _, _) -> root) missing) in
  run_evaluators backend needed;
  let runnable =
    Array.of_list
      (if Option.is_some (find_unfinished backend needed) then
         List.filter
           (fun (index, root, _, _) ->
             match find_unfinished backend (list_needed_evaluators backend [ root ]) with
             | Some (evaluated, stop) ->
                 end_test index (make_incomplete_record backend (stop_evaluation evaluated stop));
                 false
             | None -> true)
           missing
       else missing)
  in
  if Array.length runnable > 0 then begin
    let program = make_program_path backend in
    build_test_program backend ~time_limit_ms ~is_evaluation:false
      ~roots:(Array.to_list (Array.map (fun (_, root, _, _) -> root) runnable))
      ~output:program;
    report_progress (Running { tests = Array.length runnable });
    let read_test_index number =
      let index, _, _, _ = runnable.(number) in
      index
    in
    run_test_program program ~count:(Array.length runnable)
      ~on_start:(fun number -> report_progress (Started { test = read_test_index number }))
      (fun number record ->
        let _, root, is_recordable, _ = runnable.(number) in
        if is_recordable then
          backend.lookups.record_test_run root
            (if is_silent_pass record then
               Some { compiler_fingerprint; microseconds = record.microseconds }
             else None);
        end_test (read_test_index number) record)
  end;
  List.map
    (fun (index, _, _, known_record) ->
      match known_record with
      | Some record -> record
      | None -> (
          match Hashtbl.find_opt fresh index with
          | Some record -> record
          | None -> raise_bug "the test %d has no result" index))
    known

type unshippable = { failure : [ `Todo | `Echo ]; location : location; way : Path.t list }

let trace_root lookups root = trace_item lookups (Lowering.make_root root)

let list_reached_definitions lookups root =
  List.sort_uniq Path.compare
    (List.filter_map
       (fun (_, way) ->
         match List.rev way with
         | ((Lowered.Item.Code _ | Constant _ | Generated (Program_main _ | Test_main _)) as item)
           :: _ ->
             Lowered.Item.find_definition item
         | _ -> None)
       (trace_root lookups root))

let list_unshippable (lookups : lowered_lookups) ~main =
  let reached = trace_root lookups main in
  let positions = make_positions lookups in
  begin
    let list_definitions keys =
      List.fold_left
        (fun acc (item : Lowered.Item.t) ->
          match item with
          | (Code _ | Constant _) as code -> (
              match (Lowered.Item.find_definition code, acc) with
              | Some path, last :: _ when Path.equal last path -> acc
              | Some path, _ -> path :: acc
              | None, _ -> acc)
          | _ -> acc)
        [ main ] keys
      |> List.rev
    in
    let reports =
      List.map
        (fun path ->
          {
            failure = `Todo;
            location = locate_todo_type lookups positions path;
            way = [ main; path ];
          })
        (list_todo_types lookups (Lowering.make_root main))
      @ List.concat_map
          (fun (compiled, keys) ->
            List.map
              (fun (failure, site) ->
                {
                  failure = (match failure with Emit_c.Echo -> `Echo | Todo -> `Todo);
                  location = Lowering.Positions.locate_site positions site;
                  way = list_definitions keys;
                })
              (Emit_c.failures compiled))
          reached
    in
    List.sort_uniq
      (fun left right -> compare (left.location, left.failure) (right.location, right.failure))
      reports
    |> List.fold_left
         (fun acc report ->
           match acc with
           | last :: _ when last.location = report.location -> acc
           | _ -> report :: acc)
         []
    |> List.rev
  end

let make_program_root backend ~main =
  let root = Lowering.make_root main in
  match list_todo_types backend.lookups root with
  | [] -> root
  | todo_types ->
      raise_cannot_build (Todo_types_reached_by_main (locate_todo_types backend todo_types))

let build_program backend ~main ~output ~is_kept =
  capture_failure @@ fun () ->
  let root = make_program_root backend ~main in
  let dsym_bundle =
    match (backend.profile, backend.lookups.system.os) with
    | Release, Macos when is_kept -> Some (output ^ ".dSYM")
    | _ -> None
  in
  build ?dsym_bundle backend ~roots:[ root ]
    ~startup:(Startup.render_program_start (Emit_c.make_symbol root))
    ~output

let evaluate backend evaluated =
  let lowered =
    List.map (fun item -> capture_failure (fun () -> read_lowered backend item)) evaluated
  in
  let ran =
    capture_failure (fun () ->
        run_evaluators backend
          (List.filter_map
             (function Ok (Lowering.Evaluate (evaluator, _)) -> Some evaluator | _ -> None)
             lowered))
  in
  let stop item failure =
    backend.lookups.record_evaluation item (Stopped (Unbuildable failure));
    Stopped (Catalog.Codegen.Unbuildable failure)
  in
  List.map2
    (fun item (lowered : (Lowering.lowered, Catalog.Codegen.failure) result) ->
      match (lowered, ran) with
      | Error failure, _ | Ok (Evaluate _), Error failure -> stop item failure
      | Ok (Folded (data, _)), _ -> Ran data.value
      | Ok (Evaluate (evaluator, ty)), Ok () -> (
          match find_run backend evaluator with
          | Some (Ran encoded) -> Ran (Lowering.Encoding.decode (make_env backend) ty encoded)
          | Some (Unfinished stop) -> Unfinished stop
          | Some (Stopped stop) -> Stopped stop
          | Some Computed_at_start -> Stopped Depends_on_seed
          | None -> raise_bug "%s is not evaluated" (Lowered.Item.to_string item))
      | Ok (Compiled _), _ -> raise_bug "%s is lowered to code" (Lowered.Item.to_string item))
    evaluated lowered

let create ?(show_file = Path.show_file) ?(evaluation_cpu_time_limit_ms = 10_000)
    ?(programs = Filename.get_temp_dir_name ()) ?(report_progress = ignore) lookups c_compiler
    profile =
  {
    lookups;
    positions = make_positions lookups;
    c_compiler;
    profile;
    show_file;
    evaluation_cpu_time_limit_ms;
    programs;
    lowered = Item_table.create 64;
    attempted = Item_table.create 8;
    report_progress;
  }

module For_testing = struct
  let is_folded backend path =
    match read_lowered backend (Lowered.Item.make_constant path) with
    | Folded _ -> true
    | Evaluate _ -> false
    | Compiled _ -> raise_bug "%s is not a constant" (Path.show path)

  let build_test_program backend ~time_limit_ms roots ~output =
    capture_failure (fun () ->
        build_test_program backend ~time_limit_ms ~is_evaluation:false ~roots ~output)

  let compile_fragment backend item =
    run_evaluators backend (list_needed_evaluators backend [ item ]);
    compile_fragment backend item

  let render_unit backend item =
    Emit_c.render_file (make_env backend) backend.profile
      ~resolve_position:(resolve_position backend)
      [ (compile_fragment backend item, External) ]

  let count_built_programs () = Atomic.get programs_built
  let count_unit_texts_read () = Atomic.get unit_texts_read
end
