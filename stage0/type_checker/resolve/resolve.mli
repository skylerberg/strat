module Exports : sig
  type t = Exports.t

  val empty : t
  val of_entries : modules:Path.module_ list -> entries:(Path.module_ * Names.entry list) list -> t
  val has_module : t -> Path.module_ -> bool
  val find : t -> Path.module_ -> string -> Names.entry option
  val list_entries : t -> Path.module_ -> Names.entry list
end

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
val list_referenced_modules : resolved -> Path.module_ list

type head = {
  name : Syntax.name;
  target : target;
  type_arguments : Syntax.bracket_item list option;
}

val find_head : resolved -> Syntax.expression -> head option

type trait_header = {
  associated : string list;
  capabilities : string list;
  required : Path.t list;
  laws : string list;
}

val find_law_parameters : Syntax.definition -> string -> string list option

type definition_resolution = {
  declared : Namespace.declared_definition;
  broken_parts : Parts.part list;
  sections : (section * (resolution, Catalog.diagnostic list) result option) list;
  trait_header : trait_header option;
  referenced_definitions : Path.t list;
  referenced_modules : Path.module_ list;
}

type module_resolution = {
  definitions : definition_resolution list;
  file_diagnostics : (Path.file * Catalog.Resolve.import list) list;
  read_modules : Path.module_ list;
}

val resolve_module :
  exports:Exports.t ->
  visible_packages:Path.package list ->
  dependencies:Path.package list ->
  parse_error_files:Path.file list ->
  find_law_parameters:(Path.t -> string -> string list option) ->
  module_:Path.module_ ->
  Namespace.module_declarations ->
  module_resolution
