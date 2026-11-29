type written_part = { root : string; field_path : string list; is_elements : bool }
type written_modifies_entry = { origin : Source.origin; part : written_part option }

type t = {
  find_code : Path.key -> Mir.code option;
  list_places_without_keyword : Path.key -> (Source.node_id * Language.Mode.t) list;
  list_mode_keywords : Path.key -> Core.mode_keyword list;
  list_bare_names : Path.key -> (Source.node_id * string) list;
  list_parameter_types : Path.key -> (Source.node_id * Source.node_id) list;
  find_written_modifies : Path.key -> written_modifies_entry list option;
  interface : Interface.Lookups.t;
}
