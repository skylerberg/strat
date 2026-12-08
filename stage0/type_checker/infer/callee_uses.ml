let raise_bug format = Compiler_bug.raise_bug ~stage:"Infer" format

let compute_operand_type : Core.operand -> Types.ty = function
  | Value value -> value.type_
  | Place place -> Core_walk.compute_place_type place

let instantiate signatures (interface : Interface.Lookups.t) (target : Core.operand Core.target) :
    Types.capability_set =
  match (target, Signatures.find_declaration signatures interface target) with
  | (Function _ | Trait_method _), Some { signature; substitution; _ } ->
      Types.substitute_capabilities substitution signature.uses
  | Capability_method { capability; _ }, Some { signature; _ } ->
      Types.union_capabilities
        (Types.make_capability_set [ Types.make_capability capability ])
        signature.uses
  | (Function _ | Trait_method _ | Capability_method _), None ->
      raise_bug "a callee that names no declaration"
  | Intrinsic { operation; _ }, _ -> (Intrinsic_signatures.make_signature operation).uses
  | Indirect function_value, _ -> (
      match compute_operand_type function_value with
      | Types.Function { uses; _ } -> uses
      | Types.Error _ -> Types.no_capabilities
      | other -> raise_bug "a call through a value of type `%s`" (Types.show other))

let find_result_type signatures (interface : Interface.Lookups.t)
    (target : Core.operand Core.target) : Types.ty option =
  match (target, Signatures.find_declaration signatures interface target) with
  | ( (Function _ | Trait_method _ | Capability_method _),
      Some { signature = { output = Returns output | Lends output; _ }; substitution; _ } ) ->
      Some (Types.substitute substitution output)
  | (Function _ | Trait_method _ | Capability_method _), None -> None
  | Intrinsic { operation; type_arguments }, _ ->
      let signature = Intrinsic_signatures.make_signature operation in
      let substitution = Types.make_substitution signature.generics type_arguments in
      let (Returns output | Lends output) = signature.output in
      Some (Types.substitute substitution output)
  | Indirect function_value, _ -> (
      match compute_operand_type function_value with
      | Types.Function { return_type; _ } -> Some return_type
      | _ -> None)

let find_callee_views signatures (interface : Interface.Lookups.t)
    (target : Core.operand Core.target) : Types.viewed list option =
  match (target, Signatures.find_declaration signatures interface target) with
  | (Function _ | Trait_method _ | Capability_method _), Some { signature; _ } -> signature.views
  | (Function _ | Trait_method _ | Capability_method _), None -> None
  | Intrinsic { operation; _ }, _ -> (Intrinsic_signatures.make_signature operation).views
  | Indirect function_value, _ -> (
      match compute_operand_type function_value with
      | Types.Function { views; _ } -> views
      | _ -> None)

let compute signatures (interface : Interface.Lookups.t) ~list_bounds
    (target : Core.operand Core.target) : Types.capability_set =
  Interface.Impls.normalize_capabilities interface ~list_bounds
    (instantiate signatures interface target)

let make_callee signatures interface ~list_bounds (target : Core.operand Core.target) : Core.callee
    =
  { target; uses = compute signatures interface ~list_bounds target }

let compute_lending_arguments signatures interface ~list_bounds ~callee ~arguments ~is_lending =
  if is_lending then []
  else
    match find_result_type signatures interface callee with
    | Some result_type when Interface.Impls.may_be_view interface ~list_bounds result_type ->
        let declared_views = find_callee_views signatures interface callee in
        List.filter_map Fun.id
          (List.mapi
             (fun position ({ mode; value } : Core.argument) ->
               let argument_type = compute_operand_type value in
               let may_be_view = Interface.Impls.may_be_view interface ~list_bounds argument_type in
               let lends_nothing =
                 Interface.Impls.decide_property Plain interface ~list_bounds argument_type = Holds
                 && not (Interface.Impls.holds_array interface argument_type)
               in
               match declared_views with
               | None ->
                   if mode = Read && not lends_nothing then
                     Some { Core.position; extends_value = true }
                   else if may_be_view then Some { Core.position; extends_value = false }
                   else None
               | Some allowed -> (
                   match
                     List.filter (fun (part : Types.viewed) -> part.position = position) allowed
                   with
                   | [] -> None
                   | parts ->
                       let borrows_value =
                         List.exists (fun (part : Types.viewed) -> not part.carried_only) parts
                       in
                       if borrows_value && mode = Read && not lends_nothing then
                         Some { Core.position; extends_value = true }
                       else if may_be_view then Some { Core.position; extends_value = false }
                       else None))
             arguments)
    | _ -> []

let make_call signatures interface ~list_bounds ~callee ~arguments ~is_lending : Core.call =
  {
    callee = make_callee signatures interface ~list_bounds callee;
    arguments;
    evaluation_order = List.init (List.length arguments) Fun.id;
    is_lending;
    lending_arguments =
      compute_lending_arguments signatures interface ~list_bounds ~callee ~arguments ~is_lending;
  }
