type node = Node of Source.origin | Definition | In_definition of Path.key * Source.origin
type description = node Description.t
