type local = Core_local of Mir.source_local | Mir_local of Mir.local | Ghost of int

include Map.S with type key = local

val make_key : Mir.local_info array -> Mir.local -> local
