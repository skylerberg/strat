val expand :
  resolve_trait:(Syntax.path -> Path.t option) ->
  type_path:Path.t ->
  text:string ->
  Syntax.definition Syntax.item ->
  Syntax.top_level list
