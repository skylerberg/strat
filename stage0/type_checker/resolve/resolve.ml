module Exports = Exports
module Names = Names
module Namespace = Namespace
module Parts = Parts
module Prelude = Prelude

type specification_function = Walk.specification_function =
  | Log
  | Power
  | Call_cost of Language.Metric.t
  | Calls

type module_path = Walk.module_path = {
  module_ : Path.module_;
  imported : Path.module_ option;
  last_name : Syntax.name;
}

type target = Walk.target =
  | Binding
  | Local of Syntax.id
  | Law_parameter of int
  | Type_parameter of Types.parameter
  | Capability_parameter of Types.parameter
  | Value_parameter of Types.parameter
  | Definition of Names.named * Path.t
  | Variant of Path.t * string
  | Module of module_path
  | Field of string
  | Result_value
  | Old
  | Identical
  | Visited
  | Final
  | Specification_function of specification_function
  | Unknown of Catalog.reported

type bracket = Walk.bracket = Index | Type_arguments | Method_bracket
type section = Walk.section = Interface | Contract | Body

type value = Walk.value =
  | Value_local of Syntax.id
  | Value_generic of Types.parameter
  | Value_field of string
  | Value_law_parameter of int

type resolved = {
  names : target option array;
  brackets : bracket option array;
  holes : (Syntax.id * (string * value) list) list;
}

type resolution = { resolved : resolved; used_imports : string list }

let sections = [ Interface; Contract; Body ]

let merge = function
  | [] -> { names = [||]; brackets = [||]; holes = [] }
  | first :: _ as parts ->
      let pick select index = List.find_map (fun part -> (select part).(index)) parts in
      {
        names = Array.init (Array.length first.names) (pick (fun part -> part.names));
        brackets = Array.init (Array.length first.brackets) (pick (fun part -> part.brackets));
        holes = List.concat_map (fun part -> part.holes) parts;
      }

let list_referenced_definitions resolved =
  List.sort_uniq Path.compare
    (List.filter_map
       (function Some (Definition (_, path) | Variant (path, _)) -> Some path | _ -> None)
       (Array.to_list resolved.names))

let list_referenced_modules resolved =
  List.sort_uniq compare
    (List.filter_map
       (function Some (Module { module_; _ }) -> Some module_ | _ -> None)
       (Array.to_list resolved.names))

type head = {
  name : Syntax.name;
  target : target;
  type_arguments : Syntax.bracket_item list option;
}

let rec find_head resolved (value : Syntax.expression) =
  match value.kind with
  | Name name | Member (_, name) ->
      Option.map (fun target -> { name; target; type_arguments = None }) resolved.names.(name.id)
  | Parenthesized inner -> find_head resolved inner
  | Bracket (base, items) when resolved.brackets.(value.id) = Some Type_arguments ->
      Option.map
        (fun resolved_head -> { resolved_head with type_arguments = Some items })
        (find_head resolved base)
  | _ -> None

let find_declared_name (definition : Syntax.definition) : Syntax.name option =
  match definition.kind with
  | Function { signature = { name = Plain_name name | Member_name (_, name); _ }; _ }
  | Method_declaration { name = Plain_name name | Member_name (_, name); _ }
  | Constant { name = Plain_name name | Member_name (_, name); _ }
  | Type_definition { name; _ }
  | Trait { name; _ }
  | Capability { name; _ }
  | Theorem { name; _ }
  | Law_proof { law = name; _ } ->
      Some name
  | Impl _ | Test _ | Definition_error _ -> None

let find_value_name (definition : Syntax.definition) : Syntax.name option =
  match definition.kind with
  | Function { signature = { name = Plain_name name; _ }; _ }
  | Method_declaration { name = Plain_name name; _ }
  | Constant { name = Plain_name name; _ }
  | Theorem { name; _ } ->
      Some name
  | _ -> None

type trait_header = {
  associated : string list;
  capabilities : string list;
  required : Path.t list;
  laws : string list;
}

let make_trait_header (definition : Syntax.definition) (resolved : resolved) =
  match definition.kind with
  | Trait { requires; members; _ } ->
      let list_member_names select =
        List.filter_map (fun (line : Syntax.trait_member Syntax.node) -> select line.kind) members
      in
      Some
        {
          associated =
            list_member_names (function Associated_type (name, _) -> Some name.text | _ -> None);
          capabilities =
            list_member_names (function Associated_capability name -> Some name.text | _ -> None);
          required =
            List.filter_map
              (fun (bound : Syntax.path_type) ->
                match resolved.names.(bound.path.last.id) with
                | Some (Definition (_, path)) -> Some path
                | _ -> None)
              requires;
          laws = list_member_names (function Law law -> Some law.name.text | _ -> None);
        }
  | _ -> None

let extract_trait_laws (definition : Syntax.definition) =
  match definition.kind with
  | Trait { members; _ } ->
      List.filter_map
        (fun (member : Syntax.trait_member Syntax.node) ->
          match member.kind with
          | Law written_law ->
              Some
                ( written_law.name.text,
                  List.filter_map
                    (fun (parameter : Syntax.parameter) ->
                      match parameter.kind with
                      | Named_parameter { name; _ } -> Some name.text
                      | Self_parameter _ | Parameter_error -> None)
                    written_law.parameters )
          | _ -> None)
        members
  | _ -> []

