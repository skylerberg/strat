type t = {
  find_code : Path.key -> Mir.code option;
  list_places_without_keyword : Path.key -> (Source.node_id * Language.Mode.t) list;
  list_mode_keywords : Path.key -> (Source.node_id * Source.node_id) list;
  list_modifies_entries : Path.key -> Interface.Environment.modifies_entry list;
  interface : Interface.Lookups.t;
}
