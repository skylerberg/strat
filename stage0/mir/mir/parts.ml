type code = { graph : Graph.t option; evaluated_asserts : (int * Graph.t) list }
type 'code part = Body of 'code | Initializer of 'code | No_code
type body_part = code part
type 'code default = { variant : string option; name : string; value : 'code }

type lookups = {
  find_source : Path.t -> Path.key option;
  read_body_part : Path.key -> body_part;
  read_defaults : Path.key -> code default list;
}

type 'form sourced = { source : Path.key; form : 'form }

let find_part_body = function Body code -> Some code | Initializer _ | No_code -> None
let find_part_initializer = function Initializer code -> Some code | Body _ | No_code -> None

let find_default_value variant name defaults =
  Option.map
    (fun (default : _ default) -> default.value)
    (List.find_opt
       (fun (default : _ default) -> default.variant = variant && default.name = name)
       defaults)

let find_graph = function Body code -> code.graph | Initializer _ | No_code -> None

let read_body_part lookups path =
  Option.map
    (fun key -> { source = key; form = lookups.read_body_part key })
    (lookups.find_source path)

let select read sourced = Option.map (fun form -> { sourced with form }) (read sourced.form)
let read_from_body_part read lookups path = Option.bind (read_body_part lookups path) (select read)
let read_graph = read_from_body_part find_graph

let read_initializer_code lookups (path : Path.t) =
  match path with
  | Default { owner; variant; name } ->
      Option.bind (lookups.find_source owner) (fun key ->
          Option.map
            (fun value -> { source = key; form = value })
            (find_default_value variant name (lookups.read_defaults key)))
  | _ -> read_from_body_part find_part_initializer lookups path

let read_initializer_graph lookups path =
  Option.bind (read_initializer_code lookups path) (fun sourced ->
      Option.map (fun graph -> { sourced with form = graph }) sourced.form.graph)

let read_evaluated_assert lookups path node =
  let code =
    match read_from_body_part find_part_body lookups path with
    | Some _ as code -> code
    | None -> read_initializer_code lookups path
  in
  Option.bind code (select (fun (code : code) -> List.assoc_opt node code.evaluated_asserts))
