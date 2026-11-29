type evaluated = { term : Logic.term; assumptions : Logic.term list; checks : Vc.check list }

let pure term = { term; assumptions = []; checks = [] }
let is_nan value = Logic.Operation (Fp_is_nan, [ value ])

let allows_panic (theory : Theory.t) =
  List.exists
    (function
      | Types.Built_in Language.Builtin_capability.Panic
      | Types.Capability_unless { capability = Built_in Panic; _ }
      | Types.Capability_unless_values (Built_in Panic) ->
          true
      | _ -> false)
    (Types.list_capabilities (Theory.env theory).available)

let panic_check ?(is_spec = false) ?(fixes = []) theory location obligation goal =
  if (not is_spec) && allows_panic theory then []
  else [ Vc.make_check ~fixes ~is_panic_gated:(not is_spec) location obligation goal ]

let make_float_of_integer (exponent, significand) rounding_mode integer =
  Logic.Operation
    ( To_fp { exponent; significand; rounding_mode = Some rounding_mode },
      [ Logic.Operation (To_real, [ integer ]) ] )

let make_float_literal (exponent, significand) value =
  let bits =
    if exponent = 8 then Z.extract (Z.of_int32 (Int32.bits_of_float value)) 0 32
    else Z.extract (Z.of_int64 (Int64.bits_of_float value)) 0 64
  in
  let fraction = significand - 1 in
  Logic.Operation
    ( Fp,
      [
        Logic.Bits (1, Z.extract bits (exponent + fraction) 1);
        Logic.Bits (exponent, Z.extract bits fraction exponent);
        Logic.Bits (fraction, Z.extract bits 0 fraction);
      ] )

let make_float_equal left right =
  Logic.(Operation (Fp_eq, [ left; right ]) ||| (is_nan left &&& is_nan right))

let make_float_less left right =
  Logic.(not_ (is_nan left) &&& is_nan right ||| Operation (Fp_lt, [ left; right ]))

let compare_terms ty (compared : Language.Comparison.t) left right =
  if Encoding.find_float_format ty <> None then
    match compared with
    | Equal -> make_float_equal left right
    | Not_equal -> Logic.not_ (make_float_equal left right)
    | Less -> make_float_less left right
    | Less_equal -> Logic.( ||| ) (make_float_less left right) (make_float_equal left right)
    | Greater -> make_float_less right left
    | Greater_equal -> Logic.( ||| ) (make_float_less right left) (make_float_equal left right)
  else
    match compared with
    | Equal -> Logic.equal left right
    | Not_equal -> Logic.not_ (Logic.equal left right)
    | Less -> Logic.less left right
    | Less_equal -> Logic.less_equal left right
    | Greater -> Logic.greater left right
    | Greater_equal -> Logic.greater_equal left right

let convert_from_integer ?(is_spec = false) theory ~source ~origin ty term =
  let location = Env.locate (Theory.env theory) source origin in
  let checks =
    panic_check ~is_spec
      ~fixes:(Fixes.make_range_fix theory ~source ty term)
      theory location
      (Out_of_range { at = Env.quote source origin; type_ = ty })
      (Encoding.make_in_range ty term)
  in
  { term; assumptions = [ Encoding.make_in_range ty term ]; checks }

let find_width (ty : Types.ty) = Option.map fst (Types.find_integer_bits ty)

let declare_opaque theory ty operation arguments =
  let sorts = List.map (fun _ -> Logic.Int) arguments in
  let integer =
    Option.map
      (fun bits ->
        (bits, match Encoding.find_bounds ty with Some (low, _) -> Z.sign low < 0 | None -> false))
      (find_width ty)
  in
  let symbol = Logic.Symbol.Opaque_operation { operation; type_ = ty; integer } in
  Symbols.declare (Theory.symbols theory) (Logic.Function (symbol, sorts, Encoding.sort_of ty));
  let term = Logic.Apply (symbol, arguments) in
  { term; assumptions = [ Encoding.make_in_range ty term ]; checks = [] }

