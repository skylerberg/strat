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

val show_resolution : resolution -> string

type tables = Tables.published = {
  types : Types.ty option array;
  local_types : Types.ty option array;
  resolutions : resolution option array;
  callees : Path.t option array;
}

val statement_diverges : tables -> Syntax.statement -> bool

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

val check_contract : Lookups.t -> Names.key -> contract outcome
val check_body : Lookups.t -> Names.key -> contract -> checked outcome

module For_testing : sig
  val is_written_expression : Syntax.expression -> Core.kind -> bool
end
