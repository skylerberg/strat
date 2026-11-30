let sequence_sort element = Encoding.sort_of (Encoding.make_sequence_type element)
let byte_sequence_sort = sequence_sort (Types.make_builtin UInt8)

let find_signature : Logic.symbol -> (Logic.sort list * Logic.sort) option = function
  | Apply sorts -> (
      match List.rev sorts with
      | output :: reversed_inputs ->
          let inputs = List.rev reversed_inputs in
          Some (Logic.Function_sort (List.length inputs) :: inputs, output)
      | [] -> None)
  | Callback_ensures sorts -> Some (sorts, Bool)
  | Equal ty ->
      let sort = Encoding.sort_of ty in
      Some ([ sort; sort ], Bool)
  | Valid ty | Hidden_invariants ty -> Some ([ Encoding.sort_of ty ], Bool)
  | Rank ty | Capacity ty | Slack ty | Potential ty -> Some ([ Encoding.sort_of ty ], Int)
  | Model (Named { arguments = Type element :: _; _ } as ty) ->
      Some ([ Encoding.sort_of ty ], sequence_sort element)
  | Model ty when Types.is_well_known String ty -> Some ([ Encoding.sort_of ty ], byte_sequence_sort)
  | Sequence_range element ->
      let sequence = sequence_sort element in
      Some ([ sequence; Int; Int ], sequence)
  | Function { callee; type_arguments = [ Type element ] } -> (
      if Path.equal callee (Well_known.make_method_path Index_at) then
        Some ([ sequence_sort element; Int ], Encoding.sort_of element)
      else if Path.equal callee (Well_known.make_method_path Sequence_length) then
        Some ([ sequence_sort element ], Int)
      else if Path.equal callee (Well_known.make_method_path Sequence_sum) then
        Some ([ sequence_sort element; Function_sort 1 ], Int)
      else
        match callee with
        | Path.Method { owner = Path.Impl { trait = { path = trait_path; _ }; _ }; name = "model" }
          when Well_known.is Model trait_path -> (
            match Types.erase_views element with
            | Types.Named { path; arguments = [ Types.Type item ] } when Well_known.is List path ->
                Some ([ Encoding.sort_of element ], sequence_sort item)
            | ty when Types.is_well_known String ty ->
                Some ([ Encoding.sort_of element ], byte_sequence_sort)
            | ty ->
                Option.map
                  (fun (item, _) -> ([ Encoding.sort_of element ], sequence_sort item))
                  (Encoding.find_array_shape ty))
        | _ -> None)
  | Compare_bytes_order -> Some ([ byte_sequence_sort; byte_sequence_sort ], Int)
  | Callback_cost { sort; _ } -> Some ([ sort ], Int)
  | Bit_count _ | Integer_log -> Some ([ Int ], Int)
  | Integer_power -> Some ([ Int; Int ], Int)
  | Potential_measure _ -> Some ([], Function_sort 1)
  | Literal { type_; _ } -> Some ([], Encoding.sort_of type_)
  | Block_bytes _ | Method_cost _ | Libc_number _ | Generic_value _ -> Some ([], Int)
  | System _ -> Some ([], Bool)
  | Model _ | Variable _ | Fresh _ | Function _ | Limited _ | Can_call _ | Function_value _
  | Constant _ | Evaluated _ | Named_term _ | Lambda _ | Lifted _ | Unspecified _ | Constructor _
  | Field _ | Unit | Range_of _ | Opaque_operation _ | Cost_most ->
      None
