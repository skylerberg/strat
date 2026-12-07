type checked = {
  form : Core.t;
  tables : Tables.published;
  used_packages : Path.package list;
  places_without_keyword : (Syntax.id * Language.Mode.t) list;
  mode_keywords : (Source.node_id * Source.node_id) list;
  capability_uses : Types.capability_set;
}

type contract = { checked : checked; counts : Form.counts }

type 'value outcome = {
  result : ('value * Catalog.diagnostic list, Catalog.diagnostic list) result;
  used_imports : string list;
}

val check_contract : Lookups.t -> Names.key -> contract outcome
val check_body : Lookups.t -> Names.key -> contract -> checked outcome
