type declared_definition = {
  declaration : Names.declaration;
  file : Path.file;
  position : int;
  container : Names.key option;
  item : Syntax.definition Syntax.item;
}

type import = { name : string; module_ : Path.module_; base : int; stop : int }

type module_declarations = {
  definitions : declared_definition list;
  imports : (Path.file * import list) list;
  impls : ((Path.t * Path.t) * Path.t) list;
  law_proofs : (Names.law_proof_name * Names.key) list;
}

val builtin_entries : Names.entry list
val list_entries : Syntax.file -> Names.entry list
val list_parameter_names : Syntax.generic_parameter list -> string list
val declare : Names.lookups -> (Path.file * Syntax.file * string) list -> module_declarations

val find_type_path :
  Names.lookups -> module_declarations -> Path.file -> Syntax.path -> Path.t option

val add_definitions :
  Names.lookups ->
  files:(Path.file * string) list ->
  module_declarations ->
  (Path.file * Syntax.top_level) list ->
  module_declarations

val find_impl_heads : Names.lookups -> Path.t -> (Path.t * Path.t) option
val compare_key : Names.key -> Names.key -> int
