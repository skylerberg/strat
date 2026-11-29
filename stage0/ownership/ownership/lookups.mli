type t = {
  find_code : Path.key -> Mir.code option;
  list_places_without_keyword : Path.key -> (Syntax.id * Language.Mode.t) list;
  list_mode_keywords : Path.key -> Core.mode_keyword list;
  interface : Interface.Lookups.t;
}