let eval_arithmetic ~is_spec theory ~source ~origin ty (operation : Intrinsic.scalar) left right =
  let location = Env.locate (Theory.env theory) source origin in
  let exact, is_division =
    match operation with
    | Add -> (Logic.add left right, false)
    | Subtract -> (Logic.subtract left right, false)
    | Multiply -> (Logic.multiply left right, false)
    | Divide -> (Logic.truncated_divide left right, true)
    | Remainder -> (Logic.truncated_remainder left right, true)
    | _ -> Env.raise_bug "`%s` is not arithmetic" (Intrinsic.show_operation (Scalar operation))
  in
  let zero_checks =
    if is_division then
      let fixes =
        match Fixes.find_parameter_code theory ~source right with
        | Some divisor ->
            Fixes.add_requires theory
              [ Clause (Fixes.make_comparison divisor Not_equal (Integer Z.zero)) ]
        | None -> []
      in
      panic_check ~is_spec ~fixes theory location
        (Divisor_may_be_zero { at = Env.quote source origin })
        (Logic.not_ (Logic.equal right (Logic.int 0)))
    else []
  in
  let bound_checks =
    match Encoding.find_bounds ty with
    | Some (low, _) when is_division ->
        if Z.sign low < 0 then
          panic_check ~is_spec
            ~fixes:(Fixes.make_division_overflow_fix theory ~source ty left right)
            theory location
            (Division_overflow { at = Env.quote source origin; type_ = ty })
            (Logic.not_ Logic.(equal left (Integer low) &&& equal right (int (-1))))
        else []
    | Some (low, high) ->
        let unsigned = Z.sign low = 0 && not (Types.is_builtin Character ty) in
        let goal =
          match operation with
          | (Add | Multiply) when unsigned -> Logic.less_equal exact (Integer high)
          | Subtract when unsigned -> Logic.less_equal (Integer low) exact
          | _ -> Encoding.make_in_range ty exact
        in
        panic_check ~is_spec
          ~fixes:(Fixes.make_overflow_fix theory ~source ty operation left right exact)
          theory location
          (Overflow { at = Env.quote source origin; type_ = ty })
          goal
    | None -> []
  in
  let assumptions =
    if Encoding.find_bounds ty <> None then [ Encoding.make_in_range ty exact ] else []
  in
  { term = exact; assumptions; checks = zero_checks @ bound_checks }

let make_float_fits source target value =
  match (Encoding.find_float_format source, Encoding.find_bounds target) with
  | Some format, Some (low, high) ->
      let cut = Logic.Operation (Fp_round_to_integral Toward_zero, [ value ]) in
      Logic.(
        Operation (Fp_leq, [ make_float_of_integer format Toward_positive (Integer low); cut ])
        &&& Operation (Fp_leq, [ cut; make_float_of_integer format Toward_negative (Integer high) ]))
  | _ ->
      Env.raise_bug "a float check from `%s` to `%s` needs a float source and a bounded target"
        (Types.show source) (Types.show target)

let compute_exactly (operation : Intrinsic.scalar) left right =
  match operation with
  | Wrapping_add | Add_overflows -> Logic.add left right
  | Wrapping_subtract | Subtract_overflows -> Logic.subtract left right
  | Wrapping_multiply | Multiply_overflows -> Logic.multiply left right
  | _ ->
      Env.raise_bug "`%s` has no exact integer result" (Intrinsic.show_operation (Scalar operation))

