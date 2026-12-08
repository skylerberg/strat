include Tree
include Walk

type body_part = Tree.t Mir.part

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

let find_code = Mir.find_part_body

let read_with read lookups path =
  Option.map (fun key -> { Mir.source = key; form = read key }) (lookups.find_source path)

let read_body_part lookups = read_with lookups.read_body_part lookups
let read_contract_part lookups = read_with lookups.read_contract_part lookups

let select read (sourced : _ Mir.sourced) =
  Option.map (fun form -> { sourced with form }) (read sourced.form)

let read_code lookups path = Option.bind (read_body_part lookups path) (select Mir.find_part_body)

let read_initializer lookups (path : Path.t) =
  match path with
  | Default { owner; variant; name } ->
      Option.bind
        (read_contract_part lookups owner)
        (select (fun part -> Mir.find_default_value variant name part.defaults))
  | _ -> Option.bind (read_body_part lookups path) (select Mir.find_part_initializer)

let read_contract lookups path =
  Option.bind (read_contract_part lookups path) (select (fun part -> part.contract))

let read_type_clauses lookups path =
  Option.bind (read_contract_part lookups path) (select (fun part -> part.type_clauses))

let read_defaults lookups path =
  Option.bind (read_contract_part lookups path) (select (fun part -> Some part.defaults))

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
