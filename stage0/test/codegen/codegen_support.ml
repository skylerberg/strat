let test = Harness.test
let fail = Harness.fail
let expect_string = Harness.expect_string

let expect_int ~expected actual =
  if expected <> actual then fail "expected %d, got %d" expected actual

let render_record (record : Backend.Test_report.record) =
  let render_block label = function
    | Some content -> Printf.sprintf "%s %d\n%s\n" label (String.length content) content
    | None -> ""
  in
  Backend.Test_report.show_outcome record.outcome
  ^ "\n"
  ^ render_block "message" record.message
  ^ render_block "echo" record.echo
  ^ render_block "output" record.output

let render_records records =
  String.concat ""
    (List.mapi
       (fun index record -> Printf.sprintf "test %d %s" index (render_record record))
       records)

let render_named_records named_records =
  String.concat ""
    (List.map
       (fun (name, record) -> Printf.sprintf "test %S %s" name (render_record record))
       named_records)

let definition name : Path.t = Top { module_ = { package = [ "test" ]; modules = [] }; name }
let named ?(arguments = []) name = Ground.Named { path = definition name; arguments }
let int32 = Ground.make_builtin Int32
let int64 = Ground.make_builtin Int64
let uint8 = Ground.make_builtin UInt8
let uint64 = Ground.make_builtin UInt64
let float64 = Ground.make_builtin Float64
let bool = Ground.make_builtin Bool
let character = Ground.make_builtin Character
let unit = Ground.make_builtin Unit

let array element count =
  Ground.make_builtin Array ~arguments:[ Type element; Value (Z.of_int count) ]

let text = named "Text"
let pair = named "Pair"
let option value = named "Option" ~arguments:[ Type value ]
let list element = named "List" ~arguments:[ Type element ]
let host = match Libc.host with Ok system -> system | Error message -> failwith message
let field name ty = (name, Memory_layout.Typed ty)

let variant ?(indirect = false) name fields : Memory_layout.variant_shape =
  { name; indirect; fields }

let compute_shape extra (ty : Ground.ty) : Memory_layout.shape =
  match (Monomorphic.find_builtin_shape ty, ty) with
  | Some shape, _ -> shape
  | None, Named { path = Top { name = "Option"; _ }; arguments = [ Type value ] } ->
      Sum [ variant "Some" [ field "value" value ]; variant "None" [] ]
  | None, Named { path = Top { name = "List"; _ }; arguments = [ Type element ] } ->
      Storage.make_storage_shape element
  | None, _ -> (
      match List.assoc_opt (Ground.to_string ty) extra with
      | Some shape -> shape
      | None -> invalid_arg ("no shape for " ^ Ground.to_string ty))

let make_shape_env ?(extra = []) () =
  Memory_layout.create host ~compute_shape:(fun _ -> compute_shape extra)

let lay_out ?extra ty = Memory_layout.of_type (make_shape_env ?extra ()) ty
let describe ?extra ty = Memory_layout.For_testing.to_string (lay_out ?extra ty)

type local_info = { ty : Lowered.ty; name : string option }
type block = { statements : Lowered.statement list; terminator : Lowered.terminator }

type function_ = {
  parameters : Lowered.local list;
  result : Lowered.ty option;
  returns : bool;
  environment : (string * Lowered.ty) list;
  locals : local_info list;
  blocks : block list;
}

type program_fragment = Memory_layout.env -> Emit_c.fragment

let local ?name ty = { ty; name }
let value ty = Lowered.Value ty
let at ?(projections = []) local : Lowered.place = { root = Local local; projections }
let copy ?projections local = Lowered.Copy (at ?projections local)
let constant_int32 number = Lowered.Constant (Integer (Int32, Z.of_int number))
let constant_int64 number = Lowered.Constant (Integer (Int64, Z.of_int number))
let block statements terminator = { statements; terminator }