let eval_shift ~is_spec theory ~source ~origin ~amount_origin (operation : Intrinsic.scalar) ty left
    right =
  let env = Theory.env theory in
  let location = Env.locate env source origin in
  let checks =
    match find_width ty with
    | Some bits ->
        let at_amount, amount, is_operand =
          match amount_origin with
          | Some amount -> (Env.locate env source amount, Env.quote source amount, true)
          | None -> (location, Env.quote source origin, false)
        in
        let fixes =
          match Fixes.find_parameter_code theory ~source right with
          | Some amount_code ->
              Fixes.add_requires theory
                [ Clause (Fixes.make_comparison amount_code Less (Integer (Z.of_int bits))) ]
          | None -> []
        in
        panic_check ~is_spec ~fixes theory at_amount
          (Shift_amount { amount; is_operand; bits })
          Logic.(less right (int bits))
    | None -> Env.raise_unsupported location (Shift_of ty)
  in
  let opaque = declare_opaque theory ty operation [ left; right ] in
  let extra =
    match (Encoding.find_bounds ty, find_width ty) with
    | Some (low, high), Some bits when Z.equal low Z.zero ->
        let scale = Theory.make_power theory (Logic.int 2) right in
        [
          Logic.(
            less_equal (int 0) right
            &&& less right (int bits)
            ==> (less_equal (int 1) scale
                &&& less_equal scale (Integer (Z.shift_left Z.one (bits - 1)))));
          (match operation with
          | Shift_left ->
              Logic.(
                less_equal (multiply left scale) (Integer high)
                ==> equal opaque.term (multiply left scale))
          | _ -> Logic.equal opaque.term (Logic.truncated_divide left scale));
        ]
    | _ -> []
  in
  { term = opaque.term; assumptions = opaque.assumptions @ extra; checks }

let eval_bitwise theory (operation : Intrinsic.scalar) ty left right =
  let opaque = declare_opaque theory ty operation [ left; right ] in
  let term = opaque.term in
  let extra =
    match Encoding.find_bounds ty with
    | Some (low, _) when Z.sign low < 0 && operation = Bit_and ->
        let masked_by operand =
          Logic.(
            less_equal (int 0) operand ==> (less_equal (int 0) term &&& less_equal term operand))
        in
        [ Logic.(masked_by left &&& masked_by right) ]
    | Some (low, _) when Z.equal low Z.zero -> (
        let at_most bound = Logic.less_equal term bound in
        match operation with
        | Bit_and -> [ Logic.(at_most left &&& at_most right) ]
        | _ ->
            let sum = Logic.add left right in
            let lower =
              if operation = Bit_or then [ Logic.(less_equal left term &&& less_equal right term) ]
              else []
            in
            let exponent_var = Symbols.make_variable "exponent" in
            let exponent = Logic.Symbol exponent_var in
            let below value =
              Logic.less value (Logic.Apply (Logic.Symbol.Integer_power, [ Logic.int 2; exponent ]))
            in
            lower
            @ [
                at_most sum;
                Logic.forall
                  ( [ (exponent_var, Logic.Int) ],
                    Logic.(
                      less_equal (int 0) exponent &&& below left &&& below right ==> below term) );
              ])
    | _ -> []
  in
  { term; assumptions = opaque.assumptions @ extra; checks = [] }

let eval_bit_count theory (operation : Intrinsic.scalar) ty value ~fallback =
  let low, _ = Option.get (Encoding.find_bounds ty) in
  match find_width ty with
  | Some bits ->
      let count counted value =
        Logic.Apply (Logic.Symbol.Bit_count { count = counted; width = bits }, [ value ])
      in
      let term = count operation value in
      let range = Logic.(less_equal (int 0) term &&& less_equal term (int bits)) in
      let extra =
        if Z.equal low Z.zero then
          let leading = count Leading_zeros value
          and trailing = count Trailing_zeros value
          and ones = count Count_ones value in
          let power exponent = Theory.make_power theory (Logic.int 2) exponent in
          let width = Logic.int bits in
          let nonzero = Logic.not_ (Logic.equal value (Logic.int 0)) in
          let below_highest = Logic.subtract width leading in
          Logic.
            [
              less_equal (int 0) leading
              &&& less_equal leading width
              &&& less_equal (int 0) trailing
              &&& less_equal trailing width
              &&& less_equal (int 0) ones
              &&& less_equal ones width;
              nonzero
              ==> (less_equal (power (subtract (int (bits - 1)) leading)) value
                  &&& less value (power below_highest));
              equal (equal ones (int 0)) (equal value (int 0));
              nonzero ==> less_equal ones below_highest;
              nonzero
              &&& equal (add value (int 1)) (power below_highest)
              ==> equal ones below_highest;
              nonzero ==> less_equal (add trailing leading) (int (bits - 1));
              equal value (int 0) ==> (equal trailing width &&& equal leading width);
            ]
        else []
      in
      { term; assumptions = range :: extra; checks = [] }
  | None -> pure (fallback ())

