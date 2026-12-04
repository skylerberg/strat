type root = Local of Mir.source_local | Temporary of Mir.local | Constant of Path.t | Environment
type step = Field of string | Tuple_element of int | Element of Mir.node | Range of Mir.node
type t = { root : root; steps : step list }
type overlap = Disjoint | Overlapping | Maybe_disjoint of Mir.node list * Mir.node list

val classify_overlap : t -> t -> overlap
