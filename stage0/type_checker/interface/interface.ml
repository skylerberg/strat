module Environment = Environment
module Lookups = Lookups
module Elaborator = Elaborator
module Constants = Constants
module Definition = Definition
module Properties = Properties
module Impls = Impls
module Grants = Grants
module Check = Check

type form_origin = Written of Resolve.Names.key | Inherited of Resolve.Names.key

let find_form_origin (lookups : Lookups.t) (path : Path.t) =
  match (lookups.find_key path, path) with
  | Some key, _ -> Some (Written key, Types.no_substitution)
  | None, Method { owner = Impl _; _ } ->
      Option.bind (Impls.find_implemented_method lookups path)
        (fun (implemented : Impls.implemented_method) ->
          Option.map
            (fun key -> (Inherited key, implemented.implementation.substitution))
            (lookups.find_key implemented.declaration))
  | None, _ -> None
