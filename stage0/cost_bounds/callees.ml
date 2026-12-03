type clause = {
  cost : Mir.cost;
  substitution : Types.substitution;
  written_in : Path.t;
  owner : Model.owner;
}

type named = { path : Path.t; clauses : clause list }

type t =
  | Named of named
  | Bound_method of { self_type : Types.ty; declared : named }
  | By_fields of {
      trait : Types.trait_reference;
      name : string;
      self_type : Types.ty;
      derived : Path.t option;
    }
  | Provider_method of { capability : Path.t; name : string }
  | Function_value of Mir.operand
  | Intrinsic of Intrinsic.operation

let read_costs (lookups : Context.lookups) path =
  match Mir.read_contract lookups.mir path with
  | Some { form; _ } -> List.filter (fun (cost : Mir.cost) -> not cost.expected) form.costs
  | None -> []

let list_clauses (lookups : Context.lookups) path ~substitution =
  let interface = lookups.interface in
  let written ~written_in ~substitution ~extra_condition costs =
    List.map
      (fun (cost : Mir.cost) ->
        ({ cost with holds_when = cost.holds_when @ extra_condition }, substitution, written_in))
      costs
  in
  let own = written ~written_in:path ~substitution ~extra_condition:[] (read_costs lookups path) in
  let inherited =
    match Interface.Impls.find_implemented_method interface path with
    | Some implemented ->
        written ~written_in:implemented.declaration
          ~substitution:
            (Types.substitute_substitution substitution
               (Interface.Impls.bind_method_parameters interface ~declared:implemented.declaration
                  ~written:path implemented.implementation.substitution))
          ~extra_condition:[]
          (read_costs lookups implemented.declaration)
    | None -> []
  in
  let added =
    List.concat_map
      (fun ({ restating_method; substitution = restated; holds_when } :
             Interface.Impls.added_clauses) ->
        written ~written_in:restating_method
          ~substitution:
            (Types.substitute_substitution substitution
               (Interface.Impls.bind_method_parameters interface ~declared:restating_method
                  ~written:path restated))
          ~extra_condition:holds_when
          (read_costs lookups restating_method))
      (Interface.Impls.list_added_clauses interface path)
  in
  List.mapi
    (fun index (cost, substitution, written_in) ->
      {
        cost;
        substitution;
        written_in;
        owner = Model.Clause_of { definition = path; clause = index };
      })
    (own @ inherited @ added)

let resolve_named (lookups : Context.lookups) path instantiation ~fixed =
  let substitution =
    match Interface.Impls.read_signature lookups.interface path with
    | Some signature -> Types.bind_generics signature instantiation ~fixed
    | None -> fixed
  in
  { path; clauses = list_clauses lookups path ~substitution }

let is_derived_impl (lookups : Context.lookups) impl =
  match Interface.Definition.find_impl_interface lookups.interface impl with
  | Some { for_type = Named { path; _ }; implements; _ } -> (
      match Interface.Definition.find_interface lookups.interface path with
      | Some (Type_interface { derives; _ }) -> List.exists (Path.equal implements.trait) derives
      | Some _ | None -> false)
  | Some _ | None -> false

let rec resolve (lookups : Context.lookups) (target : Mir.operand Mir.target) =
  match target with
  | Function { path; instantiation } ->
      Named (resolve_named lookups path instantiation ~fixed:Types.no_substitution)
  | Trait_method { trait; name; self_type; instantiation; evidence } -> (
      match
        Interface.Impls.resolve_evidence lookups.interface Types.no_substitution ~self_type ~trait
          evidence
      with
      | (Impl { impl; _ } | Derived_for_view { viewed = impl; _ }) when is_derived_impl lookups impl
        ->
          By_fields
            {
              trait;
              name;
              self_type = Types.erase_views self_type;
              derived = Some (Path.Method { owner = impl; name });
            }
      | Impl { impl; substitution } | Derived_for_view { viewed = impl; substitution } ->
          Named
            (resolve_named lookups
               (Path.Method { owner = impl; name })
               instantiation ~fixed:substitution)
      | Bound -> (
          match Types.erase_views self_type with
          | Parameter _ | Projection _ ->
              let trait_generics =
                (Interface.Definition.read_trait_interface lookups.interface trait.trait)
                  .trait_generics
              in
              Bound_method
                {
                  self_type;
                  declared =
                    resolve_named lookups
                      (Path.Method { owner = trait.trait; name })
                      instantiation
                      ~fixed:(Types.make_trait_substitution trait_generics ~self:self_type trait);
                }
          | built_in -> By_fields { trait; name; self_type = built_in; derived = None }))
  | Capability_method { capability; name } -> Provider_method { capability; name }
  | Intrinsic { operation; type_arguments } when Intrinsic.has_contract operation ->
      resolve lookups
        (Function
           {
             path = Intrinsic.make_contract_path operation;
             instantiation = { type_arguments; capability_arguments = [] };
           })
  | Intrinsic { operation; _ } -> Intrinsic operation
  | Indirect operand -> Function_value operand

let find_named_path lookups target =
  match resolve lookups target with
  | Named named -> Some named.path
  | By_fields { derived; _ } -> derived
  | Bound_method _ | Provider_method _ | Function_value _ | Intrinsic _ -> None

let list_expected (lookups : Context.lookups) path =
  match Mir.read_contract lookups.mir path with
  | Some { form; _ } -> List.filter (fun (cost : Mir.cost) -> cost.expected) form.costs
  | None -> []
