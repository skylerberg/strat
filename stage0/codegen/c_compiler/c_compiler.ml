type t = {
  command : string;
  identity : string;
  system : Libc.system;
  x86_64_level : X86_64_level.t;
  added_flags : string list;
  debug_prefix_maps : (string * string) list;
  objects : string;
}

let command_variable = "TRUSS_CC"
let flags_variable = "TRUSS_CFLAGS"
let kept_source_variable = "TRUSS_KEEP_C"
let variables = [ command_variable; flags_variable; kept_source_variable ]

let find_variable name =
  match Sys.getenv_opt name with Some "" | None -> None | Some value -> Some value

let identify command =
  match Process.run command [ "--version" ] with
  | 0, version, _ -> Ok (String.trim version ^ "\n" ^ command)
  | _ -> Error (command ^ " --version failed")
  | exception Unix.Unix_error _ -> Error ("cannot run " ^ command)

let is_blank = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false

let split_flags text =
  let length = String.length text in
  let flag = Buffer.create length in
  let unclosed quote = Error (Printf.sprintf "%s has an unclosed %c quote" flags_variable quote) in
  let rec skip_blanks flags index =
    if index = length then Ok (List.rev flags)
    else if is_blank text.[index] then skip_blanks flags (index + 1)
    else scan_unquoted flags index
  and scan_unquoted flags index =
    if index = length || is_blank text.[index] then begin
      let completed = Buffer.contents flag in
      Buffer.clear flag;
      skip_blanks (completed :: flags) index
    end
    else
      match text.[index] with
      | '\'' -> scan_single_quoted flags (index + 1)
      | '"' -> scan_double_quoted flags (index + 1)
      | '\\' when index + 1 < length ->
          Buffer.add_char flag text.[index + 1];
          scan_unquoted flags (index + 2)
      | character ->
          Buffer.add_char flag character;
          scan_unquoted flags (index + 1)
  and scan_single_quoted flags index =
    match String.index_from_opt text index '\'' with
    | None -> unclosed '\''
    | Some close ->
        Buffer.add_string flag (String.sub text index (close - index));
        scan_unquoted flags (close + 1)
  and scan_double_quoted flags index =
    if index = length then unclosed '"'
    else
      match text.[index] with
      | '"' -> scan_unquoted flags (index + 1)
      | '\\' when index + 1 < length && (text.[index + 1] = '"' || text.[index + 1] = '\\') ->
          Buffer.add_char flag text.[index + 1];
          scan_double_quoted flags (index + 2)
      | character ->
          Buffer.add_char flag character;
          scan_double_quoted flags (index + 1)
  in
  skip_blanks [] 0

let find_added_flags () =
  match find_variable flags_variable with Some flags -> split_flags flags | None -> Ok []

let find ?(debug_prefix_maps = []) ~x86_64_level ~objects () =
  Result.bind (find_added_flags ()) @@ fun added_flags ->
  Result.bind Libc.host (fun system ->
      let rec identify_first errors = function
        | [] -> Error ("no C compiler found: " ^ String.concat "; " (List.rev errors))
        | command :: rest -> (
            match identify command with
            | Ok identity ->
                Ok
                  {
                    command;
                    identity;
                    system;
                    x86_64_level;
                    added_flags;
                    debug_prefix_maps;
                    objects;
                  }
            | Error error -> identify_first (error :: errors) rest)
      in
      identify_first []
        (match find_variable command_variable with
        | Some command -> [ command ]
        | None -> [ "clang"; "cc" ]))

let is_clang compiler = String.includes ~affix:"clang" compiler.identity

let required_flags =
  [
    "-std=c11";
    "-Werror=incompatible-pointer-types";
    "-Werror=int-conversion";
    "-Werror=implicit-function-declaration";
    "-fno-strict-aliasing";
    "-fno-finite-loops";
    "-ffp-contract=off";
    "-fno-fast-math";
    "-fno-trapping-math";
    "-fno-math-errno";
    "-fno-common";
    "-fvisibility=hidden";
    "-fno-exceptions";
    "-fno-asynchronous-unwind-tables";
  ]

