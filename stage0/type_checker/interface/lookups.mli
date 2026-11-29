type t
type elaboration

module Internal : sig
  type fields = {
    find_interface : Path.t -> Environment.interface option;
    read_interface : Resolve.Names.key -> Environment.interface;
    read_scope : Resolve.Names.key -> Environment.known_bounds Environment.scope;
    find_derived_interface : type_:Path.t -> trait:Path.t -> Types.impl_interface option;
    read_type_facts : Path.t -> Environment.type_facts;
    find_grant : Path.package -> Path.package -> Environment.grant option;
    find_constant_value : Path.t -> Constant_value.outcome;
    find_key : Path.t -> Resolve.Names.key option;
    find_container : Resolve.Names.key -> Resolve.Names.key option;
    list_contained : Resolve.Names.key -> Resolve.Names.key list;
    read_declaration : Resolve.Names.key -> Resolve.Names.declaration;
    list_impls_of_type : Path.package -> Path.t -> (Path.t * Path.t) list;
    list_impls_of_trait : Path.package -> Path.t -> Path.t list;
    list_law_proofs : Path.package -> Resolve.Names.law_proof_name -> Resolve.Names.key list;
  }

  type elaboration_fields = {
    interface : t;
    names : Resolve.Names.lookups;
    read_resolved : Resolve.section -> Resolve.Names.key -> Resolve.resolved;
    find_header : Resolve.Names.key -> Environment.header option;
    find_trait_header : Path.t -> Resolve.trait_header option;
    read_elaborated_interface : Resolve.Names.key -> Environment.elaborated_interface;
  }

  val read : t -> fields
  val read_elaboration : elaboration -> elaboration_fields
end

val create :
  find_interface:(Path.t -> Environment.interface option) ->
  read_interface:(Resolve.Names.key -> Environment.interface) ->
  read_scope:(Resolve.Names.key -> Environment.known_bounds Environment.scope) ->
  find_derived_interface:(type_:Path.t -> trait:Path.t -> Types.impl_interface option) ->
  read_type_facts:(Path.t -> Environment.type_facts) ->
  find_grant:(Path.package -> Path.package -> Environment.grant option) ->
  find_constant_value:(Path.t -> Constant_value.outcome) ->
  find_key:(Path.t -> Resolve.Names.key option) ->
  find_container:(Resolve.Names.key -> Resolve.Names.key option) ->
  list_contained:(Resolve.Names.key -> Resolve.Names.key list) ->
  read_declaration:(Resolve.Names.key -> Resolve.Names.declaration) ->
  list_impls_of_type:(Path.package -> Path.t -> (Path.t * Path.t) list) ->
  list_impls_of_trait:(Path.package -> Path.t -> Path.t list) ->
  list_law_proofs:(Path.package -> Resolve.Names.law_proof_name -> Resolve.Names.key list) ->
  t

val create_elaboration :
  interface:t ->
  names:Resolve.Names.lookups ->
  read_resolved:(Resolve.section -> Resolve.Names.key -> Resolve.resolved) ->
  find_header:(Resolve.Names.key -> Environment.header option) ->
  find_trait_header:(Path.t -> Resolve.trait_header option) ->
  read_elaborated_interface:(Resolve.Names.key -> Environment.elaborated_interface) ->
  elaboration
