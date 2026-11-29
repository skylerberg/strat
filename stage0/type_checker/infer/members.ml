let lookup_member (state : State.state) member =
  Resolve.Names.lookup_member state.lookups.names ~from:state.key.module_ member

let lookup_method state owner name : Path.t Resolve.Names.lookup =
  lookup_member state (Method { owner; name })

let has_visible_method state owner name =
  match lookup_method state owner name with Visible _ -> true | Hidden _ | Absent -> false

let make_hidden_error state at (hidden, visibility) =
  State.make_error_type state (Hidden_member { at; hidden; visibility })

let find_trait_method (lookups : Lookups.t) trait name =
  Interface.Definition.find_trait_method lookups.interface trait ~name

let find_fields (lookups : Lookups.t) path arguments =
  Option.bind (Interface.Definition.find_type_interface lookups.interface path) (fun interface ->
      Types.instantiate_fields interface arguments)

let find_variants (lookups : Lookups.t) path arguments =
  Option.bind (Interface.Definition.find_type_interface lookups.interface path) (fun interface ->
      Types.instantiate_variants interface arguments)

let are_fields_visible (lookups : Lookups.t) ~package (path : Path.t) =
  Path.locate_package path = package
  ||
  match Interface.Definition.find_type_interface lookups.interface path with
  | Some { opaque; _ } -> not opaque
  | None -> true

let is_tuple_type (lookups : Lookups.t) (path : Path.t) =
  match Interface.Definition.find_type_interface lookups.interface path with
  | Some { is_tuple; _ } -> is_tuple
  | None -> false

let list_trait_generics (lookups : Lookups.t) trait =
  match Interface.Definition.find_trait_interface lookups.interface trait with
  | Some interface -> interface.trait_generics
  | None -> []

let read_method_signature signatures (lookups : Lookups.t) trait method_ =
  Signatures.read_of_method signatures lookups.interface ~owner:trait method_
