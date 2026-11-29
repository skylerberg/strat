type file = { path : Path.file; written : Syntax.file; resolve_type : Syntax.path -> Path.t option }
type rejection = { type_base : int; diagnostic : Catalog.diagnostic }
type expansion = { expanded : Syntax.file; rejections : rejection list }

val expand : file list -> expansion list
