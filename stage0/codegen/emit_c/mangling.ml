let marker word = "_" ^ word ^ "_"
let separator = "__"
let is_lower_alphanumeric = function 'a' .. 'z' | '0' .. '9' -> true | _ -> false

let mangle_text text =
  String.concat ""
    (List.mapi
       (fun index character ->
         match character with
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> String.make 1 character
         | '_' when index + 1 < String.length text && is_lower_alphanumeric text.[index + 1] -> "_"
         | character -> Printf.sprintf "_X%02x" (Char.code character))
       (List.of_seq (String.to_seq text)))

let mangle_number number = mangle_text (string_of_int number)

let mangle_prefixed word mangle elements =
  String.concat "" (List.map (fun element -> marker word ^ mangle element) elements)

let mangle_bracketed ~close mangle = function
  | [] -> ""
  | elements -> marker "Of" ^ String.concat (marker "And") (List.map mangle elements) ^ marker close

let mangle_module ({ package; modules; test } : Path.module_) =
  let base =
    String.concat separator
      (String.concat (marker "Dot") (List.map mangle_text package) :: List.map mangle_text modules)
  in
  match test with
  | None -> base
  | Some ({ file_stem; _ } : Path.test_module) -> base ^ marker "TestFile" ^ mangle_text file_stem

let mangle_named module_ name = mangle_module module_ ^ separator ^ mangle_text name

let rec mangle_path : Path.t -> string = function
  | Top { module_; name } -> mangle_named module_ name
  | Method { owner; name } -> mangle_path owner ^ marker "Method" ^ mangle_text name
  | Member_constant { owner; name } -> mangle_path owner ^ marker "Member" ^ mangle_text name
  | Default { owner; variant; name } ->
      mangle_path owner
      ^ mangle_prefixed "Variant" mangle_text (Option.to_list variant)
      ^ marker "Default" ^ mangle_text name
  | Impl { module_; trait; for_type } ->
      marker "Impl" ^ mangle_module module_ ^ marker "Trait" ^ mangle_reference trait ^ marker "For"
      ^ mangle_path for_type ^ marker "End"
  | Test { module_; name } -> marker "Test" ^ mangle_named module_ name
  | Law_proof { owner; law } -> mangle_path owner ^ marker "Law" ^ mangle_text law
  | Unresolved { file; names } ->
      marker "Unresolved"
      ^ mangle_named file.module_ file.name
      ^ mangle_prefixed "In" mangle_text names
      ^ marker "End"

and mangle_reference ({ path; arguments; associated } : Path.reference) =
  mangle_path path
  ^ mangle_bracketed ~close:"Done" mangle_reference_item
      (List.map Either.left arguments @ List.map Either.right associated)

and mangle_reference_item = function
  | Either.Left argument -> mangle_path_argument argument
  | Right (name, argument) ->
      marker "Where" ^ mangle_text name ^ marker "Is" ^ mangle_path_argument argument

and mangle_path_argument : Path.argument -> string = function
  | Named named -> mangle_reference named
  | Parameter name -> marker "Parameter" ^ mangle_text name
  | Count value -> marker "Count" ^ mangle_text (Z.to_string value)
  | Constant constant -> marker "Constant" ^ mangle_path constant

let mangle_mode : Language.Mode.t -> string = function
  | Read -> ""
  | Mut -> marker "Mut"
  | Own -> marker "Own"

let rec mangle_ty : Ground.ty -> string = function
  | Named { path; arguments } -> mangle_path path ^ mangle_arguments arguments
  | Function function_type -> mangle_function_type function_type
  | Tuple elements -> marker "Tuple" ^ mangle_bracketed ~close:"End" mangle_ty elements
  | Never -> marker "Never"

and mangle_function_type ({ parameters; return_type; uses } : Ground.function_type) =
  marker "Fn"
  ^ String.concat ""
      (List.map (fun (mode, ty) -> mangle_mode mode ^ mangle_ty ty ^ marker "And") parameters)
  ^ marker "Returns" ^ mangle_ty return_type
  ^ mangle_prefixed "Uses" mangle_path uses
  ^ marker "End"

and mangle_argument : Ground.argument -> string = function
  | Type ty -> mangle_ty ty
  | Value value -> marker "Value" ^ mangle_text (Z.to_string value)

and mangle_arguments arguments = mangle_bracketed ~close:"End" mangle_argument arguments

let mangle_instantiation ({ type_arguments; capability_arguments } : Ground.instantiation) =
  mangle_arguments type_arguments
  ^ mangle_prefixed "Granted"
      (fun (name, capabilities) ->
        mangle_text name ^ mangle_prefixed "Is" mangle_path capabilities ^ marker "End")
      capability_arguments

