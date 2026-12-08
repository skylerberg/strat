let normalize interface ty =
  Interface.Impls.normalize interface ~list_bounds:Interface.Impls.list_no_bounds ty

let normalize_argument interface (argument : Types.argument) =
  match argument with Type ty -> Types.Type (normalize interface ty) | argument -> argument

let substitute_type interface instance ty = normalize interface (Types.substitute instance ty)

let substitute_argument interface instance argument =
  normalize_argument interface (Types.substitute_argument instance argument)

let substitute_trait interface instance (trait : Types.trait_reference) =
  let trait = Types.substitute_trait instance trait in
  { trait with trait_arguments = List.map (normalize_argument interface) trait.trait_arguments }

let list_trait_methods interface trait =
  List.map
    (fun (declared : Types.trait_method) ->
      Path.Method { owner = trait; name = declared.method_name })
    (Interface.Definition.read_trait_interface interface trait).methods

let rec list_methods_of_evidence_for_method (interface : Interface.Lookups.t) ~trait
    (evidence : Types.evidence) (declared : Types.trait_method) =
  match Interface.Impls.locate_method interface evidence ~name:declared.method_name with
  | Some Interface.Impls.Declaration_for_view ->
      [ Path.Method { owner = trait; name = declared.method_name } ]
  | Some (Method_of_impl { impl; _ }) ->
      [ Path.Method { owner = impl; name = declared.method_name } ]
  | Some (Synthesized_for_tuple { trait = tuple_trait; element_evidences; _ }) ->
      Path.Method { owner = tuple_trait; name = declared.method_name }
      :: List.concat_map
           (fun element_evidence ->
             list_methods_of_evidence_for_method interface ~trait:tuple_trait element_evidence
               declared)
           element_evidences
  | None -> []

let list_methods_of_evidence (interface : Interface.Lookups.t) ~trait (evidence : Types.evidence) =
  List.concat_map
    (list_methods_of_evidence_for_method interface ~trait evidence)
    (Interface.Definition.read_trait_interface interface trait).methods

let is_self_of_enclosing_trait (type_ : Types.ty) =
  match type_ with
  | Parameter self | Projection { base = Parameter self; _ } -> Types.is_self_parameter self
  | _ -> false

let list_instance_field_types (interface : Interface.Lookups.t) (ty : Types.ty) =
  match Types.strip_view ty with
  | Named { path; arguments } -> (
      match Interface.Definition.find_interface interface path with
      | Some (Interface.Environment.Type_interface type_interface) ->
          Types.list_instance_field_types type_interface arguments
      | Some _ | None -> [])
  | _ -> []

type satisfied_bound = {
  satisfied : Types.trait_reference;
  of_type : Types.ty;
  evidence : Types.evidence;
  is_assumed_by_an_impl : bool;
}

type assumption = {
  assumer : Path.t;
  parameter : Types.parameter option;
  assumed : Types.ty * Types.trait_reference;
}

let rec list_bounds_that_evidence_assumes interface : Types.evidence -> assumption list = function
  | Bound -> []
  | Derived_for_tuple { element_evidences; _ } ->
      List.concat_map (list_bounds_that_evidence_assumes interface) element_evidences
  | Impl { impl; substitution } | Derived_for_view { viewed = impl; substitution } ->
      let impl_interface = Interface.Definition.read_impl_interface interface impl in
      List.map
        (fun ({ parameter; argument; bound } : Interface.Impls.required_bound) ->
          { assumer = impl; parameter = Some parameter; assumed = (argument, bound) })
        (Interface.Impls.list_required_bounds_of_parameters impl_interface.impl_generics
           substitution)
      @ List.map
          (fun assumed -> { assumer = impl; parameter = None; assumed })
          (Interface.Impls.list_associated_type_bounds interface impl_interface substitution)

module Visited_table = Hashtbl.Make (Structural_key.Make (struct
  type t = Path.t * Types.ty * bool
end))