let function_ ?(parameters = []) ?result ?(environment = []) locals blocks =
  { parameters; result; returns = true; environment; locals; blocks }

let code_item name =
  Lowered.Item.Code
    { path = definition name; instantiation = Ground.no_instantiation; assumed = [] }

let write builder (function_ : function_) =
  List.iter
    (fun (info : local_info) ->
      ignore (Emit_c.Ir_builder.allocate_local builder ?name:info.name info.ty))
    function_.locals;
  List.iter (fun _ -> ignore (Emit_c.Ir_builder.allocate_block builder)) function_.blocks;
  List.iteri
    (fun index (block : block) ->
      Emit_c.Ir_builder.start builder index;
      List.iter (Emit_c.Ir_builder.emit builder) block.statements;
      Emit_c.Ir_builder.finish builder block.terminator)
    function_.blocks;
  ({ parameters = function_.parameters; result = function_.result; returns = function_.returns }
    : Emit_c.Ir_builder.prototype)

let define_function ?(nested = []) name main : program_fragment =
 fun env ->
  let builder = Emit_c.Ir_builder.create env ~item:(code_item name) in
  List.iteri
    (fun index (function_ : function_) ->
      Emit_c.Ir_builder.build_nested builder ~index ~environment:function_.environment
        (fun nested -> write nested function_))
    nested;
  Emit_c.Ir_builder.build builder (write builder main)

let make_program_fragment fragment : program_fragment = fun _ -> fragment

let entry ?nested locals blocks =
  define_function ?nested "entry" (function_ ~result:(value int32) locals blocks)

let call name ?(result = Some (value int32)) ?(parameters = []) arguments place : Lowered.statement
    =
  Call
    {
      target =
        Direct
          { function_ = Item (code_item name); signature = { parameters; result; returns = true } };
      arguments;
      result = (match place with Some place -> Returned place | None -> Discarded);
    }

let scratch = lazy (Harness.make_scratch_directory "codegen")

let c_compiler =
  lazy
    (match
       C_compiler.find ~x86_64_level:X86_64_level.default
         ~objects:(Cache.make_objects_directory (Workspace.open_cache ()))
         ()
     with
    | Ok c_compiler -> C_compiler.For_testing.reject_warnings c_compiler
    | Error message -> failwith message)

let counter = ref 0

let make_scratch_path prefix =
  incr counter;
  Filename.concat (Lazy.force scratch) (Printf.sprintf "%s%d" prefix !counter)

let list_worker_counts () =
  if C_compiler.For_testing.has_sanitizer (Lazy.force c_compiler) then [ 8 ] else [ 1; 2; 8; 32 ]

let test_position (site : Lowered.site) : Emit_c.position =
  { file = "test.truss"; line = 1; column = site.offset + 1 }

let run_program ?(extra = []) ?env ?input ?(profile = Backend.Development)
    (program : program_fragment list) =
  let output = make_scratch_path "program" in
  let env = match env with Some env -> env | None -> make_shape_env ~extra () in
  let fragments = List.map (fun program_fragment -> program_fragment env) program in
  match
    C_compiler.build_executable (Lazy.force c_compiler) Development
      ~sources:
        [
          C_compiler.make_source ~name:"the runtime" Code (Startup.render_runtime ~tests:false);
          C_compiler.make_source ~name:"the program" Code
            (Emit_c.render_file env profile ~resolve_position:test_position
               (List.map (fun fragment -> (fragment, Emit_c.External)) fragments));
          C_compiler.make_source ~name:"main" Code
            (Startup.For_testing.render_main_start (Emit_c.make_symbol (code_item "entry")));
          C_compiler.make_source ~name:"sites" Data
            (Emit_c.render_sites_file ~resolve_position:test_position
               (List.concat_map Emit_c.sites fragments));
        ]
      ~output
  with
  | Ok () -> Process.run ?input output []
  | Error message -> failwith message

