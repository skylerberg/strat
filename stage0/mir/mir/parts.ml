type code = { tree : Tree.t; graph : Graph.t; evaluated_asserts : (int * Graph.t) list }
type body_part = Body of code | Initializer of code | No_code

type contract_part = {
  contract : Tree.contract option;
  defaults : code Tree.default list;
  laws : Tree.law list;
  type_clauses : Tree.type_clauses option;
}

type lookups = {
  find_form_origin : Path.t -> (Interface.form_origin * Types.substitution) option;
  read_body_part : Path.key -> body_part;
  read_contract_part : Path.key -> contract_part;
}

type 'form sourced = { source : Path.key; form : 'form }

let find_code = function Body code -> Some code.tree | Initializer _ | No_code -> None
let find_graph = function Body code -> Some code.graph | Initializer _ | No_code -> None
let find_body_code = function Body code -> Some code | Initializer _ | No_code -> None

let read_body_part lookups path =
  Option.map
    (fun ((origin : Interface.form_origin), _) ->
      match origin with
      | Written key | Inherited key -> { source = key; form = lookups.read_body_part key })
    (lookups.find_form_origin path)

let read_contract_part lookups path =
  Option.map
    (fun ((origin : Interface.form_origin), _) ->
      match origin with
      | Written key | Inherited key -> { source = key; form = lookups.read_contract_part key })
    (lookups.find_form_origin path)

let select read sourced = Option.map (fun form -> { sourced with form }) (read sourced.form)
let read_from_body_part read lookups path = Option.bind (read_body_part lookups path) (select read)
let read_code = read_from_body_part find_code
let read_graph = read_from_body_part find_graph
let find_initializer = function Initializer code -> Some code | Body _ | No_code -> None

let read_initializer_code lookups (path : Path.t) =
  match path with
  | Default { owner; variant; name } ->
      Option.bind (read_contract_part lookups owner) (fun sourced ->
          Option.map
            (fun (default : code Tree.default) -> { sourced with form = default.value })
            (List.find_opt
               (fun (default : code Tree.default) ->
                 default.variant = variant && default.name = name)
               sourced.form.defaults))
  | _ -> read_from_body_part find_initializer lookups path

let read_initializer lookups path =
  Option.map
    (fun sourced -> { sourced with form = sourced.form.tree })
    (read_initializer_code lookups path)

let read_initializer_graph lookups path =
  Option.map
    (fun sourced -> { sourced with form = sourced.form.graph })
    (read_initializer_code lookups path)

let read_from_contract_part read lookups path =
  Option.bind (read_contract_part lookups path) (select read)

let read_contract = read_from_contract_part (fun part -> part.contract)
let read_type_clauses = read_from_contract_part (fun part -> part.type_clauses)
let read_defaults = read_from_contract_part (fun part -> Some part.defaults)

let read_evaluated_assert lookups path node =
  let code =
    match read_from_body_part find_body_code lookups path with
    | Some _ as code -> code
    | None -> read_initializer_code lookups path
  in
  Option.bind code (select (fun (code : code) -> List.assoc_opt node code.evaluated_asserts))
