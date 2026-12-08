module Key_table = Hashtbl.Make (Structural_key.Make (struct
  type t = C_text.key
end))

module Path_table = Hashtbl.Make (Path)

type linkage = C_runtime.linkage = External | Internal

let shared_structs = C_runtime.shared_structs

type failure = C_runtime.failure = Echo | Todo
type fragment = Fragment.t

let item (fragment : fragment) = fragment.item
let references (fragment : fragment) = fragment.references
let reads_seed (fragment : fragment) = fragment.reads_seed
let uses_sqlite (fragment : fragment) = fragment.uses_sqlite
let called (fragment : fragment) = fragment.called

let sites ?(profile = Profile.Development) (fragment : fragment) =
  match profile with
  | Development -> List.sort_uniq compare (fragment.sites @ fragment.development_sites)
  | Release -> fragment.sites

let failures (fragment : fragment) = fragment.failures
let hash (fragment : fragment) = fragment.hash

module Item_table = Hashtbl.Make (Lowered.Item)

let trace_reachable ~lookup roots =
  let visited = Item_table.create 256 in
  let queue = Queue.create () in
  List.iter (fun root -> Queue.add (root, []) queue) roots;
  let reachable = ref [] in
  let tables = Path_table.create 16 and called_slots = Path_table.create 16 in
  let enqueue_entry (table : fragment) (slot, chain) =
    match List.nth_opt table.references slot with
    | Some entry -> Queue.add (entry, chain) queue
    | None ->
        Compiler_bug.raise_bug ~stage:"Emit_c" "a call of method %d of %s" slot
          (Lowered.Item.to_string table.item)
  in
  while not (Queue.is_empty queue) do
    let item, chain = Queue.pop queue in
    if not (Item_table.mem visited item) then begin
      Item_table.replace visited item ();
      match lookup item with
      | None -> ()
      | Some (fragment : fragment) -> (
          let chain = item :: chain in
          reachable := (fragment, List.rev chain) :: !reachable;
          match fragment.kind with
          | Table_entries capability ->
              Path_table.add tables capability fragment;
              List.iter (enqueue_entry fragment)
                (List.rev (Path_table.find_all called_slots capability))
          | Functions _ | Static_data ->
              List.iter
                (fun (capability, slot) ->
                  if not (List.mem_assoc slot (Path_table.find_all called_slots capability)) then begin
                    Path_table.add called_slots capability (slot, chain);
                    List.iter
                      (fun table -> enqueue_entry table (slot, chain))
                      (List.rev (Path_table.find_all tables capability))
                  end)
                fragment.calls;
              List.iter (fun reference -> Queue.add (reference, chain) queue) fragment.references)
    end
  done;
  List.rev !reachable

let small = 24

let is_small (fragment : fragment) =
  match fragment.kind with
  | Functions { nested; weight } -> nested = 0 && weight <= small
  | Static_data | Table_entries _ -> false

module Ir_builder = Ir_builder

let make_symbol item = Mangling.render_reference (Item item)

let make_data_fragment env ~is_read_only (data : Lowered.data) =
  let emission = Emission.create env ~item:data.data_item in
  let definition = C_data.render_data emission ~is_read_only data in
  Fragment.make emission ~kind:Static_data
    ~references:(Emission.list_references emission)
    ~functions:[] ~definition

let make_global_fragment env ~item ~ty ~computed_by =
  let emission = Emission.create env ~item in
  let ( ++ ) = C_text.( ++ ) in
  let definition =
    C_values.render_static_type emission ty ~is_read_only:false
    ++ C_text.Text " "
    ++ Emission.render_item emission item
    ++ C_text.Text ";\n"
  in
  Fragment.make emission ~kind:Static_data
    ~references:(computed_by :: Emission.list_references emission)
    ~functions:[] ~definition

let make_table_fragment env (table : Lowered.table) =
  let emission = Emission.create env ~item:table.table_item in
  let definition = C_data.render_table emission table in
  Fragment.make emission ~kind:(Table_entries table.capability)
    ~references:(List.map fst table.entries) ~functions:[] ~definition

let render_type_text text = C_text.render text ~resolve:Mangling.render_reference

type position = { file : string; line : int; column : int }

let generated_file = "<generated>"

type presumed_location = { presumed_file : string; presumed_line : int }

type line_writer = {
  buffer : Buffer.t;
  resolve_position : Lowered.site -> position;
  mutable presumed : presumed_location option;
  mutable is_at_line_start : bool;
}