let expect_status ?extra expected program =
  let status, _, errors = run_program ?extra program in
  if status <> expected then fail "expected status %d, got %d (%s)" expected status errors

let example : Path.module_ = { package = [ "example" ]; modules = [] }
let example_file : Path.file = { module_ = example; name = "main" }
let example_main : Path.t = Top { module_ = example; name = "main" }
let standard_package_database = lazy (Workspace.For_testing.load_standard_package_database ())

let make_database packages =
  Database.create ~loaded:[ Lazy.force standard_package_database ] packages

let make_example_package files : Project.package list =
  [ { name = [ "example" ]; dependencies = []; files } ]

let make_standard_package files : Project.package =
  { name = Path.standard_package; dependencies = []; files }

let create_backend ?evaluation_cpu_time_limit_ms ?(profile = Backend.Development) ~packages database
    =
  Database.For_testing.lower_roots database;
  Backend.create ?evaluation_cpu_time_limit_ms
    (match Database.find_lowered_lookups database packages with
    | Ok lookups -> lookups
    | Error message -> failwith message)
    (Lazy.force c_compiler) profile

let make_backend ?evaluation_cpu_time_limit_ms ?profile database =
  create_backend ?evaluation_cpu_time_limit_ms ?profile ~packages:[ example.package ] database

let extend_standard_library files =
  Database.For_testing.extend_package
    ~loaded:(Lazy.force standard_package_database)
    [ make_standard_package files ]

let load_standard_probe ?(roots = []) (file : Path.file) text =
  let database = extend_standard_library [ (file, text) ] in
  List.iter (Database.For_testing.add_root database) roots;
  (match
     Database.For_testing.list_diagnostics Database.For_testing.fragment_checkers database file
   with
  | [] -> ()
  | diagnostics ->
      let source = Source.create ~path:(Path.show_file file) text in
      fail "the source has diagnostics:\n%s"
        (String.concat "" (List.map (Diagnostic.render ~is_colored:false source) diagnostics)));
  (database, create_backend ~packages:[ Path.standard_package ] database)

let check_files ~list_diagnostics database files =
  let rendered =
    List.concat_map
      (fun ((file : Path.file), text) ->
        match list_diagnostics database file with
        | [] ->
            ignore (Core_lint.check_file database file);
            []
        | diagnostics ->
            let source = Source.create ~path:(Path.show_file file) text in
            List.map (Diagnostic.render ~is_colored:false source) diagnostics)
      files
  in
  if rendered <> [] then fail "the source has diagnostics:\n%s" (String.concat "" rendered)

let group_standard_packages files =
  let names =
    List.sort_uniq Path.compare_package
      (List.map (fun ((file : Path.file), _) -> file.module_.package) files)
  in
  List.map
    (fun name ->
      let dependencies =
        match
          List.find_opt
            (fun (package : Project.package) -> package.name = name)
            Standard_library.packages
        with
        | Some package -> package.dependencies
        | None -> []
      in
      let package_files =
        List.filter (fun ((file : Path.file), _) -> file.module_.package = name) files
      in
      ({ Project.name; dependencies; files = package_files } : Project.package))
    names

let load_files ~standard files =
  let extended_packages = group_standard_packages standard in
  let database =
    Database.For_testing.extend_package
      ~loaded:(Lazy.force standard_package_database)
      (extended_packages @ make_example_package files)
  in
  let extended_modules = List.map (fun ((file : Path.file), _) -> file.module_) standard in
  let extended_sources =
    List.filter
      (fun ((file : Path.file), _) -> List.mem file.module_ extended_modules)
      Standard_library.files
  in
  check_files ~list_diagnostics:Database.list_file_diagnostics database
    (extended_sources @ standard @ files);
  let target_packages =
    List.map (fun (package : Project.package) -> package.name) extended_packages
    @ [ example.package ]
  in
  (database, create_backend ~packages:target_packages database)

