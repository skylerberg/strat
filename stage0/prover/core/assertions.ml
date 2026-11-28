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

let assert_bit_vector (frame : State.frame) ~named ~origin ~(read : State.frame -> Logic.term) =
  let isolated_query = Query.create () in
  let isolated =
    {
      (Facts.make_empty_frame frame.environment isolated_query frame.source) with
      substitution = frame.substitution;
      makes_obligations = false;
      is_ghost = true;
    }
  in
  let isolated =
    List.fold_left
      (fun (inside : State.frame) (local, ty) ->
        let ty = Encoding.substitute_type inside ty in
        let symbol = Facts.declare_fresh inside "asserted" (Encoding.sort_of ty) in
        Facts.assume inside (Encoding.make_in_range ty symbol);
        match local with
        | Core.Self ->
            { inside with self = Some symbol; old_self = Some symbol; self_type = Some ty }
        | _ ->
            let bound = Facts.bind inside (Core_local local) ty symbol in
            { bound with old_locals = bound.locals })
      isolated named
  in
  let term = read isolated in
  let obligation =
    Obligations.make_obligation
      { isolated with makes_obligations = true }
      (Facts.locate frame origin)
      (Bit_vector_assertion_may_fail { clause = Facts.quote frame.source origin })
      term
  in
  Conditions.merge_undecided ~from:isolated_query ~into:frame.query;
  List.iter (Query.add_hole frame.query) (Query.list_holes isolated_query);
  let cited = if not (Facts.is_home frame) then Some (frame.source.key, origin) else None in
  Query.add_obligation frame.query
    { obligation with query = add_bitwise_definitions obligation.query; cited }

let check_assertion (frame : State.frame) ~origin ~bit_vector term =
  (match bit_vector with
  | Some (named, read) when not (is_test frame.environment) ->
      assert_bit_vector frame ~named ~origin ~read
  | _ -> ());
  if is_test frame.environment || bit_vector <> None then Facts.assume frame term
  else
    Obligations.oblige frame (Facts.locate frame origin)
      (Assertion_may_fail { clause = Facts.quote frame.source origin })
      term
