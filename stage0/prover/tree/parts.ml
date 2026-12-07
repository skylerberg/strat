type body_part = Body of Tree.t | Initializer of Tree.t | No_code

type contract_part = {
  contract : Tree.contract option;
  defaults : Tree.t Mir.default list;
  laws : Tree.law list;
  type_clauses : Tree.type_clauses option;
}

type lookups = {
  find_source : Path.t -> Path.key option;
  read_body_part : Path.key -> body_part;
  read_contract_part : Path.key -> contract_part;
}

let find_code = function Body tree -> Some tree | Initializer _ | No_code -> None

let read_body_part lookups path =
  Option.map
    (fun key -> { Mir.source = key; form = lookups.read_body_part key })
    (lookups.find_source path)

let read_contract_part lookups path =
  Option.map
    (fun key -> { Mir.source = key; form = lookups.read_contract_part key })
    (lookups.find_source path)

let select read (sourced : _ Mir.sourced) =
  Option.map (fun form -> { sourced with form }) (read sourced.form)

let read_from_body_part read lookups path = Option.bind (read_body_part lookups path) (select read)
let read_code = read_from_body_part find_code
let find_initializer = function Initializer tree -> Some tree | Body _ | No_code -> None

let read_initializer lookups (path : Path.t) =
  match path with
  | Default { owner; variant; name } ->
      Option.bind (read_contract_part lookups owner) (fun sourced ->
          Option.map
            (fun (default : Tree.t Mir.default) -> { sourced with form = default.value })
            (List.find_opt
               (fun (default : Tree.t Mir.default) ->
                 default.variant = variant && default.name = name)
               sourced.form.defaults))
  | _ -> read_from_body_part find_initializer lookups path

let read_from_contract_part read lookups path =
  Option.bind (read_contract_part lookups path) (select read)

let read_contract = read_from_contract_part (fun part -> part.contract)
let read_type_clauses = read_from_contract_part (fun part -> part.type_clauses)
let read_defaults = read_from_contract_part (fun part -> Some part.defaults)

let list_evaluated_assert_origins (tree : Tree.t) =
  let evaluated = ref [] in
  Walk.iter_code
    (fun (statement : Tree.statement) ->
      match statement.kind with
      | Basic (Evaluated_assert _) ->
          evaluated := Source.locate_origin statement.origin :: !evaluated
      | _ -> ())
    tree;
  List.rev !evaluated