let eval_conversion ~is_spec theory ~source ~origin (operation : Intrinsic.scalar) types operands
    ~fallback =
  let location = Env.locate (Theory.env theory) source origin in
  match (operation, types) with
  | Convert, [ source_ty; target ]
    when Encoding.find_float_format source_ty <> None && Types.is_builtin Character target ->
      Env.raise_bug "a conversion from `%s` to `Character`, which the language does not have"
        (Types.show source_ty)
  | Convert, [ source_ty; target ]
    when Encoding.find_float_format source_ty <> None && Encoding.find_bounds target <> None -> (
      match operands with
      | [ value ] -> (
          let checks =
            panic_check ~is_spec theory location
              (Float_conversion { at = Env.quote source origin; target })
              (make_float_fits source_ty target value)
          in
          match (find_width target, Encoding.find_bounds target) with
          | Some width, Some (low, _) ->
              let is_signed = Z.lt low Z.zero in
              let term =
                Logic.integer_of_bits ~is_signed ~width
                  (Logic.Operation
                     ( (if is_signed then Fp_to_sbv { width; rounding_mode = Toward_zero }
                        else Fp_to_ubv { width; rounding_mode = Toward_zero }),
                       [ value ] ))
              in
              { term; assumptions = [ Encoding.make_in_range target term ]; checks }
          | _ -> { term = fallback (); assumptions = []; checks })
      | _ -> pure (fallback ()))
  | Convert, [ source_ty; target ]
    when Encoding.find_bounds source_ty <> None && Encoding.find_float_format target <> None -> (
      match (operands, Encoding.find_float_format target) with
      | [ value ], Some format -> pure (make_float_of_integer format Nearest_ties_to_even value)
      | _ -> pure (fallback ()))
  | Convert, [ source_ty; target ]
    when Encoding.find_float_format source_ty <> None && Encoding.find_float_format target <> None
    -> (
      match (operands, Encoding.find_float_format target) with
      | [ value ], Some (exponent, significand) ->
          pure
            (Logic.Operation
               ( To_fp { exponent; significand; rounding_mode = Some Nearest_ties_to_even },
                 [ value ] ))
      | _ -> pure (fallback ()))
  | Convert, [ _; target ] when Types.is_builtin Character target -> (
      match operands with
      | [ value ] ->
          let checks =
            panic_check ~is_spec theory location
              (Not_a_scalar_value { at = Env.quote source origin })
              (Encoding.make_in_range target value)
          in
          { term = value; assumptions = [ Encoding.make_in_range target value ]; checks }
      | _ -> pure (fallback ()))
  | _ -> pure (fallback ())