let write_line_control writer ~file ~line =
  let is_same_file =
    match writer.presumed with Some { presumed_file; _ } -> presumed_file = file | None -> false
  in
  if is_same_file then Buffer.add_string writer.buffer (Printf.sprintf "#line %d\n" line)
  else
    Buffer.add_string writer.buffer
      (Printf.sprintf "#line %d %s\n" line (C_values.render_string_literal file));
  writer.presumed <- Some { presumed_file = file; presumed_line = line }

let place_line writer (site : Lowered.site option) =
  match (site, writer.presumed) with
  | None, Some { presumed_file; _ } when presumed_file = generated_file -> ()
  | None, _ -> write_line_control writer ~file:generated_file ~line:1
  | Some site, presumed ->
      let { file; line; _ } = writer.resolve_position site in
      if presumed <> Some { presumed_file = file; presumed_line = line } then
        write_line_control writer ~file ~line

let write_segment writer ({ site; text; _ } : C_text.segment) =
  let length = String.length text in
  let rec write_from start =
    if start < length then begin
      if writer.is_at_line_start then place_line writer site;
      match String.index_from_opt text start '\n' with
      | Some newline ->
          Buffer.add_substring writer.buffer text start (newline + 1 - start);
          writer.is_at_line_start <- true;
          writer.presumed <-
            Option.map
              (fun presumed -> { presumed with presumed_line = presumed.presumed_line + 1 })
              writer.presumed;
          write_from (newline + 1)
      | None ->
          Buffer.add_substring writer.buffer text start (length - start);
          writer.is_at_line_start <- false
    end
  in
  write_from 0

let render_profile_macros : Profile.t -> string = function
  | Development ->
      "#define TRUSS_UNREACHABLE() truss_runtime_compiler_bug()\n\
       #define TRUSS_CHECK_OBLIGATION(violation, message, length, site, trace) ((violation) ? \
       truss_runtime_panic(message, length, site, trace) : (void)0)\n"
  | Release -> "#define TRUSS_UNREACHABLE() __builtin_unreachable()\n"

let render_type_definitions env types local_types ~emit_asserts buffer =
  let definitions = ref C_types.Keys.empty in
  let define_key key =
    match Key_table.find_opt local_types key with
    | Some defined -> defined
    | None -> C_types.map_defined render_type_text (C_types.define types key)
  in
  let rec close () =
    let pending =
      List.filter (fun key -> not (C_types.Keys.mem key !definitions)) (C_types.list_keys types)
    in
    if pending <> [] then begin
      List.iter
        (fun key -> definitions := C_types.Keys.add key (define_key key) !definitions)
        pending;
      close ()
    end
  in
  close ();
  let keys = C_types.list_keys types in
  let read_defined key = C_types.Keys.find key !definitions in
  List.iter
    (fun key ->
      match (read_defined key).definition with
      | Struct _ ->
          Buffer.add_string buffer
            (Printf.sprintf "typedef struct %s %s;\n"
               (Mangling.render_reference (Type_name key))
               (Mangling.render_reference (Type_name key)))
      | Typedef _ | Code_typedef _ -> ())
    keys;
  let emitted = ref C_types.Keys.empty in
  let rec emit_typedef key =
    if not (C_types.Keys.mem key !emitted) then
      match C_types.Keys.find_opt key !definitions with
      | None | Some { definition = Struct _; _ } -> ()
      | Some
          ({ definition = (Typedef _ | Code_typedef _) as definition; references } :
            _ C_types.defined) ->
          emitted := C_types.Keys.add key () !emitted;
          List.iter emit_typedef references;
          Buffer.add_string buffer
            (match definition with
            | Typedef c_type ->
                Printf.sprintf "typedef %s %s;\n" c_type (Mangling.render_reference (Type_name key))
            | Code_typedef text -> text
            | Struct _ -> "")
  in
  List.iter emit_typedef keys;
  let rec emit key =
    if not (C_types.Keys.mem key !emitted) then begin
      emitted := C_types.Keys.add key () !emitted;
      match C_types.Keys.find_opt key !definitions with
      | Some { definition = Struct { body; holds }; _ } ->
          List.iter emit holds;
          Buffer.add_string buffer
            (Printf.sprintf "struct %s {\n%s};\n" (Mangling.render_reference (Type_name key)) body)
      | None | Some { definition = Typedef _ | Code_typedef _; _ } -> ()
    end
  in
  List.iter emit keys;
  if emit_asserts then
    List.iter
      (fun key ->
        let layout =
          match key with
          | C_text.Type ty -> Some (Memory_layout.of_type env ty)
          | Block (ty, variant) -> Some (Memory_layout.lay_out_block env ty variant)
          | Code _ | Environment _ | Evidence _ | Capabilities _ -> None
        in
        Option.iter
          (fun (layout : Memory_layout.t) ->
            Buffer.add_string buffer
              (Printf.sprintf
                 "_Static_assert(sizeof(%s) == %d && _Alignof(%s) == %d, \"layout\");\n"
                 (Mangling.render_reference (Type_name key))
                 layout.size
                 (Mangling.render_reference (Type_name key))
                 layout.alignment))
          layout)
      keys

