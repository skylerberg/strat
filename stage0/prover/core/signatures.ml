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
      Some ([ Encoding.sort_of ty ], Encoding.sort_of (Encoding.make_sequence_type element))
  | Model ty when Types.is_well_known String ty ->
      Some
        ( [ Encoding.sort_of ty ],
          Encoding.sort_of (Encoding.make_sequence_type (Types.make_builtin UInt8)) )
  | Sequence_range element ->
      let sequence = Encoding.sort_of (Encoding.make_sequence_type element) in
      Some ([ sequence; Int; Int ], sequence)
  | Function { callee; type_arguments = [ Type element ] }
    when Path.equal callee (Well_known.make_method_path Index_at) ->
      Some
        ([ Encoding.sort_of (Encoding.make_sequence_type element); Int ], Encoding.sort_of element)
  | Function { callee; type_arguments = [ Type element ] }
    when Path.equal callee (Well_known.make_method_path Sequence_length) ->
      Some ([ Encoding.sort_of (Encoding.make_sequence_type element) ], Int)
  | Function { callee; type_arguments = [ Type element ] }
    when Path.equal callee (Well_known.make_method_path Sequence_sum) ->
      Some ([ Encoding.sort_of (Encoding.make_sequence_type element); Function_sort 1 ], Int)
  | Function
      {
        callee =
          Path.Method { owner = Path.Impl { trait = { path = trait_path; _ }; _ }; name = "model" };
        type_arguments = [ Type self_ty ];
      }
    when Well_known.is Model trait_path -> (
      match Types.erase_views self_ty with
      | Types.Named { path; arguments = [ Types.Type element ] } when Well_known.is List path ->
          Some ([ Encoding.sort_of self_ty ], Encoding.sort_of (Encoding.make_sequence_type element))
      | ty when Types.is_well_known String ty ->
          Some
            ( [ Encoding.sort_of self_ty ],
              Encoding.sort_of (Encoding.make_sequence_type (Types.make_builtin UInt8)) )
      | ty -> (
          match Encoding.find_array_shape ty with
          | Some (element, _) ->
              Some
                ( [ Encoding.sort_of self_ty ],
                  Encoding.sort_of (Encoding.make_sequence_type element) )
          | None -> None))
  | Compare_bytes_order ->
      let bytes = Encoding.sort_of (Encoding.make_sequence_type (Types.make_builtin UInt8)) in
      Some ([ bytes; bytes ], Int)
  | Callback_cost { sort; _ } -> Some ([ sort ], Int)
  | Bit_count _ | Integer_log -> Some ([ Int ], Int)
  | Integer_power -> Some ([ Int; Int ], Int)
  | Potential_measure _ -> Some ([], Function_sort 1)
  | Literal { type_; _ } -> Some ([], Encoding.sort_of type_)
  | Block_bytes _ | Method_cost _ | Libc_number _ | Generic_value _ -> Some ([], Int)
  | System _ -> Some ([], Bool)
  | Model _ | Variable _ | Function _ | Limited _ | Can_call _ | Function_value _ | Constant _
  | Evaluated _ | Named_term _ | Lambda _ | Lifted _ | Unspecified _ | Constructor _ | Field _
  | Unit | Range_of _ | Opaque_operation _ | Cost_most ->
      None

let list_axioms : Logic.symbol -> Logic.term list = function
  | Rank ty as symbol ->
      let each = Logic.Symbol.Variable { label = "ranked.value"; numbers = [] } in
      [
        Logic.forall
          ( [ (each, Encoding.sort_of ty) ],
            Logic.less_equal (Logic.int 0) (Logic.Apply (symbol, [ Logic.Symbol each ])) );
      ]
  | Generic_value _ as symbol ->
      [ Encoding.make_in_range (Types.make_builtin UInt64) (Logic.Symbol symbol) ]
  | Libc_number number as symbol ->
      [
        Encoding.make_in_range
          (Types.make_builtin (Intrinsic.convert_libc_scalar (Libc.classify_number number)))
          (Logic.Symbol symbol);
      ]
  | System runtime as symbol ->
      let alternatives : Intrinsic.runtime list =
        match runtime with
        | System_is_os _ -> List.map (fun os -> Intrinsic.System_is_os os) Libc.oses
        | System_is_architecture _ ->
            List.map
              (fun architecture -> Intrinsic.System_is_architecture architecture)
              Libc.architectures
        | _ -> []
      in
      List.filter_map
        (fun other ->
          if other = runtime then None
          else Some Logic.(not_ (Symbol symbol &&& Symbol (Logic.Symbol.System other))))
        alternatives
  | Integer_power as symbol ->
      let base = Logic.Symbol.Variable { label = "power.base"; numbers = [] }
      and first = Logic.Symbol.Variable { label = "power.first"; numbers = [] }
      and second = Logic.Symbol.Variable { label = "power.second"; numbers = [] } in
      let b = Logic.Symbol base and a = Logic.Symbol first and c = Logic.Symbol second in
      let pow x = Logic.Apply (symbol, [ b; x ]) in
      [
        Logic.forall
          ~trigger:[ pow a; pow c ]
          ( [ (base, Int); (first, Int); (second, Int) ],
            Logic.(
              greater_equal b (int 1)
              &&& less_equal (int 0) a
              &&& less_equal a c
              ==> less_equal (pow a) (pow c)
              &&& (greater_equal b (int 2)
                  &&& less_equal (int 0) a
                  &&& less a c
                  ==> less (pow a) (pow c))) );
      ]
  | Block_bytes _ as symbol -> [ Logic.less_equal (Logic.int 1) (Logic.Symbol symbol) ]
  | Compare_bytes_order as symbol ->
      let bytes = Encoding.sort_of (Encoding.make_sequence_type (Types.make_builtin UInt8)) in
      let variable label = Logic.Symbol.Variable { label; numbers = [] } in
      let first = variable "bytes.first"
      and second = variable "bytes.second"
      and third = variable "bytes.third" in
      let order left right = Logic.Apply (symbol, [ Logic.Symbol left; Logic.Symbol right ]) in
      let over names body = Logic.forall (List.map (fun name -> (name, bytes)) names, body) in
      [
        over [ first; second; third ]
          Logic.(
            less (order first second) (int 0)
            &&& less (order second third) (int 0)
            ==> less (order first third) (int 0));
        over [ first ] (Logic.equal (order first first) (Logic.int 0));
        over [ first; second ]
          Logic.(
            less_equal (int (-1)) (order first second)
            &&& less_equal (order first second) (int 1)
            &&& (equal (order first second) (int 0) ==> equal (Symbol first) (Symbol second))
            &&& equal (order second first) (negate (order first second)));
      ]
  | _ -> []
