let to_bits width term = Logic.Operation (Int2bv { width }, [ term ])

let expand_count_ones width bits =
  let rec sum index =
    if index >= width then Logic.int 0
    else
      let bit =
        Logic.Operation
          (Bv2nat, [ Logic.Operation (Extract { high = index; low = index }, [ bits ]) ])
      in
      if index = width - 1 then bit else Logic.add bit (sum (index + 1))
  in
  sum 0

let expand_leading_zeros width bits =
  let rec count index =
    if index < 0 then Logic.int width
    else
      let bit = Logic.Operation (Extract { high = index; low = index }, [ bits ]) in
      Logic.ite
        (Logic.equal bit (Logic.Bits (1, Z.one)))
        (Logic.int (width - 1 - index))
        (count (index - 1))
  in
  count (width - 1)

let expand_trailing_zeros width bits =
  let rec count index =
    if index >= width then Logic.int width
    else
      let bit = Logic.Operation (Extract { high = index; low = index }, [ bits ]) in
      Logic.ite (Logic.equal bit (Logic.Bits (1, Z.one))) (Logic.int index) (count (index + 1))
  in
  count 0

let expand_swap_bytes width bits =
  let byte_count = width / 8 in
  if byte_count <= 1 || width mod 8 <> 0 then bits
  else
    let bytes =
      List.init byte_count (fun index ->
          let low = index * 8 in
          Logic.Operation (Extract { high = low + 7; low }, [ bits ]))
    in
    List.fold_left
      (fun acc byte -> Logic.Operation (Concat, [ acc; byte ]))
      (List.hd bytes) (List.tl bytes)

let expand_opaque (operation : Intrinsic.scalar) ~width ~is_signed arguments =
  let of_bits bv = Logic.integer_of_bits ~is_signed ~width bv in
  match (operation, arguments) with
  | Bit_and, [ left; right ] ->
      Some (of_bits (Logic.Operation (Bvand, [ to_bits width left; to_bits width right ])))
  | Bit_or, [ left; right ] ->
      Some (of_bits (Logic.Operation (Bvor, [ to_bits width left; to_bits width right ])))
  | Bit_xor, [ left; right ] ->
      Some (of_bits (Logic.Operation (Bvxor, [ to_bits width left; to_bits width right ])))
  | Complement, [ value ] -> Some (of_bits (Logic.Operation (Bvnot, [ to_bits width value ])))
  | Shift_left, [ left; right ] ->
      Some (of_bits (Logic.Operation (Bvshl, [ to_bits width left; to_bits width right ])))
  | Shift_right, [ left; right ] ->
      let op : Logic.operator = if is_signed then Bvashr else Bvlshr in
      Some (of_bits (Logic.Operation (op, [ to_bits width left; to_bits width right ])))
  | Convert, [ value ] -> Some (of_bits (to_bits width value))
  | Rotate_left, [ left; right ] ->
      let left_bv = to_bits width left in
      let right_bv = to_bits width (Logic.Operation (Mod, [ right; Logic.int width ])) in
      let complement = Logic.Operation (Bvsub, [ to_bits width (Logic.int width); right_bv ]) in
      Some
        (of_bits
           (Logic.Operation
              ( Bvor,
                [
                  Logic.Operation (Bvshl, [ left_bv; right_bv ]);
                  Logic.Operation (Bvlshr, [ left_bv; complement ]);
                ] )))
  | Rotate_right, [ left; right ] ->
      let left_bv = to_bits width left in
      let right_bv = to_bits width (Logic.Operation (Mod, [ right; Logic.int width ])) in
      let complement = Logic.Operation (Bvsub, [ to_bits width (Logic.int width); right_bv ]) in
      Some
        (of_bits
           (Logic.Operation
              ( Bvor,
                [
                  Logic.Operation (Bvlshr, [ left_bv; right_bv ]);
                  Logic.Operation (Bvshl, [ left_bv; complement ]);
                ] )))
  | Swap_bytes, [ value ] -> Some (of_bits (expand_swap_bytes width (to_bits width value)))
  | _ -> None

let expand_term term =
  Logic.map_bottom_up
    (function
      | Logic.Apply (Opaque_operation { operation; integer = Some (width, is_signed); _ }, args) as
        original ->
          Option.value (expand_opaque operation ~width ~is_signed args) ~default:original
      | Logic.Apply (Bit_count { count; width }, [ arg ]) as original -> (
          let bits = to_bits width arg in
          match count with
          | Count_ones -> expand_count_ones width bits
          | Leading_zeros -> expand_leading_zeros width bits
          | Trailing_zeros -> expand_trailing_zeros width bits
          | _ -> original)
      | other -> other)
    term

let is_expanded_symbol = function
  | Logic.Symbol.Opaque_operation { integer = Some _; operation; _ } -> (
      match operation with
      | Bit_and | Bit_or | Bit_xor | Complement | Shift_left | Shift_right | Convert | Rotate_left
      | Rotate_right | Swap_bytes ->
          true
      | _ -> false)
  | Logic.Symbol.Bit_count _ -> true
  | _ -> false

let expand_query (query : Logic.query) : Logic.query =
  {
    declarations =
      List.filter
        (function
          | Logic.Function (symbol, _, _) -> not (is_expanded_symbol symbol)
          | Constant _ | Definition _ | Datatype _ -> true)
        query.declarations;
    facts = List.map expand_term query.facts;
    goal = expand_term query.goal;
  }
