module Path_table = Hashtbl.Make (Path)

type t = Types.signature option Path_table.t

let create () : t = Path_table.create 16

let read (signatures : t) (interface : Interface.Lookups.t) path =
  match Path_table.find_opt signatures path with
  | Some signature -> signature
  | None ->
      let signature = Interface.Impls.read_signature interface path in
      Path_table.replace signatures path signature;
      signature

let read_of_method signatures interface ~owner ~name =
  let path = Path.Method { owner; name } in
  match read signatures interface path with
  | Some signature -> signature
  | None ->
      Compiler_bug.raise_bug ~stage:"Infer" "the method `%s` has no signature" (Path.show path)

type declaration = {
  definition : Path.t;
  signature : Types.signature;
  substitution : Types.substitution;
}

let find_declaration signatures (interface : Interface.Lookups.t) (target : _ Shared_types.target) :
    declaration option =
  let raise_bug format = Compiler_bug.raise_bug ~stage:"Infer" format in
  match target with
  | Function { path; instantiation } -> (
      let signature =
        match Intrinsic.find_operation path with
        | Some operation -> Some (Intrinsic_signatures.make_signature operation)
        | None -> read signatures interface path
      in
      match signature with
      | Some signature ->
          Some
            {
              definition = path;
              signature;
              substitution = Types.make_signature_substitution signature instantiation;
            }
      | None -> raise_bug "the callee `%s` has no signature" (Path.show path))
  | Trait_method { trait; name; self_type; instantiation; _ } -> (
      match Interface.Definition.find_trait_interface interface trait.trait with
      | Some trait_interface ->
          let signature = read_of_method signatures interface ~owner:trait.trait ~name in
          Some
            {
              definition = Path.Method { owner = trait.trait; name };
              signature;
              substitution =
                Types.combine_substitutions
                  (Types.make_trait_substitution trait_interface.trait_generics ~self:self_type
                     trait)
                  (Types.make_signature_substitution signature instantiation);
            }
      | None -> raise_bug "`%s` has no trait interface" (Path.show trait.trait))
  | Capability_method { capability; name } ->
      Some
        {
          definition = Method { owner = capability; name };
          signature = read_of_method signatures interface ~owner:capability ~name;
          substitution = Types.no_substitution;
        }
  | Intrinsic _ | Indirect _ -> None
