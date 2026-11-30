type expansion = { impls : Syntax.top_level list; rejections : Catalog.diagnostic list }

val expand :
  resolve_type:(Syntax.path -> Path.t option) ->
  written_impl_heads:(Path.t * Path.t) list ->
  Names.key ->
  Syntax.definition Syntax.item ->
  expansion