let collect_satisfied_bounds interface roots =
  let visited = Visited_table.create 16 in
  let satisfied_bounds = ref [] and assumptions = ref [] in
  let rec visit ~is_assumed_by_an_impl ((of_type : Types.ty), (bound : Types.trait_reference)) =
    List.iter
      (fun (satisfied : Types.trait_reference) ->
        let key = (satisfied.trait, of_type, is_assumed_by_an_impl) in
        if not (Visited_table.mem visited key) then (
          Visited_table.replace visited key ();
          let evidence =
            Interface.Impls.resolve_evidence interface Types.no_substitution ~self_type:of_type
              ~trait:satisfied Bound
          in
          satisfied_bounds :=
            { satisfied; of_type; evidence; is_assumed_by_an_impl } :: !satisfied_bounds;
          List.iter
            (fun (assumption : assumption) ->
              assumptions := assumption :: !assumptions;
              visit ~is_assumed_by_an_impl:true assumption.assumed)
            (list_bounds_that_evidence_assumes interface evidence)))
      (Interface.Properties.list_bound_closure interface ~self:of_type bound)
  in
  List.iter (visit ~is_assumed_by_an_impl:false) roots;
  (List.rev !satisfied_bounds, List.rev !assumptions)

let list_satisfied_bounds interface roots = fst (collect_satisfied_bounds interface roots)

let list_impls_of_bounds interface roots =
  let satisfied, assumptions = collect_satisfied_bounds interface roots in
  ( List.filter_map
      (fun (bound : satisfied_bound) ->
        match bound.evidence with
        | Impl { impl; _ } | Derived_for_view { viewed = impl; _ } -> Some impl
        | Derived_for_tuple _ | Bound -> None)
      satisfied,
    assumptions )

let list_methods_of_satisfied_bound interface { satisfied; of_type; evidence; _ } =
  match evidence with
  | Bound ->
      if is_self_of_enclosing_trait of_type then list_trait_methods interface satisfied.trait
      else []
  | Impl _ | Derived_for_view _ | Derived_for_tuple _ ->
      list_methods_of_evidence interface ~trait:satisfied.trait evidence

let list_code_of_impl_for interface bound =
  List.concat_map
    (list_methods_of_satisfied_bound interface)
    (list_satisfied_bounds interface [ bound ])

type dictionary = {
  parameter : Types.parameter;
  argument : Types.ty;
  methods : Path.t list;
  assumed_methods : Path.t list;
  assumptions : assumption list;
}

let make_dictionary interface instance
    ({ parameter; argument; bound } : Interface.Impls.required_bound) =
  let argument = substitute_type interface instance argument in
  let satisfied, assumptions =
    collect_satisfied_bounds interface [ (argument, substitute_trait interface instance bound) ]
  in
  let own, assumed =
    List.partition (fun (bound : satisfied_bound) -> not bound.is_assumed_by_an_impl) satisfied
  in
  {
    parameter;
    argument;
    methods = List.concat_map (list_methods_of_satisfied_bound interface) own;
    assumed_methods = List.concat_map (list_methods_of_satisfied_bound interface) assumed;
    assumptions;
  }

let list_dictionary_methods dictionary = dictionary.methods @ dictionary.assumed_methods

let list_dictionaries interface ?(instance = Types.no_substitution) generics substitution =
  List.filter
    (fun dictionary -> list_dictionary_methods dictionary <> [])
    (List.map
       (make_dictionary interface instance)
       (Interface.Impls.list_required_bounds_of_parameters generics substitution))

let list_code_passed_to_self (interface : Interface.Lookups.t) ~trait substitution =
  match Types.find_argument (Types.make_self_parameter trait) substitution with
  | Some (Type self) ->
      list_code_of_impl_for interface
        ( self,
          {
            trait;
            trait_arguments =
              List.filter_map
                (fun (generic : Types.generic) -> Types.find_argument generic.generic substitution)
                (Interface.Definition.read_trait_interface interface trait).trait_generics;
            associated = [];
          } )
  | Some (Value _) | None -> []

let list_code_passed_to_generics interface ?instance generics substitution =
  List.concat_map list_dictionary_methods
    (list_dictionaries interface ?instance generics substitution)

let rec bind_generics substitution (generics : Types.generic list) arguments =
  match (generics, arguments) with
  | generic :: generics, argument :: arguments ->
      bind_generics (Types.bind_argument generic.generic argument substitution) generics arguments
  | _ -> substitution

let list_dictionaries_of_callee interface instance path ~bound_by_owner type_arguments =
  match Interface.Impls.read_signature interface path with
  | Some (signature : Types.signature) ->
      list_dictionaries interface ~instance signature.generics
        (bind_generics bound_by_owner
           (List.filter
              (fun (generic : Types.generic) ->
                Option.is_none (Types.find_argument generic.generic bound_by_owner))
              signature.generics)
           type_arguments)
  | None -> []

