type assumption = {
  assumer : Path.t;
  parameter : Types.parameter option;
  assumed : Types.ty * Types.trait_reference;
}

type dictionary = {
  parameter : Types.parameter;
  argument : Types.ty;
  methods : Path.t list;
  assumed_methods : Path.t list;
  assumptions : assumption list;
}

type resolution = {
  target : Path.t option;
  callee : Path.t option;
  dictionaries : dictionary list Lazy.t;
}

val substitute_type : Interface.Lookups.t -> Types.substitution -> Types.ty -> Types.ty

val substitute_trait :
  Interface.Lookups.t -> Types.substitution -> Types.trait_reference -> Types.trait_reference

type satisfied_bound = {
  satisfied : Types.trait_reference;
  of_type : Types.ty;
  evidence : Types.evidence;
  is_assumed_by_an_impl : bool;
}

val list_satisfied_bounds :
  Interface.Lookups.t -> (Types.ty * Types.trait_reference) list -> satisfied_bound list

val list_methods_of_evidence : Interface.Lookups.t -> trait:Path.t -> Types.evidence -> Path.t list

val bind_generics :
  Types.substitution -> Types.generic list -> Types.argument list -> Types.substitution

val list_dictionary_methods : dictionary -> Path.t list

val list_impls_of_bounds :
  Interface.Lookups.t -> (Types.ty * Types.trait_reference) list -> Path.t list * assumption list

val list_code_passed_to_self :
  Interface.Lookups.t -> trait:Path.t -> Types.substitution -> Path.t list

val list_code_passed_to_generics :
  Interface.Lookups.t ->
  ?instance:Types.substitution ->
  Types.generic list ->
  Types.substitution ->
  Path.t list

val list_code_passed_with_function_value :
  Interface.Lookups.t -> Types.substitution -> Path.t -> Types.instantiation -> Path.t list

val resolve_callee :
  Interface.Lookups.t -> Types.substitution -> 'operand Instructions.target -> resolution

val list_callee_modified_parts :
  read_signature:(Path.t -> Types.signature option) ->
  Interface.Lookups.t ->
  Types.substitution ->
  Instructions.callee ->
  int ->
  Types.modified list option

val list_callee_viewed_parts :
  read_signature:(Path.t -> Types.signature option) ->
  Interface.Lookups.t ->
  Types.substitution ->
  Instructions.callee ->
  Types.viewed list option

val list_instance_field_types : Interface.Lookups.t -> Types.ty -> Types.ty list
