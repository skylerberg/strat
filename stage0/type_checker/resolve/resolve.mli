module Names : module type of struct
  include Names
end
with module Scope := Names.Scope

module Namespace = Namespace

module Parts : sig
  type part = Parts.part = Header | Body | Member_header of int | Member_body of int

  val list_broken_parts :
    spans:Source.Definition_span.t array ->
    syntax_errors:Source.Definition_span.t list ->
    Syntax.definition ->
    part list
end

module Prelude : sig
  val find_type : string -> Path.module_ option
end

type specification_function = Walk.specification_function =
  | Log
  | Power
  | Call_cost of Language.Metric.t
  | Calls

type module_path = Walk.module_path = {
  module_ : Path.module_;
  imported : Path.module_ option;
  last_name : Syntax.name;
}

type target = Walk.target =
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

type bracket = Walk.bracket = Index | Type_arguments | Method_bracket
type section = Walk.section = Interface | Contract | Body

type value = Walk.value =
  | Value_local of Syntax.id
  | Value_generic of Types.parameter
  | Value_field of string
  | Value_law_parameter of int

type resolved = {
  names : target option array;
  brackets : bracket option array;
  holes : (Syntax.id * (string * value) list) list;
}

type resolution = { resolved : resolved; used_imports : string list }

val sections : section list
val merge : resolved list -> resolved
val list_referenced_definitions : resolved -> Path.t list

type head = {
  name : Syntax.name;
  target : target;
  type_arguments : Syntax.bracket_item list option;
}

val find_head : resolved -> Syntax.expression -> head option

type container = Walk.container = {
  path : Path.t;
  definition : Syntax.definition;
  is_header_broken : bool;
}

type inputs = Walk.inputs = {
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

type needed_lookups = Walk.needed_lookups = {
  modules : Path.module_ list;
  entries : (Path.module_ * string) list;
  law_traits : (Path.module_ * string) list;
}

val extract_law_parameters : Syntax.definition -> string -> string list option

val list_needed_lookups :
  from:Path.module_ ->
  visible_packages:Path.package list ->
  imports:(string * Path.module_) list ->
  is_first:bool ->
  Syntax.definition ->
  needed_lookups

val resolve : inputs -> (section * (resolution, Catalog.diagnostic list) result option) list

type checked_import = {
  import : Namespace.import;
  module_exists : bool;
  local_entry : Names.entry option;
}

val list_file_diagnostics :
  module_:Path.module_ ->
  dependencies:Path.package list ->
  used:string list option ->
  checked_import list ->
  Catalog.Resolve.import list

type trait_header = {
  associated : string list;
  capabilities : string list;
  required : Path.t list;
  laws : string list;
}

val make_trait_header : Syntax.definition -> resolved -> trait_header option
