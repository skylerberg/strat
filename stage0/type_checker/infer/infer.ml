module Lookups = Lookups

type resolution = Tables.resolution =
  | Local_value of Syntax.id
  | Global of { path : Path.t; instantiation : Types.instantiation }
  | Trait_method_value of Tables.trait_method
  | Field_access of { type_ : Types.ty; field : string }
  | Variant_value of { type_ : Types.ty; variant : string }
  | Type_name of Types.ty
  | Value_parameter of Types.parameter
  | Specification_value

type tables = Tables.published = {
  types : Types.ty option array;
  local_types : Types.ty option array;
  resolutions : resolution option array;
  callees : Path.t option array;
}

type checked = Body.checked = {
  form : Core.t;
  tables : tables;
  used_packages : Path.package list;
  places_without_keyword : (Syntax.id * Language.Mode.t) list;
  mode_keywords : (Source.node_id * Source.node_id) list;
  capability_uses : Types.capability_set;
}

type contract = Body.contract = { checked : checked; counts : Form.counts }

type 'value outcome = 'value Body.outcome = {
  result : ('value * Catalog.diagnostic list, Catalog.diagnostic list) result;
  used_imports : string list;
}

let run_while_checking (key : Names.key) check =
  Compiler_bug.run_while_doing ~stage:"Infer"
    (fun () -> Names.show_key key)
    (fun () ->
      try check ()
      with Interface.Properties.Recursion_limit diagnostic ->
        { result = Error [ Catalog.Inference (Interface diagnostic) ]; used_imports = [] })

let check_contract lookups key = run_while_checking key (fun () -> Body.check_contract lookups key)

let check_body lookups key contract =
  run_while_checking key (fun () -> Body.check_body lookups key contract)

let show_resolution = Tables.show_resolution

let statement_diverges (tables : tables) =
  State.diverges ~is_never:(fun (value : Syntax.expression) ->
      match tables.types.(value.id) with Some Types.Never -> true | _ -> false)

module For_testing = struct
  let is_written_expression = Form.For_testing.is_written_expression
end