type module_file = { file : Path.file; imports : Namespace.import list; has_parse_errors : bool }
type container = { path : Path.t; definition : Syntax.definition; is_header_broken : bool }

type module_definition = {
  key : Names.key;
  definition : Syntax.definition;
  node_count : int;
  broken_parts : Parts.part list;
  container : container option;
  file : Path.file;
  position : int;
}

type module_input = {
  module_ : Path.module_;
  files : module_file list;
  definitions : module_definition list;
}

type definition_resolution = {
  key : Names.key;
  file : Path.file;
  is_trait : bool;
  sections : (section * (resolution, Catalog.diagnostic list) result option) list;
  trait_header : trait_header option;
  referenced_definitions : Path.t list;
  referenced_modules : Path.module_ list;
}

type module_resolution = {
  definitions : definition_resolution list;
  file_diagnostics : (Path.file * Catalog.Resolve.import list) list;
  read_modules : Path.module_ list;
}

let list_file_import_pairs (files : module_file list) file =
  match List.find_opt (fun (item : module_file) -> item.file = file) files with
  | Some item ->
      List.map (fun (import : Namespace.import) -> (import.name, import.module_)) item.imports
  | None -> []

let list_law_proof_traits ~exports ~visible_packages (input : module_input) =
  let find = Exports.find exports in
  let module_exists = Exports.has_module exports in
  List.sort_uniq Path.compare
    (List.filter_map
       (fun (item : module_definition) ->
         match item.definition.kind with
         | Law_proof { trait_; _ } when not (List.mem Parts.Header item.broken_parts) -> (
             let imports = list_file_import_pairs input.files item.file in
             match trait_.path.modules with
             | [] -> (
                 match
                   Names.Scope.find_bare_type ~find ~from:input.module_ trait_.path.last.text
                 with
                 | Some ({ kind = Trait; _ }, path) -> Some path
                 | _ -> None)
             | first :: rest -> (
                 match
                   Names.Scope.lookup_module ~module_exists ~visible_packages ~from:input.module_
                     ~imports first.text
                     (List.map (fun (name : Syntax.name) -> name.text) rest)
                 with
                 | Found_module { module_; _ } -> (
                     match
                       Names.Scope.lookup_in ~find ~from:input.module_ module_ trait_.path.last.text
                         ~is_kind:(fun kind -> kind = Trait)
                     with
                     | Visible (_, path) -> Some path
                     | Hidden _ | Absent -> None)
                 | Restricted_module | Ambiguous_module _ | No_module | No_package -> None))
         | _ -> None)
       input.definitions)

let list_file_diagnostics reader ~module_ ~dependencies ~used (imports : Namespace.import list) =
  let diagnostics = ref [] in
  let report (import : Catalog.Resolve.import) = diagnostics := import :: !diagnostics in
  ignore
    (List.fold_left
       (fun seen (import : Namespace.import) ->
         let span = Source.make_span import.base import.stop and last = import.name in
         let is_package_visible =
           Names.is_package_visible ~from:module_ ~dependencies import.module_.package
         in
         let module_exists =
           is_package_visible && Exports.reader_has_module reader import.module_
         in
         if Names.Scope.is_restricted_module ~from:module_ import.module_ then
           report (Intrinsic_module { item = span })
         else if not module_exists then
           report
             (Missing_module
                {
                  item = span;
                  module_ = import.module_;
                  path_start = (if is_package_visible then None else Some module_);
                })
         else if List.mem last seen then report (Imported_twice { item = span; last })
         else if
           match Exports.reader_find reader module_ last with
           | Some entry -> Names.Scope.is_value_kind entry.kind
           | None -> false
         then report (Definition_named_like { item = span; last; module_ })
         else
           begin match used with
           | Some used when not (List.mem last used) ->
               report (Unused_import { item = span; module_ = import.module_ })
           | Some _ | None -> ()
           end;
         last :: seen)
       [] imports);
  List.rev !diagnostics

