include module type of struct
  include Tree
end

module Graph = Graph

include module type of struct
  include Walk
end

include module type of struct
  include Parts
end

val find_local_name : Shared_types.local -> string option
