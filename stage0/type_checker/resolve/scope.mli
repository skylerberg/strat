val is_restricted_module : from:Path.module_ -> Path.module_ -> bool
val resolve_used_module : Names.lookups -> from:Path.module_ -> Syntax.path -> Path.module_

type module_lookup =
  | Found_module of { module_ : Path.module_; imported : Path.module_ option }
  | Restricted_module
  | Ambiguous_module of Path.module_ * Path.module_
  | No_module
  | No_package

val lookup_module :
  Names.lookups ->
  visible_packages:Path.package list ->
  from:Path.module_ ->
  imports:(string * Path.module_) list ->
  string ->
  string list ->
  module_lookup

val find_bare_type : Names.lookups -> from:Path.module_ -> string -> (Names.entry * Path.t) option
