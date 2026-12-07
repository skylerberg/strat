type package = string list

let show_package package = String.concat "." package
let compare_package = List.compare String.compare

let is_name text =
  text <> ""
  && (match text.[0] with 'a' .. 'z' | 'A' .. 'Z' | '_' -> true | _ -> false)
  && String.for_all
       (function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true | _ -> false)
       text

let is_lower_snake_case name =
  name <> ""
  && (match name.[0] with 'a' .. 'z' -> true | _ -> false)
  && String.for_all (function 'a' .. 'z' | '0' .. '9' | '_' -> true | _ -> false) name
  && List.for_all (( <> ) "") (String.split_on_char '_' name)

let parse_names text =
  let names = String.split_on_char '.' text in
  if List.for_all is_name names then Some names else None

let parse_package = parse_names

type test_module = { file_stem : string; label : string option; paired : bool }
type module_ = { package : package; modules : string list; test : test_module option }

let make_module ~package modules = { package; modules; test = None }
let make_root_module package = { package; modules = []; test = None }
let last_segment names = match List.rev names with last :: _ -> Some last | [] -> None

let entry_point_module package =
  match last_segment package with
  | Some "main" -> make_root_module package
  | _ -> make_module ~package [ "main" ]

let is_test_module module_ = Option.is_some module_.test

let find_paired_module module_ =
  match module_.test with
  | Some { paired = true; _ } ->
      Some { package = module_.package; modules = module_.modules; test = None }
  | Some { paired = false; _ } | None -> None

let list_module_parts module_ = module_.package @ module_.modules

let show_module module_ =
  let base = String.concat "." (list_module_parts module_) in
  match module_.test with
  | None -> base
  | Some { paired = true; label = None; _ } -> base ^ ".tests"
  | Some { paired = true; label = Some label; _ } -> base ^ "." ^ label ^ ".tests"
  | Some { paired = false; file_stem; _ } -> base ^ "." ^ file_stem

let split_module ~is_package parts =
  let rec split package = function
    | [] -> None
    | part :: modules ->
        let package = package @ [ part ] in
        if is_package package then Some (make_module ~package modules) else split package modules
  in
  split [] parts

type file = { module_ : module_; directories : string list; name : string }

let is_test_file_name name = Filename.check_suffix name ".tests"

let parse_test_file_name name =
  if not (is_test_file_name name) then None
  else
    let base = Filename.chop_suffix name ".tests" in
    match String.split_on_char '.' base with
    | [ prefix ] -> Some (prefix, None)
    | [ prefix; label ] -> Some (prefix, Some label)
    | _ -> None

let collapse_module_segments ~package ~directories stem =
  let parent =
    match last_segment directories with
    | Some directory -> Some directory
    | None -> last_segment package
  in
  if parent = Some stem then directories else directories @ [ stem ]

let make_file ~package ~directories ~name ~has_paired_source =
  let module_ =
    match parse_test_file_name name with
    | Some (prefix, label) when has_paired_source ->
        let modules = collapse_module_segments ~package ~directories prefix in
        { package; modules; test = Some { file_stem = name; label; paired = true } }
    | Some (_, label) ->
        { package; modules = directories; test = Some { file_stem = name; label; paired = false } }
    | None ->
        let modules = collapse_module_segments ~package ~directories name in
        { package; modules; test = None }
  in
  { module_; directories; name }

let list_file_names file = file.directories @ [ file.name ^ ".truss" ]
let show_package_directory package = String.concat "/" package

let show_file file =
  String.concat "/" (show_package_directory file.module_.package :: list_file_names file)

type t =
  | Top of { module_ : module_; name : string }
  | Method of { owner : t; name : string }
  | Member_constant of { owner : t; name : string }
  | Default of { owner : t; variant : string option; name : string }
  | Impl of { module_ : module_; trait : reference; for_type : t }
  | Test of { module_ : module_; name : string }
  | Law_proof of { owner : t; law : string }
  | Unresolved of { file : file; names : string list }

and reference = { path : t; arguments : argument list; associated : (string * argument) list }
and argument = Named of reference | Parameter of string | Count of Z.t | Constant of t

let standard_package = [ "standard" ]
let make_standard_module modules = make_module ~package:standard_package modules
let make_standard_path modules name = Top { module_ = make_standard_module modules; name }

let is_entry_point = function
  | Top { module_; name = "main" } -> module_ = entry_point_module module_.package
  | _ -> false

let rec locate_module = function
  | Top { module_; _ } | Impl { module_; _ } | Test { module_; _ } -> module_
  | Method { owner; _ }
  | Member_constant { owner; _ }
  | Default { owner; _ }
  | Law_proof { owner; _ } ->
      locate_module owner
  | Unresolved { file; _ } -> file.module_

let locate_package path = (locate_module path).package

let rec is_resolved = function
  | Top _ | Test _ -> true
  | Method { owner; _ }
  | Member_constant { owner; _ }
  | Default { owner; _ }
  | Law_proof { owner; _ } ->
      is_resolved owner
  | Impl { trait; for_type; _ } -> is_resolved_reference trait && is_resolved for_type
  | Unresolved _ -> false

and is_resolved_reference { path; arguments; associated } =
  is_resolved path
  && List.for_all is_resolved_argument arguments
  && List.for_all (fun (_, argument) -> is_resolved_argument argument) associated

and is_resolved_argument = function
  | Named reference -> is_resolved_reference reference
  | Constant path -> is_resolved path
  | Parameter _ | Count _ -> true

let rec show_name = function
  | Top { name; _ } | Test { name; _ } -> name
  | Impl { trait; for_type; _ } -> show_name trait.path ^ " for " ^ show_name for_type
  | Law_proof { law; _ } -> law
  | Unresolved { names; _ } -> String.concat "." names
  | Method { name; _ } | Member_constant { name; _ } | Default { name; _ } -> name

let rec show = function
  | Top { module_; name } -> show_module module_ ^ "." ^ name
  | Method { owner; name } | Member_constant { owner; name } -> show owner ^ "." ^ name
  | Default { owner; variant = None; name } -> Printf.sprintf "%s(%s)" (show owner) name
  | Default { owner; variant = Some variant; name } ->
      Printf.sprintf "%s.%s(%s)" (show owner) variant name
  | Impl { module_; trait; for_type } ->
      Printf.sprintf "%s.impl %s for %s" (show_module module_) (show_reference trait)
        (show for_type)
  | Test { module_; name } ->
      Printf.sprintf "%s.test %s" (show_module module_) (Truss_literal.quote name)
  | Law_proof { owner; law } -> Printf.sprintf "%s.proof %s" (show owner) law
  | Unresolved { names; _ } -> String.concat "." names

and show_reference { path; arguments; associated } =
  match
    List.map show_argument arguments
    @ List.map (fun (name, argument) -> name ^ " = " ^ show_argument argument) associated
  with
  | [] -> show path
  | shown -> Printf.sprintf "%s[%s]" (show path) (String.concat ", " shown)

and show_argument = function
  | Named reference -> show_reference reference
  | Parameter name -> name
  | Count value -> Z.to_string value
  | Constant path -> show path

module Key = Structural_key.Make (struct
  type nonrec t = t
end)

let compare = Key.compare
let equal = Key.equal
let hash = Key.hash

module Ordered = struct
  type nonrec t = t

  let compare = compare
end

module Map = Map.Make (Ordered)

type key = { module_ : module_; path : t; ordinal : int }

let show_key key =
  if key.ordinal = 0 then show key.path else Printf.sprintf "%s#%d" (show key.path) key.ordinal

type parameter = { owner : t; name : string }