let render_preamble profile helpers buffer =
  Buffer.add_string buffer C_runtime.runtime_declarations;
  Buffer.add_string buffer (render_profile_macros profile);
  List.iter
    (fun (helper, text) ->
      match helpers with
      | None -> Buffer.add_string buffer text
      | Some helpers_used when List.mem helper helpers_used -> Buffer.add_string buffer text
      | Some _ -> ())
    C_runtime.helpers

let render_types_header env (profile : Profile.t) (fragments : fragment list) =
  let types = C_types.create env ~owner:None in
  List.iter
    (fun (fragment : fragment) ->
      List.iter (C_types.register types) fragment.types;
      List.iter
        (fun (_, (defined : string C_types.defined)) ->
          List.iter (C_types.register types) defined.references)
        fragment.environments)
    fragments;
  let buffer = Buffer.create 4096 in
  Buffer.add_string buffer
    (Printf.sprintf "#line 1 %s\n" (C_values.render_string_literal generated_file));
  render_preamble profile None buffer;
  render_type_definitions env types (Key_table.create 0) ~emit_asserts:true buffer;
  Buffer.contents buffer

let render_file ?(shared_types = false) env (profile : Profile.t) ~resolve_position
    (fragments : (fragment * linkage) list) =
  let types = C_types.create env ~owner:None in
  let local_types = Key_table.create 16 in
  let register_non_environments (fragment : fragment) =
    List.iter (C_types.register types) fragment.types;
    List.iter
      (fun (_, (defined : string C_types.defined)) ->
        List.iter (C_types.register types) defined.references)
      fragment.environments
  in
  List.iter
    (fun ((fragment : fragment), _) ->
      if not shared_types then register_non_environments fragment;
      List.iter
        (fun (key, defined) ->
          Key_table.replace local_types key defined;
          C_types.register types key)
        fragment.environments)
    fragments;
  let render_linkage = function Internal -> "static inline " | External -> "" in
  let function_texts =
    List.concat_map
      (fun ((fragment : fragment), linkage) ->
        let count = List.length fragment.functions in
        List.mapi
          (fun position (text : Fragment.function_text) ->
            let linkage = if position < count - 1 then Internal else linkage in
            { text with header = render_linkage linkage ^ text.header })
          fragment.functions)
      fragments
  in
  let declared = Hashtbl.create 64 in
  let declarations = Buffer.create 4096 in
  List.iter
    (fun (text : Fragment.function_text) ->
      Hashtbl.replace declared text.symbol ();
      Buffer.add_string declarations (text.header ^ ";\n"))
    function_texts;
  List.iter
    (fun ((fragment : fragment), _) ->
      List.iter
        (fun (symbol, declaration) ->
          if not (Hashtbl.mem declared symbol) then begin
            Hashtbl.replace declared symbol ();
            Buffer.add_string declarations declaration
          end)
        fragment.prototypes)
    fragments;
  let buffer = Buffer.create 4096 in
  if not shared_types then begin
    let helpers_used =
      List.concat_map (fun ((fragment : fragment), _) -> fragment.helpers) fragments
    in
    render_preamble profile (Some helpers_used) buffer
  end;
  render_type_definitions env types local_types ~emit_asserts:(not shared_types) buffer;
  let fragment_sites (fragment : fragment) =
    match profile with
    | Development -> fragment.sites @ fragment.development_sites
    | Release -> fragment.sites
  in
  List.iter
    (fun site ->
      Buffer.add_string buffer
        (Printf.sprintf "extern const struct truss_site %s;\n"
           (Mangling.render_reference (Site site))))
    (List.sort_uniq compare
       (List.concat_map (fun ((fragment : fragment), _) -> fragment_sites fragment) fragments));
  List.iter
    (fun capability ->
      Buffer.add_string buffer
        (Printf.sprintf "__attribute__((weak)) const uint8_t %s = 0;\n"
           (Mangling.render_reference (Capability capability))))
    (List.sort_uniq Path.compare
       (List.concat_map (fun ((fragment : fragment), _) -> fragment.capabilities) fragments));
  Buffer.add_buffer buffer declarations;
  List.iter
    (fun ((fragment : fragment), _) -> List.iter (Buffer.add_string buffer) fragment.statics)
    fragments;
  List.iter
    (fun ((fragment : fragment), _) -> Buffer.add_string buffer fragment.definition)
    fragments;
  let list_segments (text : Fragment.function_text) : C_text.segment list =
    { site = text.opening; is_development_only = false; text = text.header } :: text.body
  in
  match profile with
  | Development ->
      List.iter
        (fun text ->
          List.iter
            (fun ({ text; _ } : C_text.segment) -> Buffer.add_string buffer text)
            (list_segments text))
        function_texts;
      Buffer.contents buffer
  | Release ->
      let writer =
        {
          buffer = Buffer.create (2 * Buffer.length buffer);
          resolve_position;
          presumed = None;
          is_at_line_start = true;
        }
      in
      write_segment writer
        { site = None; is_development_only = false; text = Buffer.contents buffer };
      List.iter
        (fun text ->
          List.iter
            (fun (segment : C_text.segment) ->
              if not segment.is_development_only then write_segment writer segment)
            (list_segments text))
        function_texts;
      Buffer.contents writer.buffer

