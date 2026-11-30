type root =
  | Local of Shared_types.local
  | Temporary of Mir.local
  | Constant of Path.t
  | Environment

type step = Field of string | Element of Shared_types.id | Range of Shared_types.id
type t = { root : root; steps : step list }

type overlap =
  | Disjoint
  | Overlapping
  | Maybe_disjoint of Shared_types.id list * Shared_types.id list

val classify_overlap : t -> t -> overlap
