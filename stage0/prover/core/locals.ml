type local = Core_local of Mir.source_local | Mir_local of Mir.local | Ghost of int

include Map.Make (struct
  type t = local

  let compare = compare
end)

let make_key (infos : Mir.local_info array) local =
  match infos.(local).kind with
  | Source { local = core; _ } -> Core_local core
  | Ghost ghost -> Ghost ghost
  | Temporary | Lent _ | Ghost_parameter _ -> Mir_local local