let show_x86_64_architecture : X86_64_level.t -> string = function
  | V1 -> "x86-64"
  | V2 -> "x86-64-v2"
  | V3 -> "x86-64-v3"
  | V4 -> "x86-64-v4"

let list_target_flags compiler =
  (match compiler.system.architecture with
    | X86_64 -> [ "-march=" ^ show_x86_64_architecture compiler.x86_64_level ]
    | Arm64 -> [])
  @ match compiler.system.os with Linux -> [ "-fstack-clash-protection" ] | Macos -> []

type contents = Code | Data

let list_optimization_flags compiler (profile : Profile.t) contents =
  match (profile, contents) with
  | Development, (Code | Data) -> []
  | Release, Code -> [ "-O3"; (if is_clang compiler then "-flto=thin" else "-flto") ]
  | Release, Data -> [ "-O3" ]

let list_link_flags compiler profile =
  list_optimization_flags compiler profile Code @ compiler.added_flags

let list_profile_flags compiler : Profile.t -> string list = function
  | Development -> [ "-O1" ]
  | Release ->
      [ "-g1"; "-gno-column-info"; "-fno-omit-frame-pointer"; "-mno-omit-leaf-frame-pointer" ]
      @ List.map
          (fun (prefix, replacement) ->
            Printf.sprintf "-fdebug-prefix-map=%s=%s" prefix replacement)
          compiler.debug_prefix_maps

let list_compile_flags compiler profile contents =
  list_profile_flags compiler profile
  @ required_flags @ list_target_flags compiler
  @ list_optimization_flags compiler profile contents
  @ compiler.added_flags

let list_compilation_directory_flags : Profile.t -> string list = function
  | Development -> []
  | Release -> [ "-fdebug-prefix-map=" ^ Sys.getcwd () ^ "=." ]

let derive_fingerprint = Blake3.derive_key ~context:"truss 2026-11-17 C compiler fingerprint"

let make_flags_fingerprint compiler flags =
  derive_fingerprint
    (Cbor.encode
       (Cbor.Array
          [ Text compiler.identity; Cbor.Array (List.map (fun flag -> Cbor.Text flag) flags) ]))

let make_fingerprint compiler profile =
  make_flags_fingerprint compiler (list_compile_flags compiler profile Code)

type source = {
  name : string;
  contents : contents;
  uses_header : bool;
  text_hash : string;
  read_text : unit -> string;
}

let hash_text = Blake3.derive_key ~context:"truss 2026-11-22 translation unit text"

let make_source ?(uses_header = false) ~name contents text =
  { name; contents; uses_header; text_hash = hash_text text; read_text = (fun () -> text) }

let derive_object_key = Blake3.derive_key ~context:"truss 2026-11-22 object key"

let make_object_key ~fingerprint text_hash =
  Blake3.to_hex
    (derive_object_key (Cbor.encode (Cbor.Array [ Bytes fingerprint; Bytes text_hash ])))

let make_object_path compiler key = Filename.concat compiler.objects (key ^ ".o")

let compile compiler flags ~text ~output =
  match
    Process.run ~input:text compiler.command (flags @ [ "-x"; "c"; "-c"; "-"; "-o"; output ])
  with
  | 0, _, _ -> Ok ()
  | _, out, err -> Error (out ^ err)

type job = { source : source; flags : string list; object_path : string; is_missing : bool }

let make_job compiler profile (source : source) =
  let flags = list_compile_flags compiler profile source.contents in
  let key = make_object_key ~fingerprint:(make_flags_fingerprint compiler flags) source.text_hash in
  let object_path = make_object_path compiler key in
  { source; flags; object_path; is_missing = not (Sys.file_exists object_path) }

let partial_objects = Atomic.make 0

