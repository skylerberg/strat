include Tree
module Graph = Graph
include Walk
include Parts

let find_local_name : Shared_types.local -> string option = function
  | Declared { name; _ } | Trait_parameter { name; _ } -> Some name
  | Self -> Some "self"
  | Synthetic _ -> None
