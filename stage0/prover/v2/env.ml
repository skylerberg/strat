type source = { key : Resolve.Names.key; definition : Path.t }

type unsupported = {
  location : Obligation.location;
  construct : Catalog.Prover.construct;
  foreign_definition : Path.t option;
}

exception Unsupported of unsupported

type t = {
  lookups : Lookups.t;
  current : Path.t;
  node : Path.t;
  home : Resolve.Names.key;
  condition : Types.condition;
  bounds : Interface.Impls.bounds;
  inherits_precondition : bool;
  available : Types.capability_set;
  terminates : bool;
  measures : Mir.formula list;
  proven_laws : (Types.trait_reference * Types.ty) option;
  visible_types : (Types.type_interface * Types.substitution) option Tables.Type_table.t;
  type_clauses : (source * Mir.type_clauses option Lazy.t) option Tables.Path_table.t;
  signatures : Types.signature option Tables.Path_table.t;
}

let list_definition_bounds (lookups : Lookups.t) ~(current : Path.t) ~(condition : Types.condition)
    : Interface.Impls.bounds =
  let list_impl_generics path =
    match Interface.Definition.find_impl_interface lookups.interface path with
    | Some interface -> interface.impl_generics
    | None -> []
  in
  let generics =
    match current with
    | Method { owner; _ } -> (
        list_impl_generics owner
        @
        match Interface.Impls.read_signature lookups.interface current with
        | Some signature -> signature.generics
        | None -> [])
    | _ -> (
        match Interface.Impls.read_signature lookups.interface current with
        | Some signature -> signature.generics
        | None -> list_impl_generics current)
  in
  let list_self_bounds (parameter : Types.parameter) =
    match
      if Types.is_self_parameter parameter then
        Interface.Definition.find_trait_interface lookups.interface parameter.owner
      else None
    with
    | Some interface ->
        [
          {
            Types.trait = parameter.owner;
            trait_arguments = Types.list_generic_arguments interface.trait_generics;
            associated = [];
          };
        ]
    | None -> []
  in
  Interface.Impls.add_condition_bounds lookups.interface
    (Interface.Properties.Bounds.close lookups.interface (fun parameter ->
         list_self_bounds parameter @ Types.list_bounds generics parameter))
    condition

let make ?node ?(condition = []) ?(available = Types.no_capabilities) ?proven_laws
    (lookups : Lookups.t) ~home ~current ~terminates ~measures ~inherits_precondition =
  let node = Option.value node ~default:current in
  {
    lookups;
    current;
    node;
    home;
    condition;
    bounds = list_definition_bounds lookups ~current ~condition;
    inherits_precondition;
    available;
    terminates;
    measures;
    proven_laws;
    visible_types = Tables.Type_table.create 16;
    type_clauses = Tables.Path_table.create 16;
    signatures = Tables.Path_table.create 16;
  }

let raise_bug format = Compiler_bug.raise_bug ~stage:"Prover" format

let raise_unsupported ?foreign_definition location construct =
  raise (Unsupported { location; construct; foreign_definition })

let make_source (key : Resolve.Names.key) = { key; definition = key.path }

let read_source_at_key (lookups : Lookups.t) key =
  ignore (lookups.mir.read_body_part key);
  make_source key

let find_source (lookups : Lookups.t) (path : Path.t) =
  Option.map
    (fun ((origin : Interface.form_origin), substitution) ->
      let source =
        match origin with
        | Written key | Inherited key -> make_source key
        | Derived type_key -> { key = type_key; definition = path }
      in
      (source, substitution, origin))
    (lookups.mir.find_form_origin path)

let is_home env (source : source) = source.key = env.home

let locate env (source : source) origin : Obligation.location =
  if is_home env source then Node origin else Whole_definition

let quote (source : source) origin : Catalog.Prover.quoted = { key = source.key; origin }

let read_parameter_name (parameter : Mir.parameter) =
  match parameter.local with
  | Self -> "self"
  | local -> Option.value (Mir.find_local_name local) ~default:"_"

let remove_panic (uses : Types.capability_set) =
  Types.replace_capabilities
    (function
      | Types.Capability_unless_values _ | Types.Built_in Panic -> Some Types.no_capabilities
      | _ -> None)
    uses

let read_signature env path =
  match Tables.Path_table.find_opt env.signatures path with
  | Some signature -> signature
  | None ->
      let signature = Interface.Impls.read_signature env.lookups.interface path in
      Tables.Path_table.replace env.signatures path signature;
      signature