let with_precompiled_header compiler profile text body =
  let base =
    Filename.concat compiler.objects
      (Printf.sprintf "types.%d.%d" (Unix.getpid ()) (Atomic.fetch_and_add partial_objects 1))
  in
  let header_path = base ^ ".h" in
  let compiled_path, header_flags =
    if is_clang compiler then
      let pch_path = header_path ^ ".pch" in
      (pch_path, [ "-include-pch"; pch_path ])
    else (header_path ^ ".gch", [ "-include"; header_path ])
  in
  File_system.write header_path text;
  let flags = list_compile_flags compiler profile Code @ list_compilation_directory_flags profile in
  match
    Process.run compiler.command (flags @ [ "-x"; "c-header"; header_path; "-o"; compiled_path ])
  with
  | 0, _, _ ->
      let outcome =
        Fun.protect
          ~finally:(fun () -> try Sys.remove compiled_path with Sys_error _ -> ())
          (fun () -> body header_flags)
      in
      (if Result.is_ok outcome && Option.is_none (find_variable kept_source_variable) then
         try Sys.remove header_path with Sys_error _ -> ());
      outcome
  | _, out, err ->
      Error
        (Printf.sprintf "shared types header does not compile (kept as %s):\n%s%s" header_path out
           err)

let compile_job compiler profile ~header_flags ~on_compiled
    { source; flags; object_path; is_missing } =
  if not is_missing then begin
    (try Unix.utimes object_path 0. 0. with Unix.Unix_error _ -> ());
    Ok object_path
  end
  else
    let text = source.read_text () in
    let base =
      Printf.sprintf "%s.%d.%d"
        (Filename.remove_extension object_path)
        (Unix.getpid ())
        (Atomic.fetch_and_add partial_objects 1)
    in
    let partial = base ^ ".o" in
    let applied_header_flags = if source.uses_header then header_flags else [] in
    let result =
      match
        compile compiler
          (flags @ list_compilation_directory_flags profile @ applied_header_flags)
          ~text ~output:partial
      with
      | Ok () ->
          Sys.rename partial object_path;
          if Option.is_some (find_variable kept_source_variable) then
            File_system.write (Filename.remove_extension object_path ^ ".c") text;
          Ok object_path
      | Error message ->
          let kept = base ^ ".c" in
          File_system.write kept text;
          Error (Printf.sprintf "%s does not compile (kept as %s):\n%s" source.name kept message)
    in
    on_compiled ();
    result

let run_parallel jobs run_job =
  let jobs = Array.of_list jobs in
  let results = Array.make (Array.length jobs) None in
  let workers = max 1 (min (Array.length jobs) (Domain.recommended_domain_count () - 1)) in
  let run_worker start =
    let next = ref start in
    while !next < Array.length jobs do
      results.(!next) <- Some (run_job jobs.(!next));
      next := !next + workers
    done
  in
  let domains =
    List.init (workers - 1) (fun worker -> Domain.spawn (fun () -> run_worker (worker + 1)))
  in
  let main_result =
    match run_worker 0 with
    | () -> Ok ()
    | exception exn -> Error (exn, Printexc.get_raw_backtrace ())
  in
  let worker_error =
    List.fold_left
      (fun first_error domain ->
        match Domain.join domain with
        | () -> first_error
        | exception exn -> (
            match first_error with
            | Some _ -> first_error
            | None -> Some (exn, Printexc.get_raw_backtrace ())))
      None domains
  in
  (match (main_result, worker_error) with
  | Error (exn, backtrace), _ | Ok (), Some (exn, backtrace) ->
      Printexc.raise_with_backtrace exn backtrace
  | Ok (), None -> ());
  Array.to_list (Array.map Option.get results)

type progress = Compiling of { compiled : int; total : int } | Linking of { objects : int }

