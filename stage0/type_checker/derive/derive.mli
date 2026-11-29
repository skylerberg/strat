type expansion = {
  impls : (Path.file * Syntax.top_level) list;
  rejections : (Names.key * Catalog.diagnostic) list;
}

val expand : Names.lookups -> Resolve.Namespace.module_declarations -> expansion
