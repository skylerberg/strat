let is_test (environment : State.environment) =
  match environment.current with Path.Test _ -> true | _ -> false

let bitwise_operations : Intrinsic.scalar list =
  [
    Bit_and;
    Bit_or;
    Bit_xor;
    Complement;
    Shift_left;
    Shift_right;
    Rotate_left;
    Rotate_right;
    Swap_bytes;
  ]

let find_bitwise_operation : Logic.symbol -> _ = function
  | Opaque_operation { operation; integer = Some (bits, signed); _ }
    when List.mem operation bitwise_operations ->
      Some (operation, bits, signed)
  | _ -> None

let add_bitwise_definitions (query : Logic.query) =
  let bitwise_terms = ref [] in
  let collect =
    Logic.iter_subterms (fun ~bound -> function
      | Logic.Apply (name, _) as term
        when find_bitwise_operation name <> None && not (List.mem_assoc term !bitwise_terms) ->
          let named = List.filter (fun (symbol, _) -> Logic.mentions [ symbol ] term) bound in
          bitwise_terms := (term, named) :: !bitwise_terms
      | _ -> ())
  in
  List.iter collect (query.goal :: query.facts);
  let find_definition term =
    match term with
    | Logic.Apply (name, arguments) -> (
        match (find_bitwise_operation name, arguments) with
        | Some (operation, bits, signed), first :: rest ->
            let convert_to_bits value = Logic.Operation (Int2bv { width = bits }, [ value ]) in
            let operand_bits = convert_to_bits first in
            let result =
              match (operation, rest) with
              | Intrinsic.Complement, _ -> Some (Logic.Operation (Bvnot, [ operand_bits ]))
              | Bit_and, [ second_operand ] ->
                  Some (Logic.Operation (Bvand, [ operand_bits; convert_to_bits second_operand ]))
              | Bit_or, [ second_operand ] ->
                  Some (Logic.Operation (Bvor, [ operand_bits; convert_to_bits second_operand ]))
              | Bit_xor, [ second_operand ] ->
                  Some (Logic.Operation (Bvxor, [ operand_bits; convert_to_bits second_operand ]))
              | Shift_left, [ second_operand ] ->
                  Some (Logic.Operation (Bvshl, [ operand_bits; convert_to_bits second_operand ]))
              | Shift_right, [ second_operand ] ->
                  Some
                    (Logic.Operation
                       ( (if signed then Bvashr else Bvlshr),
                         [ operand_bits; convert_to_bits second_operand ] ))
              | (Rotate_left | Rotate_right), [ second_operand ] ->
                  let by =
                    convert_to_bits (Logic.Operation (Mod, [ second_operand; Logic.int bits ]))
                  in
                  let rest = Logic.Operation (Bvsub, [ convert_to_bits (Logic.int bits); by ]) in
                  let towards, back =
                    if operation = Rotate_left then (Logic.Bvshl, Logic.Bvlshr)
                    else (Logic.Bvlshr, Logic.Bvshl)
                  in
                  Some
                    (Logic.Operation
                       ( Bvor,
                         [
                           Logic.Operation (towards, [ operand_bits; by ]);
                           Logic.Operation (back, [ operand_bits; rest ]);
                         ] ))
              | Swap_bytes, _ ->
                  let extract_byte index =
                    Logic.Operation
                      (Extract { high = (8 * index) + 7; low = 8 * index }, [ operand_bits ])
                  in
                  let bytes = List.init (bits / 8) extract_byte in
                  Some
                    (List.fold_left
                       (fun swapped next -> Logic.Operation (Concat, [ swapped; next ]))
                       (List.hd bytes) (List.tl bytes))
              | _ -> None
            in
            Option.map
              (fun result ->
                Logic.equal term (Logic.integer_of_bits ~is_signed:signed ~width:bits result))
              result
        | _ -> None)
    | _ -> None
  in
  let find_defined (term, named) =
    Option.map
      (fun definition -> if named = [] then definition else Logic.forall (named, definition))
      (find_definition term)
  in
  { query with facts = query.facts @ List.filter_map find_defined (List.rev !bitwise_terms) }

let make_assertion_obligation (symbolic_state : State.symbolic_state) ~origin ~check ~written :
    Catalog.Prover.obligation =
  match check with
  | Some check -> Generated_check_may_fail { check; moment = None }
  | None -> written (Facts.quote symbolic_state.source origin)

let assert_bit_vector ?check (symbolic_state : State.symbolic_state) ~named ~origin
    ~(read : State.symbolic_state -> Logic.term) =
  let cited =
    if not (Facts.is_home symbolic_state) then Some (symbolic_state.source.key, origin) else None
  in
  Obligations.oblige_isolated ?cited ~transform:add_bitwise_definitions symbolic_state
    (Facts.locate symbolic_state origin)
    (make_assertion_obligation symbolic_state ~origin ~check ~written:(fun clause ->
         Bit_vector_assertion_may_fail { clause }))
    ~read:(fun isolated ->
      let isolated =
        List.fold_left
          (fun (inside : State.symbolic_state) (local, ty) ->
            let ty = Encoding.substitute_type inside ty in
            let symbol = Facts.declare_fresh inside "asserted" (Encoding.sort_of ty) in
            Facts.assume inside (Encoding.make_in_range ty symbol);
            State.snapshot_entry (State.bind inside (Core_local local) ty symbol))
          isolated named
      in
      (isolated, read isolated))

let check_assertion ?check (symbolic_state : State.symbolic_state) ~origin ~bit_vector term =
  let is_checked_by_running = is_test symbolic_state.environment && Option.is_none check in
  (match bit_vector with
  | Some (named, read) when not is_checked_by_running ->
      assert_bit_vector ?check symbolic_state ~named ~origin ~read
  | _ -> ());
  if is_checked_by_running || bit_vector <> None then Facts.assume symbolic_state term
  else
    let symbolic_state =
      if Obligations.is_in_law_proof symbolic_state then State.with_obligations symbolic_state
      else symbolic_state
    in
    Obligations.oblige symbolic_state
      (Facts.locate symbolic_state origin)
      (make_assertion_obligation symbolic_state ~origin ~check ~written:(fun clause ->
           Assertion_may_fail { clause }))
      term