let compile_objects ?(report_progress = ignore) ?shared_header compiler profile sources =
  File_system.make_directory compiler.objects;
  let jobs = List.map (make_job compiler profile) sources in
  let missing = List.length (List.filter (fun job -> job.is_missing) jobs) in
  let needs_header = List.exists (fun job -> job.is_missing && job.source.uses_header) jobs in
  let compiled = Atomic.make 0 in
  let lock = Mutex.create () in
  let report () =
    Mutex.protect lock (fun () ->
        report_progress (Compiling { compiled = Atomic.get compiled; total = missing }))
  in
  if missing > 0 then report ();
  let run_with_header header_flags =
    let results =
      run_parallel jobs
        (compile_job compiler profile ~header_flags ~on_compiled:(fun () ->
             Atomic.incr compiled;
             report ()))
    in
    List.fold_right
      (fun result acc ->
        match (result, acc) with
        | Ok path, Ok paths -> Ok (path :: paths)
        | Error message, _ | _, Error message -> Error message)
      results (Ok [])
  in
  match (needs_header, shared_header) with
  | true, Some read_header ->
      with_precompiled_header compiler profile (read_header ()) run_with_header
  | _ -> run_with_header []

let quote_response_word path =
  let buffer = Buffer.create (String.length path + 2) in
  Buffer.add_char buffer '"';
  String.iter
    (fun character ->
      if character = '"' || character = '\\' then Buffer.add_char buffer '\\';
      Buffer.add_char buffer character)
    path;
  Buffer.add_char buffer '"';
  Buffer.contents buffer

let link compiler flags ~objects ~libraries ~output =
  let response = output ^ ".objects" in
  Out_channel.with_open_bin response (fun channel ->
      List.iter (fun path -> output_string channel (quote_response_word path ^ "\n")) objects);
  let result =
    Process.run compiler.command
      (flags @ [ "@" ^ response; "-o"; output; "-lm"; "-pthread" ] @ libraries)
  in
  (try Sys.remove response with Sys_error _ -> ());
  match result with 0, _, _ -> Ok () | _, out, err -> Error (out ^ err)

let lto_objects_built = Atomic.make 0

let link_with_dsym_bundle compiler flags ~objects ~libraries ~output ~bundle =
  let lto_objects =
    Filename.concat compiler.objects
      (Printf.sprintf "lto.%d.%d" (Unix.getpid ()) (Atomic.fetch_and_add lto_objects_built 1))
  in
  let result =
    match
      link compiler (("-Wl,-object_path_lto," ^ lto_objects) :: flags) ~objects ~libraries ~output
    with
    | Error _ as error -> error
    | Ok () -> (
        match Process.run "dsymutil" [ output; "-o"; bundle ] with
        | 0, _, _ -> Ok ()
        | _, out, err -> Error (out ^ err)
        | exception Unix.Unix_error _ -> Error "cannot run dsymutil")
  in
  File_system.remove lto_objects;
  result

let build_executable ?(report_progress = ignore) ?dsym_bundle ?shared_header ?(libraries = [])
    compiler profile ~sources ~output =
  match compile_objects ~report_progress ?shared_header compiler profile sources with
  | Error message -> Error message
  | Ok objects -> (
      report_progress (Linking { objects = List.length objects });
      let flags = list_link_flags compiler profile in
      match dsym_bundle with
      | None -> link compiler flags ~objects ~libraries ~output
      | Some bundle -> link_with_dsym_bundle compiler flags ~objects ~libraries ~output ~bundle)

module For_testing = struct
  let reject_warnings compiler =
    {
      compiler with
      added_flags =
        [
          "-Wall";
          "-Wextra";
          "-Wtype-limits";
          "-Werror";
          "-Wno-unused-parameter";
          "-Wno-unused-but-set-variable";
          "-Wno-array-parameter";
          (if is_clang compiler then "-Wno-sometimes-uninitialized" else "-Wno-maybe-uninitialized");
        ]
        @ compiler.added_flags;
    }

  let has_sanitizer compiler =
    List.exists (String.starts_with ~prefix:"-fsanitize=") compiler.added_flags

  let split_flags = split_flags

  let compile compiler profile ~text ~output =
    compile compiler
      (list_compile_flags compiler profile Code @ list_compilation_directory_flags profile)
      ~text ~output

  let compile_objects ?shared_header compiler profile sources =
    compile_objects ?shared_header compiler profile sources
end