let load ?(roots = []) ?profile text =
  let files = [ (example_file, text) ] in
  let database = make_database (make_example_package files) in
  List.iter (Database.For_testing.add_root database) roots;
  check_files
    ~list_diagnostics:(Database.For_testing.list_diagnostics Database.For_testing.fragment_checkers)
    database files;
  (database, make_backend ?profile database)

let list_tests_in database (module_ : Path.module_) =
  List.filter_map
    (fun (declaration : Names.declaration) ->
      match declaration.key.path with Test _ -> Some declaration.key.path | _ -> None)
    ((Database.make_name_lookups database).list_declarations module_)

let list_tests database = list_tests_in database example
let describe_failure = Catalog.Codegen_description.describe_failure ~show_file:Path.show_file

let run_example_tests database backend =
  match Backend.run_tests backend ~time_limit_ms:2000 (list_tests database) with
  | Ok records -> render_records records
  | Error failure -> failwith (describe_failure failure)

let run_source text =
  let database, backend = load text in
  run_example_tests database backend

let expect_output text expected = expect_string ~expected (run_source text)

let run_named_tests text =
  let database, backend = load text in
  let tests = list_tests database in
  match Backend.run_tests backend ~time_limit_ms:2000 tests with
  | Error failure -> failwith (describe_failure failure)
  | Ok records ->
      List.map2
        (fun (test : Path.t) record ->
          match test with
          | Test { name; _ } -> (name, record)
          | _ -> failwith "list_tests gave a path that is not a test")
        tests records

let expect_outcomes text expected =
  let named_records = run_named_tests text in
  let is_met (name, outcome, message_affix) =
    match List.assoc_opt name named_records with
    | None -> false
    | Some (record : Backend.Test_report.record) -> (
        record.outcome = outcome
        &&
        match (message_affix, record.message) with
        | None, None -> true
        | Some affix, Some message -> String.includes ~affix message
        | Some _, None | None, Some _ -> false)
  in
  let unmet = List.filter (fun expectation -> not (is_met expectation)) expected in
  if unmet <> [] || List.length named_records <> List.length expected then
    fail "unmet expectations for [%s]; the tests gave:\n%s"
      (String.concat ", " (List.map (fun (name, _, _) -> Printf.sprintf "%S" name) unmet))
      (render_named_records named_records)

let build_program backend ~main =
  let output = make_scratch_path "program" in
  Result.map_error describe_failure
    (Result.map (fun () -> output) (Backend.build_program backend ~main ~output ~is_kept:false))

let build_main ?profile text =
  let _, backend = load ?profile text in
  match build_program backend ~main:example_main with
  | Ok program -> program
  | Error message -> failwith message

let run_main ?(arguments = []) ?input text = Process.run ?input (build_main text) arguments

let drop_shapes =
  [
    ("Text", Memory_layout.Record [ ("buffer", Raw (Pointer Opaque)) ]);
    ("Pair", Record [ field "first" text; field "second" text ]);
    ( "Box",
      Sum
        [
          variant "Empty" [];
          variant ~indirect:true "Full" [ field "contents" text; field "count" int32 ];
        ] );
    ("Counter", Record [ ("target", Raw (Pointer (Data int32))) ]);
  ]

let standard_interface = lazy (Database.make_interface_lookups (make_database []))

let standard_context : Monomorphic.context =
  {
    find_type_interface =
      (fun path -> Interface.Definition.find_type_interface (Lazy.force standard_interface) path);
    normalize = Fun.id;
    normalize_capabilities = Fun.id;
  }

let make_standard_type module_ name ?(arguments = []) () =
  Ground.Named { path = Path.make_standard_path [ module_ ] name; arguments }

let show_standard_layout ty =
  Memory_layout.For_testing.to_string
    (Memory_layout.of_type
       (Memory_layout.create host ~compute_shape:(Monomorphic.compute_shape standard_context))
       ty)
