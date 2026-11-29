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

type lookups = {
  visible_packages : Path.package -> Path.package list;
  module_exists : Path.module_ -> bool;
  find : Path.module_ -> string -> Names.entry option;
}

val builtin_entries : Names.entry list
val list_entries : Syntax.file -> Names.entry list

val list_needed_lookups :
  visible_packages:Path.package list ->
  (Path.file * Syntax.file) list ->
  Path.module_ list * (Path.module_ * string) list

val declare : lookups -> (Path.file * Syntax.file * string) list -> module_declarations
val find_impl_heads : Names.lookups -> Path.t -> (Path.t * Path.t) option
val compare_key : Names.key -> Names.key -> int