let list_copies ~is_worked_on ~find_fragment (fragment : fragment) =
  match fragment.item with
  | Code _ as caller ->
      List.filter_map
        (fun (called : Lowered.Item.t) ->
          match called with
          | Code { path; _ }
            when (not (Lowered.Item.equal called caller))
                 && not (is_worked_on (Path.locate_package path)) ->
              Option.bind (find_fragment called) (fun copy ->
                  if is_small copy then Some copy else None)
          | _ -> None)
        (List.sort_uniq Lowered.Item.compare fragment.called)
  | _ -> []

let render_units ?(shared_types = false) env (profile : Profile.t) ~resolve_position ~is_worked_on
    ~find_fragment fragments =
  let included = Item_table.create (List.length fragments) in
  List.iter (fun (fragment : fragment) -> Item_table.replace included fragment.item ()) fragments;
  let copies =
    match profile with
    | Development ->
        let added = Item_table.create 16 in
        List.concat_map
          (fun fragment ->
            List.filter
              (fun (copy : fragment) ->
                if Item_table.mem included copy.item || Item_table.mem added copy.item then false
                else begin
                  Item_table.replace added copy.item ();
                  true
                end)
              (list_copies ~is_worked_on ~find_fragment fragment))
          fragments
    | Release -> []
  in
  render_file ~shared_types env profile ~resolve_position
    (List.map (fun fragment -> (fragment, External)) fragments
    @ List.map (fun copy -> (copy, Internal)) copies)

let render_unit env profile ~resolve_position ~is_worked_on ~find_fragment fragment =
  render_units env profile ~resolve_position ~is_worked_on ~find_fragment [ fragment ]

let render_sites_file ~resolve_position:resolve sites =
  let positions = List.map (fun site -> (site, resolve site)) (List.sort_uniq compare sites) in
  let file_symbols =
    List.mapi
      (fun index file -> (file, Mangling.render_reference (Site_file index)))
      (List.sort_uniq String.compare
         (List.map (fun (_, (position : position)) -> position.file) positions))
  in
  String.concat ""
    (C_runtime.runtime_declarations
     :: List.map
          (fun (file, symbol) ->
            Printf.sprintf "static const uint8_t %s[] = %s;\n" symbol
              (C_values.render_string_literal file))
          file_symbols
    @ List.map
        (fun (site, (position : position)) ->
          Printf.sprintf "const struct truss_site %s = { %s, %d, %d, %d };\n"
            (Mangling.render_reference (Site site))
            (List.assoc position.file file_symbols)
            (String.length position.file) position.line position.column)
        positions)

module For_testing = struct
  let render_name ~item reference = Mangling.render_reference ~item reference

  let render_c (fragment : fragment) =
    String.concat ""
      (List.concat_map
         (fun (text : Fragment.function_text) ->
           text.header :: List.map (fun ({ text; _ } : C_text.segment) -> text) text.body)
         fragment.functions
      @ [ fragment.definition ])
end
