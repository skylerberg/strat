type written_part = { root : string; field_path : string list; is_elements : bool }
type written_modifies_entry = { origin : Core.origin; part : written_part option }

type t = {
  find_code : Resolve.Names.key -> Mir.code option;
  list_places_without_keyword : Resolve.Names.key -> (Core.id * Language.Mode.t) list;
  list_mode_keywords : Resolve.Names.key -> Core.mode_keyword list;
  list_bare_names : Resolve.Names.key -> (Core.id * string) list;
  list_parameter_types : Resolve.Names.key -> (Core.id * Core.id) list;
  find_written_modifies : Resolve.Names.key -> written_modifies_entry list option;
  interface : Interface.Lookups.t;
}