let eval_float_or_bit ~is_spec theory ~source ~origin (operation : Intrinsic.scalar) types operands
    ~fallback =
  match (operation, types) with
  | (Ieee_equal | Ieee_less), ty :: _ when Encoding.find_float_format ty <> None -> (
      match operands with
      | [ left; right ] ->
          pure
            (Logic.Operation ((if operation = Ieee_equal then Fp_eq else Fp_lt), [ left; right ]))
      | _ -> pure (fallback ()))
  | (Square_root | Floor | Ceiling | Truncate | Round_to_even), ty :: _
    when Encoding.find_float_format ty <> None -> (
      match operands with
      | [ value ] ->
          pure
            (match operation with
            | Square_root -> Logic.Operation (Fp_sqrt Nearest_ties_to_even, [ value ])
            | Floor -> Logic.Operation (Fp_round_to_integral Toward_negative, [ value ])
            | Ceiling -> Logic.Operation (Fp_round_to_integral Toward_positive, [ value ])
            | Truncate -> Logic.Operation (Fp_round_to_integral Toward_zero, [ value ])
            | _ -> Logic.Operation (Fp_round_to_integral Nearest_ties_to_even, [ value ]))
      | _ -> pure (fallback ()))
  | Fused_multiply_add, ty :: _ when Encoding.find_float_format ty <> None -> (
      match operands with
      | [ value; multiplier; addend ] ->
          pure (Logic.Operation (Fp_fma Nearest_ties_to_even, [ value; multiplier; addend ]))
      | _ -> pure (fallback ()))
  | Is_nan, ty :: _ when Encoding.find_float_format ty <> None -> (
      match operands with [ value ] -> pure (is_nan value) | _ -> pure (fallback ()))
  | From_bits, [ bits; target ] when Encoding.find_bounds bits <> None -> (
      match (operands, Encoding.find_float_format target, find_width bits) with
      | [ value ], Some (exponent, significand), Some width ->
          pure
            (Logic.Operation
               ( To_fp { exponent; significand; rounding_mode = None },
                 [ Logic.Operation (Int2bv { width }, [ value ]) ] ))
      | _ -> pure (fallback ()))
  | To_bits, [ source_ty; bits ] when Encoding.find_bounds bits <> None -> (
      match (operands, Encoding.find_float_format source_ty, find_width bits) with
      | [ value ], Some (exponent, significand), Some width ->
          let symbol =
            Logic.Symbol.Opaque_operation
              { operation = To_bits; type_ = bits; integer = Some (width, false) }
          in
          Symbols.declare (Theory.symbols theory)
            (Logic.Function (symbol, [ Encoding.sort_of source_ty ], Encoding.sort_of bits));
          let term = Logic.Apply (symbol, [ value ]) in
          {
            term;
            assumptions =
              [
                Encoding.make_in_range bits term;
                Logic.(
                  not_ (is_nan value)
                  ==> equal
                        (Operation
                           ( To_fp { exponent; significand; rounding_mode = None },
                             [ Operation (Int2bv { width }, [ term ]) ] ))
                        value);
              ];
            checks = [];
          }
      | _ -> pure (fallback ()))
  | Multiply_high, ty :: _ when Encoding.find_bounds ty <> None -> (
      match (operands, find_width ty) with
      | [ left; right ], Some bits ->
          pure
            (Logic.Operation
               (Div, [ Logic.multiply left right; Logic.Integer (Z.shift_left Z.one bits) ]))
      | _ -> pure (fallback ()))
  | (Rotate_left | Rotate_right | Swap_bytes), ty :: _ when Encoding.find_bounds ty <> None ->
      declare_opaque theory ty operation operands
  | _ -> eval_conversion ~is_spec theory ~source ~origin operation types operands ~fallback

