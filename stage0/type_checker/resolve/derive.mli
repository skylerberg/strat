type derived_unit = { tree : Definition_tree.t; positions : Syntax.unit_positions }
type derived_impl = { header : derived_unit; methods : derived_unit list }

val expand :
  resolve_trait:(Syntax.path -> Path.t option) ->
  type_path:Path.t ->
  Syntax.type_definition ->
  Syntax.unit_positions ->
  derived_impl list
