type specification_function = Log | Power | Call_cost of Language.Metric.t | Calls

type module_path = {
  module_ : Path.module_;
  imported : Path.module_ option;
  last_name : Syntax.name;
}

type target =
  | Binding
  | Local of Syntax.id
  | Law_parameter of int
  | Type_parameter of Types.parameter
  | Capability_parameter of Types.parameter
  | Value_parameter of Types.parameter
  | Definition of Names.named * Path.t
  | Variant of Path.t * string
  | Module of module_path
  | Field of string
  | Result_value
  | Old
  | Identical
  | Visited
  | Final
  | Specification_function of specification_function
  | Unknown of Catalog.reported

type bracket = Index | Type_arguments | Method_bracket
type section = Interface | Contract | Body

type value =
  | Value_local of Syntax.id
  | Value_generic of Types.parameter
  | Value_field of string
  | Value_law_parameter of int

type section_names = {
  names : target option array;
  brackets : bracket option array;
  mutable holes : (Syntax.id * (string * value) list) list;
  mutable diagnostics : Catalog.diagnostic list;
  mutable used_imports : string list;
}

type container = { path : Path.t; definition : Syntax.definition; is_header_broken : bool }

type inputs = {
  key : Names.key;
  definition : Syntax.definition;
  node_count : int;
  broken_parts : Parts.part list;
  container : container option;
  first_file : Path.file option Lazy.t;
  imports : (string * Path.module_) list Lazy.t;
  visible_packages : Path.package list Lazy.t;
  find : Path.module_ -> string -> Names.entry option;
  module_exists : Path.module_ -> bool;
  find_law_parameters : Path.t -> string -> string list option;
  list_entries : Path.module_ -> Names.entry list;
  list_types_with_variant : string -> string list;
}

type needed_lookups = {
  modules : Path.module_ list;
  entries : (Path.module_ * string) list;
  law_traits : (Path.module_ * string) list;
}

type state

val create : inputs -> state
val lookup_section_names : state -> section -> section_names
val report : state -> Catalog.Resolve.t -> unit
val extract_law_parameters : Syntax.definition -> string -> string list option

val list_needed_lookups :
  from:Path.module_ ->
  visible_packages:Path.package list ->
  imports:(string * Path.module_) list ->
  Syntax.definition ->
  needed_lookups

val resolve_definition :
  state -> path:Path.t -> ?container:Path.t * Syntax.definition -> Syntax.definition -> unit