let rec mangle_item : Lowered.Item.t -> string = function
  | Code { path; instantiation; assumed } ->
      mangle_path path
      ^ mangle_instantiation instantiation
      ^ mangle_prefixed "Assuming" mangle_path assumed
  | Constant { path; arguments } ->
      marker "Constant" ^ mangle_path path
      ^ mangle_prefixed "Given"
          (fun (({ owner; name } : Path.parameter), argument) ->
            mangle_path owner ^ marker "Named" ^ mangle_text name ^ marker "Is"
            ^ mangle_argument argument)
          arguments
  | Drop ty -> marker "Drop" ^ mangle_ty ty
  | Copy ty -> marker "Copy" ^ mangle_ty ty
  | Debug ty -> marker "Debug" ^ mangle_ty ty
  | Encode ty -> marker "Encode" ^ mangle_ty ty
  | Untyped_drop ty -> marker "UntypedDrop" ^ mangle_ty ty
  | Evaluator evaluated -> marker "Evaluator" ^ mangle_item evaluated
  | Initializer evaluated -> marker "Initializer" ^ mangle_item evaluated
  | Assertion { definition; condition } ->
      marker "Assertion" ^ mangle_path definition ^ marker "Condition" ^ mangle_number condition
  | Generated (Adapter { function_; instantiation; ty }) ->
      marker "Adapter" ^ mangle_path function_
      ^ mangle_instantiation instantiation
      ^ marker "As" ^ mangle_function_type ty
  | Generated (Locked_entry { capability; name }) ->
      marker "LockedEntry" ^ mangle_path capability ^ marker "Named" ^ mangle_text name
  | Generated (Entry impl_method) ->
      marker "Entry"
      ^ mangle_path (Lowered.Item.make_method_path impl_method)
      ^ mangle_arguments impl_method.type_arguments
  | Generated (Program_main main) -> marker "Program" ^ mangle_path main
  | Generated (Test_main test) -> marker "TestMain" ^ mangle_path test
  | Table (Locked_table capability) -> marker "LockedTable" ^ mangle_path capability
  | Table (Impl_table { impl; type_arguments }) ->
      marker "Table" ^ mangle_path impl ^ mangle_arguments type_arguments

let mangle_key : C_text.key -> string = function
  | Type ty -> marker "Type" ^ mangle_ty ty
  | Block (ty, variant) -> marker "Block" ^ mangle_ty ty ^ marker "Case" ^ mangle_text variant
  | Code function_type -> marker "Code" ^ mangle_function_type function_type
  | Environment (item, index) -> mangle_item item ^ marker "Environment" ^ mangle_number index
  | Evidence index -> marker "Evidence" ^ mangle_number index
  | Capabilities count -> marker "Capabilities" ^ mangle_number count

let limit = 200
let prefix_length = 180

let render_mangled mangled =
  let name = "truss_" ^ mangled in
  if String.length name <= limit then name
  else String.sub name 0 prefix_length ^ marker "Hash" ^ Blake3.hash_to_hex ~digits:32 name

let mix64 value =
  let step1 =
    Int64.mul (Int64.logxor value (Int64.shift_right_logical value 30)) 0xbf58476d1ce4e5b9L
  in
  let step2 =
    Int64.mul (Int64.logxor step1 (Int64.shift_right_logical step1 27)) 0x94d049bb133111ebL
  in
  Int64.logxor step2 (Int64.shift_right_logical step2 31)

let hash_type_key text =
  let primary = ref 0xcbf29ce484222325L in
  let secondary = ref 0x84222325cbf29ce4L in
  for index = 0 to String.length text - 1 do
    let byte = Int64.of_int (Char.code text.[index]) in
    primary := Int64.mul (Int64.logxor !primary byte) 0x100000001b3L;
    secondary := Int64.mul (Int64.logxor !secondary (Int64.logxor byte 0x5aL)) 0x9e3779b185ebca87L
  done;
  Printf.sprintf "%016Lx%04Lx" (mix64 !primary) (Int64.shift_right_logical (mix64 !secondary) 48)

let render_type_name key = "truss_" ^ marker "T" ^ hash_type_key (mangle_key key)

let render_reference ?item ?name_local (reference : C_text.reference) =
  let render_part word index =
    match item with
    | Some item -> render_mangled (mangle_item item ^ marker word ^ mangle_number index)
    | None -> C_runtime.raise_bug "part %d of an item is named outside the item" index
  in
  match reference with
  | Local local -> (
      match name_local with
      | Some name_local -> name_local local
      | None -> C_runtime.raise_bug "local %d is named outside the function that holds it" local)
  | Helper helper -> C_runtime.render_helper_name helper
  | Item item -> render_mangled (mangle_item item)
  | Nested_function index -> render_part "Nested" index
  | Nested_body index -> render_part "NestedBody" index
  | Static index -> render_part "Static" index
  | Type_name key -> render_type_name key
  | Site { definition; offset } ->
      render_mangled
        (marker "Site" ^ mangle_path definition ^ marker "Offset" ^ mangle_number offset)
  | Capability capability -> render_mangled (marker "Capability" ^ mangle_path capability)
  | Site_file index -> render_mangled (marker "File" ^ mangle_number index)