let list_code_passed_with_function_value interface instance path
    (instantiation : Types.instantiation) =
  List.concat_map list_dictionary_methods
    (list_dictionaries_of_callee interface instance path ~bound_by_owner:Types.no_substitution
       instantiation.type_arguments)

type resolution = {
  target : Path.t option;
  callee : Path.t option;
  dictionaries : dictionary list Lazy.t;
}

let resolve_callee (interface : Interface.Lookups.t) instance (callee : _ Instructions.target) =
  match callee with
  | Function { path; instantiation } ->
      {
        target = Some path;
        callee = Some path;
        dictionaries =
          lazy
            (list_dictionaries_of_callee interface instance path
               ~bound_by_owner:Types.no_substitution instantiation.type_arguments);
      }
  | Trait_method { trait; name; self_type; evidence; instantiation } -> (
      let evidence =
        Interface.Impls.resolve_evidence interface instance ~self_type ~trait evidence
      in
      let self_type = substitute_type interface instance self_type in
      let trait = substitute_trait interface instance trait in
      let declaration = Path.Method { owner = trait.trait; name } in
      let type_arguments =
        List.map (substitute_argument interface instance) instantiation.type_arguments
      in
      let list_dictionaries_of path ~bound_by_owner =
        lazy
          (list_dictionaries_of_callee interface Types.no_substitution path
             ~bound_by_owner:(bound_by_owner ()) type_arguments)
      in
      let declared target =
        {
          target;
          callee = Some declaration;
          dictionaries =
            list_dictionaries_of declaration ~bound_by_owner:(fun () ->
                Types.make_trait_substitution
                  (Interface.Definition.read_trait_interface interface trait.trait).trait_generics
                  ~self:self_type trait);
        }
      in
      match Interface.Impls.locate_method interface evidence ~name with
      | Some (Declaration_for_view | Synthesized_for_tuple _) -> declared (Some declaration)
      | Some (Method_of_impl { impl; substitution }) ->
          let method_ = Path.Method { owner = impl; name } in
          {
            target = Some method_;
            callee = Some method_;
            dictionaries = list_dictionaries_of method_ ~bound_by_owner:(fun () -> substitution);
          }
      | None -> declared (if is_self_of_enclosing_trait self_type then Some declaration else None))
  | Intrinsic { operation; _ } when Intrinsic.has_contract operation ->
      {
        target = Some (Intrinsic.make_contract_path operation);
        callee = None;
        dictionaries = lazy [];
      }
  | Capability_method _ | Intrinsic _ | Indirect _ ->
      { target = None; callee = None; dictionaries = lazy [] }

let list_callee_modified_parts ~read_signature interface instance (callee : Instructions.callee)
    position : Types.modified list option =
  let list_parts_of path =
    Option.bind (read_signature path) (fun signature ->
        Types.list_modified_parts signature position)
  in
  match callee.target with
  | Function _ | Trait_method _ ->
      Option.bind (resolve_callee interface instance callee.target).callee list_parts_of
  | Capability_method { capability; name } ->
      list_parts_of (Path.Method { owner = capability; name })
  | Intrinsic { operation = Buffer Storage_swap; _ } when position = 0 ->
      Some [ { position; field_path = []; is_elements = true } ]
  | Intrinsic _ -> None
  | Indirect function_value -> (
      match Types.strip_view (Instructions.extract_operand_type function_value) with
      | Types.Function function_type -> Types.list_function_modified_parts function_type position
      | _ -> None)

let list_callee_viewed_parts ~read_signature interface instance (callee : Instructions.callee) :
    Types.viewed list option =
  let find_views_of path =
    Option.bind (read_signature path) (fun (signature : Types.signature) -> signature.views)
  in
  match callee.target with
  | Function _ | Trait_method _ ->
      Option.bind (resolve_callee interface instance callee.target).callee find_views_of
  | Capability_method { capability; name } ->
      find_views_of (Path.Method { owner = capability; name })
  | Intrinsic { operation; _ } -> (Intrinsic_signatures.make_signature operation).views
  | Indirect function_value -> (
      match Types.strip_view (Instructions.extract_operand_type function_value) with
      | Types.Function function_type -> function_type.views
      | _ -> None)
