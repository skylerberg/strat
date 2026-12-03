include module type of struct
  include Tree
end

module Graph = Graph
module Lent_roots = Lent_roots
module Bound = Bound

include module type of struct
  include Walk
end

include module type of struct
  include Parts
end

val find_local_name : source_local -> string option