let eval_primitive ?(is_spec = false) theory ~source ~origin (operation : Intrinsic.scalar) types
    operands ~arguments ~fallback =
  let location = Env.locate (Theory.env theory) source origin in
  (match List.find_opt (function Types.Parameter _ | Projection _ -> true | _ -> false) types with
  | Some parameter ->
      Env.raise_unsupported location
        (Intrinsic_at_parameter { operation = Scalar operation; parameter })
  | None -> ());
  let find_argument index = Option.join (List.nth_opt arguments index) in
  let is_float =
    match types with ty :: _ -> Encoding.find_float_format ty <> None | [] -> false
  in
  match (operation, types, operands) with
  | Add, _ :: _, [ left; right ] when is_float ->
      pure (Logic.Operation (Fp_add Nearest_ties_to_even, [ left; right ]))
  | Subtract, _ :: _, [ left; right ] when is_float ->
      pure (Logic.Operation (Fp_sub Nearest_ties_to_even, [ left; right ]))
  | Multiply, _ :: _, [ left; right ] when is_float ->
      pure (Logic.Operation (Fp_mul Nearest_ties_to_even, [ left; right ]))
  | Divide, _ :: _, [ left; right ] when is_float ->
      pure (Logic.Operation (Fp_div Nearest_ties_to_even, [ left; right ]))
  | Negate, _ :: _, [ value ] when is_float -> pure (Logic.Operation (Fp_neg, [ value ]))
  | (Add | Subtract | Multiply | Divide | Remainder), ty :: _, [ left; right ] when not is_float ->
      eval_arithmetic ~is_spec theory ~source ~origin ty operation left right
  | Negate, ty :: _, [ inner ] when not is_float ->
      let negated = Logic.negate inner in
      if Encoding.find_bounds ty <> None then
        let checks =
          panic_check ~is_spec
            ~fixes:(Fixes.make_negation_fix theory ~source ty inner)
            theory location
            (Overflow { at = Env.quote source origin; type_ = ty })
            (Encoding.make_in_range ty negated)
        in
        { term = negated; assumptions = [ Encoding.make_in_range ty negated ]; checks }
      else if ty <> Types.Integer then Env.raise_unsupported location (Negation_of ty)
      else pure negated
  | Complement, ty :: _, [ inner ] -> declare_opaque theory ty Complement [ inner ]
  | (Shift_left | Shift_right), ty :: _, [ left; right ] ->
      eval_shift ~is_spec theory ~source ~origin ~amount_origin:(find_argument 1) operation ty left
        right
  | (Bit_and | Bit_or | Bit_xor), ty :: _, [ left; right ] ->
      eval_bitwise theory operation ty left right
  | (Wrapping_add | Wrapping_subtract | Wrapping_multiply), ty :: _, [ left; right ]
    when Encoding.find_bounds ty <> None ->
      let low, high = Option.get (Encoding.find_bounds ty) in
      let modulus = Z.succ (Z.sub high low) in
      pure
        (Logic.add (Logic.Integer low)
           (Logic.Operation
              ( Mod,
                [
                  Logic.subtract (compute_exactly operation left right) (Logic.Integer low);
                  Logic.Integer modulus;
                ] )))
  | (Add_overflows | Subtract_overflows | Multiply_overflows), ty :: _, [ left; right ]
    when Encoding.find_bounds ty <> None ->
      pure (Logic.not_ (Encoding.make_in_range ty (compute_exactly operation left right)))
  | Equal, _ :: _, [ left; right ] when is_float -> pure (make_float_equal left right)
  | Less, _ :: _, [ left; right ] when is_float -> pure (make_float_less left right)
  | Equal, ty :: _, [ left; right ] when Encoding.find_bounds ty <> None ->
      pure (Logic.equal left right)
  | Less, ty :: _, [ left; right ] when Encoding.find_bounds ty <> None ->
      pure (Logic.less left right)
  | Fits, [ source_ty; target ], [ value ]
    when Encoding.find_bounds source_ty <> None && Encoding.find_bounds target <> None ->
      pure (Encoding.make_in_range target value)
  | Fits, [ source_ty; target ], [ value ]
    when Encoding.find_float_format source_ty <> None && Encoding.find_bounds target <> None ->
      pure (make_float_fits source_ty target value)
  | Convert, [ source_ty; target ], [ value ]
    when Encoding.find_bounds source_ty <> None
         && Encoding.find_bounds target <> None
         && not (Types.is_builtin Character target) ->
      let opaque = declare_opaque theory target Convert [ value ] in
      {
        term = Logic.ite (Encoding.make_in_range target value) value opaque.term;
        assumptions = opaque.assumptions;
        checks = [];
      }
  | (Leading_zeros | Trailing_zeros | Count_ones), ty :: _, [ value ]
    when Encoding.find_bounds ty <> None ->
      eval_bit_count theory operation ty value ~fallback
  | _ -> eval_float_or_bit ~is_spec theory ~source ~origin operation types operands ~fallback
