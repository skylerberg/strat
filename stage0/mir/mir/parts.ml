type code = { graph : Graph.t option; evaluated_asserts : (int * Graph.t) list }
type body_part = Body of code | Initializer of code | No_code
type 'code default = { variant : string option; name : string; value : 'code }

type lookups = {
  find_source : Path.t -> Path.key option;
  read_body_part : Path.key -> body_part;
  read_defaults : Path.key -> code default list;
}

type 'form sourced = { source : Path.key; form : 'form }

let find_graph = function Body code -> code.graph | Initializer _ | No_code -> None
let find_body_code = function Body code -> Some code | Initializer _ | No_code -> None
let find_initializer = function Initializer code -> Some code | Body _ | No_code -> None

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
            (fun (default : code default) -> { source = key; form = default.value })
            (List.find_opt
               (fun (default : code default) -> default.variant = variant && default.name = name)
               (lookups.read_defaults key)))
  | _ -> read_from_body_part find_initializer lookups path

let read_initializer_graph lookups path =
  Option.bind (read_initializer_code lookups path) (fun sourced ->
      Option.map (fun graph -> { sourced with form = graph }) sourced.form.graph)

let read_evaluated_assert lookups path node =
  let code =
    match read_from_body_part find_body_code lookups path with
    | Some _ as code -> code
    | None -> read_initializer_code lookups path
  in
  Option.bind code (select (fun (code : code) -> List.assoc_opt node code.evaluated_asserts))
