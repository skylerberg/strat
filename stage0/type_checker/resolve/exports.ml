module String_map = Map.Make (String)

module Module_map = Map.Make (struct
  type t = Path.module_

  let compare = compare
end)

type module_entries = { ordered : Names.entry list; by_name : Names.entry String_map.t }
type t = module_entries Module_map.t

let empty = Module_map.empty
let empty_module = { ordered = []; by_name = String_map.empty }

let make_module_entries (ordered : Names.entry list) =
  let by_name =
    List.fold_left
      (fun map (entry : Names.entry) ->
        if String_map.mem entry.name map then map else String_map.add entry.name entry map)
      String_map.empty ordered
  in
  { ordered; by_name }

let of_entries ~modules ~entries =
  let with_modules =
    List.fold_left
      (fun map module_ ->
        if Module_map.mem module_ map then map else Module_map.add module_ empty_module map)
      Module_map.empty modules
  in
  List.fold_left
    (fun map (module_, items) -> Module_map.add module_ (make_module_entries items) map)
    with_modules entries

let has_module exports module_ = Module_map.mem module_ exports

let find exports module_ name =
  Option.bind (Module_map.find_opt module_ exports) (fun module_entries ->
      String_map.find_opt name module_entries.by_name)

let list_entries exports module_ =
  match Module_map.find_opt module_ exports with
  | Some module_entries -> module_entries.ordered
  | None -> []

type reader = { exports : t; mutable read_modules : Path.module_ list }

let track exports = { exports; read_modules = [] }
let reader_has_module reader module_ = has_module reader.exports module_

let note_module reader module_ =
  if not (List.mem module_ reader.read_modules) then
    reader.read_modules <- module_ :: reader.read_modules

let reader_find reader module_ name =
  note_module reader module_;
  find reader.exports module_ name

let reader_list_entries reader module_ =
  note_module reader module_;
  list_entries reader.exports module_

let list_read_modules reader = List.sort_uniq compare reader.read_modules
