include Tree
module Graph = Graph
module Lent_roots = Lent_roots
module Bound = Bound
include Walk
include Parts

let find_local_name : source_local -> string option = function
  | Declared { name; _ } | Trait_parameter { name; _ } -> Some name
  | Self -> Some "self"
  | Synthetic _ -> None