let resolve_module ~exports ~visible_packages ~dependencies ~law_parameters (input : module_input) =
  let reader = Exports.track exports in
  let first_file_by_path =
    List.fold_left
      (fun map (item : module_definition) ->
        if item.key.ordinal = 0 then Path.Map.add item.key.path item.file map else map)
      Path.Map.empty input.definitions
  in
  let variant_types =
    lazy
      (List.sort
         (fun (first, _) (second, _) -> compare first second)
         (List.filter_map
            (fun (item : module_definition) ->
              match item.definition.kind with
              | Type_definition { name; body = Variants variants; _ } ->
                  Some ((item.file, item.position), (name.text, variants))
              | _ -> None)
            input.definitions))
  in
  let types_with_variant text =
    List.filter_map
      (fun (_, (type_name, variants)) ->
        if List.exists (fun (variant : Syntax.variant) -> variant.name.text = text) variants then
          Some type_name
        else None)
      (Lazy.force variant_types)
  in
  let imports_by_file =
    List.map
      (fun (item : module_file) ->
        ( item.file,
          List.map (fun (import : Namespace.import) -> (import.name, import.module_)) item.imports
        ))
      input.files
  in
  let resolve_one (item : module_definition) =
    let key = item.key and definition = item.definition in
    let is_broken part = List.mem part item.broken_parts in
    let module_ = key.module_ in
    let imports = Option.value ~default:[] (List.assoc_opt item.file imports_by_file) in
    let state =
      Walk.create ~exports:reader ~visible_packages ~imports ~law_parameters ~types_with_variant
        ~key ~node_count:item.node_count ~broken_parts:item.broken_parts
    in
    let container =
      Option.map
        (fun (container : container) -> (container.path, container.definition))
        item.container
    in
    let is_walked =
      (not (is_broken Header))
      && match item.container with Some container -> not container.is_header_broken | None -> true
    in
    if is_walked then Walk.resolve_definition state ~path:key.path ?container definition;
    (match key.path with
    | Top { name; _ } when List.mem name Prelude.names -> (
        let defines_it =
          match Prelude.find_type name with
          | Some prelude_module -> prelude_module = module_
          | None -> false
        in
        match find_declared_name definition with
        | Some declared when not defines_it ->
            Walk.report state (Prelude_definition { name = Written declared.id; written = name })
        | _ -> ())
    | _ -> ());
    if key.ordinal > 0 && Path.is_resolved key.path then
      Walk.report state
        (Redefined
           {
             name =
               Option.map
                 (fun (name : Syntax.name) -> Core.Written name.id)
                 (find_declared_name definition);
             path = key.path;
             first =
               (match Path.Map.find_opt key.path first_file_by_path with
               | Some first_file when first_file <> item.file -> Some first_file
               | Some _ | None -> None);
           });
    (match find_value_name definition with
    | Some name when key.ordinal = 0 ->
        let submodule : Path.module_ = { module_ with modules = module_.modules @ [ name.text ] } in
        if Exports.reader_has_module reader submodule then
          Walk.report state
            (Module_name_clash { name = Written name.id; written = name.text; submodule; module_ })
    | Some _ | None -> ());
    let compute_outcome section =
      let walked = Walk.lookup_section_names state section in
      let resolved =
        { names = walked.names; brackets = walked.brackets; holes = List.rev walked.holes }
      in
      match walked.diagnostics with
      | [] -> Ok { resolved; used_imports = List.sort compare walked.used_imports }
      | diagnostics -> Error (List.rev diagnostics)
    in
    let section_outcomes =
      List.map
        (fun section ->
          let is_parsed =
            match section with
            | Interface | Contract -> is_walked
            | Body -> is_walked && not (is_broken Body)
          in
          ( section,
            if is_parsed || (Walk.lookup_section_names state section).diagnostics <> [] then
              Some (compute_outcome section)
            else None ))
        sections
    in
    let is_trait = match definition.kind with Trait _ -> true | _ -> false in
    let trait_header =
      if not is_trait then None
      else
        match List.assoc_opt Interface section_outcomes with
        | Some (Some (Ok { resolved; _ })) -> make_trait_header definition resolved
        | _ -> None
    in
    let referenced_definitions =
      List.sort_uniq Path.compare
        (List.concat_map
           (function
             | _, Some (Ok { resolved; _ }) ->
                 List.filter
                   (fun path -> not (Path.equal path key.path))
                   (list_referenced_definitions resolved)
             | _ -> [])
           section_outcomes)
    in
    let referenced_modules =
      List.sort_uniq compare
        (List.concat_map
           (function _, Some (Ok { resolved; _ }) -> list_referenced_modules resolved | _ -> [])
           section_outcomes)
    in
    {
      key;
      file = item.file;
      is_trait;
      sections = section_outcomes;
      trait_header;
      referenced_definitions;
      referenced_modules;
    }
  in
  let definitions = List.map resolve_one input.definitions in
  let file_diagnostics =
    List.map
      (fun ({ file; imports; has_parse_errors } : module_file) ->
        if imports = [] then (file, [])
        else begin
          let file_definitions =
            List.filter (fun (item : definition_resolution) -> item.file = file) definitions
          in
          let has_unresolved =
            List.exists
              (fun (item : definition_resolution) ->
                List.exists
                  (function _, Some (Ok _) -> false | _, (Some (Error _) | None) -> true)
                  item.sections)
              file_definitions
          in
          let used =
            if has_parse_errors || has_unresolved then None
            else
              Some
                (List.sort_uniq String.compare
                   (List.concat_map
                      (fun (item : definition_resolution) ->
                        List.concat_map
                          (function _, Some (Ok { used_imports; _ }) -> used_imports | _ -> [])
                          item.sections)
                      file_definitions))
          in
          (file, list_file_diagnostics reader ~module_:input.module_ ~dependencies ~used imports)
        end)
      input.files
  in
  { definitions; file_diagnostics; read_modules = Exports.list_read_modules reader }
