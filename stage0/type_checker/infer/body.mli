type checked = {
  form : Core.t;
  tables : Tables.published;
  used_packages : Path.package list;
  places_without_keyword : (Syntax.id * Language.Mode.t) list;
  mode_keywords : (Source.node_id * Source.node_id) list;
  capability_uses : Types.capability_set;
}

type contract = { checked : checked; counts : Form.counts }

val check_contract :
  Lookups.t -> Names.key -> (contract * Catalog.diagnostic list, Catalog.diagnostic list) result

val check_body :
  Lookups.t ->
  Names.key ->
  contract ->
  (checked * Catalog.diagnostic list, Catalog.diagnostic list) result
