type evaluated = { term : Logic.term; assumptions : Logic.term list; checks : Vc.check list }

type element_write = {
  term : Logic.term;
  bounds_checks : Vc.check list;
  update_assumptions : Logic.term list;
  invariant_checks : Vc.check list;
  invariant_assumptions : Logic.term list;
  valid_assumption : Logic.term;
}

let pure term = { term; assumptions = []; checks = [] }

let make_length theory (element : Types.ty) seq =
  let element = Types.erase_views element in
  Theory.ensure_sequence_axioms theory element;
  Logic.Apply
    ( Logic.Symbol.Function
        {
          callee = Well_known.make_method_path Sequence_length;
          type_arguments = [ Types.Type element ];
        },
      [ seq ] )

let make_at theory (element : Types.ty) seq index =
  let element = Types.erase_views element in
  Theory.ensure_sequence_axioms theory element;
  Logic.Apply
    ( Logic.Symbol.Function
        { callee = Well_known.make_method_path Index_at; type_arguments = [ Types.Type element ] },
      [ seq; index ] )

let make_range theory (element : Types.ty) seq start stop =
  let element = Types.erase_views element in
  Theory.ensure_sequence_axioms theory element;
  Logic.Apply (Logic.Symbol.Sequence_range element, [ seq; start; stop ])

let make_storage_type element =
  Types.Named
    { path = Well_known.make_builtin_type_path Storage; arguments = [ Types.Type element ] }

let model_of theory (ty : Types.ty) term =
  let env = Theory.env theory in
  let ty = Types.erase_views ty in
  match Encoding.find_sequence_type_element ty with
  | Some element ->
      Theory.ensure_sequence_axioms theory element;
      Some (element, term)
  | None -> (
      match Encoding.find_array_shape ty with
      | Some (element, _) ->
          Theory.ensure_model_axioms theory ty;
          Some (element, Logic.Apply (Logic.Symbol.Model ty, [ term ]))
      | None -> (
          match Encoding.find_storage_element ty with
          | Some element ->
              Theory.ensure_model_axioms theory ty;
              Some (element, Logic.Apply (Logic.Symbol.Model ty, [ term ]))
          | None -> (
              match ty with
              | Types.Named { path; arguments = [ Types.Type element ] }
                when Well_known.is List path ->
                  let storage_ty = make_storage_type element in
                  Theory.ensure_model_axioms theory storage_ty;
                  let storage = Encoding.select_field ~from:path env ty None "storage" term in
                  Some (element, Logic.Apply (Logic.Symbol.Model storage_ty, [ storage ]))
              | Types.Named { path; arguments = [] } when Well_known.is String path ->
                  let element = Types.make_builtin UInt8 in
                  let storage_ty = make_storage_type element in
                  Theory.ensure_model_axioms theory storage_ty;
                  let storage = Encoding.select_field ~from:path env ty None "storage" term in
                  Some (element, Logic.Apply (Logic.Symbol.Model storage_ty, [ storage ]))
              | _ -> None)))

let read_element theory ~source ~origin ~is_ghost seq_ty seq_term index_term =
  let env = Theory.env theory in
  let location = Env.locate env source origin in
  match model_of theory seq_ty seq_term with
  | None -> Env.raise_unsupported location (Elements_of seq_ty)
  | Some (element, model) ->
      let len = make_length theory element model in
      let in_bounds = Logic.(less_equal (int 0) index_term &&& less index_term len) in
      let checks =
        if is_ghost then []
        else [ Vc.make_check location (Out_of_bounds { at = Env.quote source origin }) in_bounds ]
      in
      let term = make_at theory element model index_term in
      { term; assumptions = []; checks }

let update_sequence_axioms theory element old_seq new_seq index new_value =
  let len_old = make_length theory element old_seq in
  let len_new = make_length theory element new_seq in
  let other_var = Symbols.make_variable "seq.other" in
  let other = Logic.Symbol other_var in
  [
    Logic.equal len_new len_old;
    Logic.equal (make_at theory element new_seq index) new_value;
    Logic.forall
      ~trigger:[ make_at theory element new_seq other ]
      ( [ (other_var, Logic.Int) ],
        Logic.(
          less_equal (int 0) other
          &&& less other len_old
          &&& not_ (equal other index)
          ==> equal (make_at theory element new_seq other) (make_at theory element old_seq other))
      );
  ]

let write_element theory ~source ~origin seq_ty seq_term index_term new_value =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  let location = Env.locate env source origin in
  let seq_ty = Types.erase_views seq_ty in
  match model_of theory seq_ty seq_term with
  | None -> Env.raise_unsupported location (Elements_of seq_ty)
  | Some (element, old_model) ->
      let len = make_length theory element old_model in
      let in_bounds = Logic.(less_equal (int 0) index_term &&& less index_term len) in
      let bounds_check =
        Vc.make_check location (Out_of_bounds { at = Env.quote source origin }) in_bounds
      in
      let updated_term = Logic.Symbol (Symbols.fresh symbols "updated" (Encoding.sort_of seq_ty)) in
      let new_model =
        match model_of theory seq_ty updated_term with
        | Some (_, model) -> model
        | None -> Env.raise_bug "updated sequence has no model"
      in
      let update_assumes =
        update_sequence_axioms theory element old_model new_model index_term new_value
      in
      let cap_assumes =
        match Encoding.find_storage_element seq_ty with
        | Some _ ->
            [
              Logic.equal
                (Logic.Apply (Logic.Symbol.Capacity seq_ty, [ updated_term ]))
                (Logic.Apply (Logic.Symbol.Capacity seq_ty, [ seq_term ]));
            ]
        | None ->
            [
              Logic.equal
                (Logic.Apply (Logic.Symbol.Slack seq_ty, [ updated_term ]))
                (Logic.Apply (Logic.Symbol.Slack seq_ty, [ seq_term ]));
            ]
      in
      let elem_checks, elem_assumes =
        if Theory.has_invariants theory element then
          let goal, assumes = Theory.make_validity_with_assumptions theory element new_value in
          match goal with
          | Logic.Boolean true -> ([], assumes)
          | goal ->
              ( [
                  Vc.make_check location
                    (Invariant_may_fail { type_ = element; moment = Element_changed })
                    goal;
                ],
                assumes )
        else ([], [])
      in
      let valid_assumption = Theory.make_validity theory seq_ty updated_term in
      {
        term = updated_term;
        bounds_checks = [ bounds_check ];
        update_assumptions = update_assumes @ cap_assumes;
        invariant_checks = elem_checks;
        invariant_assumptions = elem_assumes;
        valid_assumption;
      }

let read_range theory ~source ~origin ~is_ghost seq_ty seq_term start_term stop_term_opt =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  let location = Env.locate env source origin in
  let seq_ty = Types.erase_views seq_ty in
  match model_of theory seq_ty seq_term with
  | None -> Env.raise_unsupported location (Elements_of seq_ty)
  | Some (element, model) ->
      let len = make_length theory element model in
      let stop_term = Option.value stop_term_opt ~default:len in
      let in_bounds =
        Logic.(
          less_equal (int 0) start_term
          &&& less_equal start_term stop_term &&& less_equal stop_term len)
      in
      let checks =
        if is_ghost then []
        else [ Vc.make_check location (Out_of_bounds { at = Env.quote source origin }) in_bounds ]
      in
      let sliced_model = make_range theory element model start_term stop_term in
      if Encoding.find_sequence_type_element seq_ty <> None then
        { term = sliced_model; assumptions = []; checks }
      else
        let result_ty =
          if Types.is_well_known String seq_ty then seq_ty
          else Types.make_named (Well_known.make_path List) [ element ]
        in
        let result = Logic.Symbol (Symbols.fresh symbols "slice" (Encoding.sort_of result_ty)) in
        let result_valid = Theory.make_validity theory result_ty result in
        let result_model =
          match model_of theory result_ty result with
          | Some (_, m) -> [ result_valid; Logic.equal m sliced_model ]
          | None -> [ result_valid ]
        in
        { term = result; assumptions = result_model; checks }

let write_range theory ~source ~origin seq_ty seq_term start_term stop_term_opt new_slice =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  let location = Env.locate env source origin in
  let seq_ty = Types.erase_views seq_ty in
  match model_of theory seq_ty seq_term with
  | None -> Env.raise_unsupported location (Elements_of seq_ty)
  | Some (element, old_model) ->
      let len = make_length theory element old_model in
      let stop_term = Option.value stop_term_opt ~default:len in
      let in_bounds =
        Logic.(
          less_equal (int 0) start_term
          &&& less_equal start_term stop_term &&& less_equal stop_term len)
      in
      let bounds_check =
        Vc.make_check location (Out_of_bounds { at = Env.quote source origin }) in_bounds
      in
      let updated_term =
        Logic.Symbol (Symbols.fresh symbols "updated_range" (Encoding.sort_of seq_ty))
      in
      let new_model =
        match model_of theory seq_ty updated_term with
        | Some (_, model) -> model
        | None -> Env.raise_bug "updated range sequence has no model"
      in
      let slice_ty =
        if Types.is_well_known String seq_ty || Encoding.find_sequence_type_element seq_ty <> None
        then seq_ty
        else Types.make_named (Well_known.make_path List) [ element ]
      in
      let slice_model_opt = model_of theory slice_ty new_slice in
      let other_var = Symbols.make_variable "range.other" in
      let other = Logic.Symbol other_var in
      let len_preserved = Logic.equal (make_length theory element new_model) len in
      let outside_preserved =
        Logic.forall
          ~trigger:[ make_at theory element new_model other ]
          ( [ (other_var, Logic.Int) ],
            Logic.(
              less_equal (int 0) other
              &&& less other len
              &&& (less other start_term ||| less_equal stop_term other)
              ==> equal
                    (make_at theory element new_model other)
                    (make_at theory element old_model other)) )
      in
      let inside_updated =
        match slice_model_opt with
        | Some (_, slice_model) ->
            let inside_var = Symbols.make_variable "range.inside" in
            let inside = Logic.Symbol inside_var in
            [
              Logic.equal (make_range theory element new_model start_term stop_term) slice_model;
              Logic.forall
                ~trigger:[ make_at theory element new_model inside ]
                ( [ (inside_var, Logic.Int) ],
                  Logic.(
                    less_equal start_term inside &&& less inside stop_term
                    ==> equal
                          (make_at theory element new_model inside)
                          (make_at theory element slice_model (subtract inside start_term))) );
            ]
        | None -> []
      in
      let cap_assumes =
        match Encoding.find_storage_element seq_ty with
        | Some _ ->
            [
              Logic.equal
                (Logic.Apply (Logic.Symbol.Capacity seq_ty, [ updated_term ]))
                (Logic.Apply (Logic.Symbol.Capacity seq_ty, [ seq_term ]));
            ]
        | None ->
            [
              Logic.equal
                (Logic.Apply (Logic.Symbol.Slack seq_ty, [ updated_term ]))
                (Logic.Apply (Logic.Symbol.Slack seq_ty, [ seq_term ]));
            ]
      in
      let valid_updated = Theory.make_validity theory seq_ty updated_term in
      {
        term = updated_term;
        assumptions =
          valid_updated :: len_preserved :: outside_preserved :: (inside_updated @ cap_assumes);
        checks = [ bounds_check ];
      }

let make_sum_symbol element =
  let element = Types.erase_views element in
  Logic.Symbol.Function
    { callee = Well_known.make_method_path Sequence_sum; type_arguments = [ Types.Type element ] }

let make_each_sum theory element relation =
  let element = Types.erase_views element in
  let measure_var = Symbols.fresh_name (Theory.symbols theory) "measure" in
  let measure = Logic.Symbol measure_var in
  let sum_sym = make_sum_symbol element in
  let apply_sym = Logic.Symbol.Apply [ Encoding.sort_of element; Logic.Int ] in
  Logic.forall
    ( [ (measure_var, Logic.Function_sort 1) ],
      relation
        (fun sequence -> Logic.Apply (sum_sym, [ sequence; measure ]))
        (fun value -> Logic.Apply (apply_sym, [ measure; value ])) )

let make_empty_sum_axiom theory element empty =
  make_each_sum theory element (fun sum _ -> Logic.equal (sum empty) (Logic.int 0))

let make_append_axioms theory element before_seq after_seq appended =
  let len_before = make_length theory element before_seq in
  let len_after = make_length theory element after_seq in
  let index_var = Symbols.make_variable "seq.prefix" in
  let index = Logic.Symbol index_var in
  [
    Logic.equal len_after (Logic.add len_before (Logic.int 1));
    Logic.equal (make_at theory element after_seq len_before) appended;
    Logic.forall
      ~trigger:[ make_at theory element after_seq index ]
      ( [ (index_var, Logic.Int) ],
        Logic.(
          less_equal (int 0) index
          &&& less index len_before
          ==> equal
                (make_at theory element after_seq index)
                (make_at theory element before_seq index)) );
    make_each_sum theory element (fun sum measure ->
        Logic.equal (sum after_seq) (Logic.add (sum before_seq) (measure appended)));
  ]

let build_array theory array_ty element_terms =
  let array_ty = Types.erase_views array_ty in
  let symbols = Theory.symbols theory in
  let term = Logic.Symbol (Symbols.fresh symbols "array" (Encoding.sort_of array_ty)) in
  match Encoding.find_array_shape array_ty with
  | Some (element, _) ->
      Theory.ensure_model_axioms theory array_ty;
      let model = Logic.Apply (Logic.Symbol.Model array_ty, [ term ]) in
      let len = make_length theory element model in
      let count = Logic.int (List.length element_terms) in
      let elem_facts =
        List.mapi
          (fun index elem -> Logic.equal (make_at theory element model (Logic.int index)) elem)
          element_terms
      in
      (term, Logic.equal len count :: elem_facts)
  | None -> (term, [])

let rec eval_literal theory (literal : Language.Literal.t) (ty : Types.ty) =
  let ty = Types.erase_views ty in
  let term = Logic.Symbol (Logic.Symbol.Literal { type_ = ty; value = literal }) in
  let valid = Theory.make_validity theory ty term in
  let assumes =
    match literal with
    | Language.Literal.Text text -> (
        let byte_ty = Types.make_builtin UInt8 in
        let model_opt =
          match model_of theory ty term with
          | Some pair -> Some pair
          | None -> (
              match
                Theory.find_model_function theory ty ~model:(Encoding.make_sequence_type byte_ty)
              with
              | Some model_fn -> Some (byte_ty, model_fn term)
              | None -> None)
        in
        match model_opt with
        | Some (element, model) ->
            let byte_count = String.length text in
            let len_fact = Logic.equal (make_length theory element model) (Logic.int byte_count) in
            let byte_facts =
              if byte_count <= 64 then
                List.init byte_count (fun index ->
                    Logic.equal
                      (make_at theory element model (Logic.int index))
                      (Logic.int (Char.code text.[index])))
              else []
            in
            len_fact :: byte_facts
        | None -> [])
    | Language.Literal.Elements items -> (
        match model_of theory ty term with
        | Some (element, model) ->
            let len_fact =
              Logic.equal (make_length theory element model) (Logic.int (List.length items))
            in
            let item_facts =
              List.concat
                (List.mapi
                   (fun index item ->
                     let elem_term, elem_assumes = eval_literal theory item element in
                     Logic.equal (make_at theory element model (Logic.int index)) elem_term
                     :: elem_assumes)
                   items)
            in
            len_fact :: item_facts
        | None -> [])
  in
  (term, valid :: assumes)

let eval_map theory ~source ~origin map_ty entries =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  let map_ty = Types.erase_views map_ty in
  match map_ty with
  | Types.Named { arguments = [ Types.Type key_ty; Types.Type value_ty ]; _ } ->
      let key_sort = Encoding.sort_of key_ty in
      let value_sort = Encoding.sort_of value_ty in
      let map_sort = Encoding.sort_of map_ty in
      let size_sym =
        Logic.Symbol.Function
          {
            callee = Well_known.make_method_path Finite_map_size;
            type_arguments = [ Types.Type key_ty; Types.Type value_ty ];
          }
      in
      let contains_sym =
        Logic.Symbol.Function
          {
            callee = Well_known.make_method_path Finite_map_contains_key;
            type_arguments = [ Types.Type key_ty; Types.Type value_ty ];
          }
      in
      let get_sym =
        Logic.Symbol.Function
          {
            callee = Well_known.make_method_path Finite_map_get;
            type_arguments = [ Types.Type key_ty; Types.Type value_ty ];
          }
      in
      Symbols.declare symbols (Logic.Function (size_sym, [ map_sort ], Logic.Int));
      Symbols.declare symbols (Logic.Function (contains_sym, [ map_sort; key_sort ], Logic.Bool));
      Symbols.declare symbols (Logic.Function (get_sym, [ map_sort; key_sort ], value_sort));
      let map_term = Logic.Symbol (Symbols.fresh symbols "map" map_sort) in
      let rec build_dup_checks acc = function
        | [] -> List.rev acc
        | (key, _, key_origin) :: rest ->
            let checks =
              List.map
                (fun (earlier_key, _, _) ->
                  Vc.make_check
                    (Env.locate env source key_origin)
                    (Duplicate_key { key = Some (Env.quote source key_origin) })
                    (Logic.not_ (Theory.make_equality theory key_ty key earlier_key)))
                rest
            in
            build_dup_checks (checks @ acc) rest
      in
      let dup_checks = build_dup_checks [] entries in
      let size_fact =
        Logic.equal (Logic.Apply (size_sym, [ map_term ])) (Logic.int (List.length entries))
      in
      let entry_facts =
        List.concat_map
          (fun (key, value, _) ->
            [
              Logic.Apply (contains_sym, [ map_term; key ]);
              Logic.equal (Logic.Apply (get_sym, [ map_term; key ])) value;
            ])
          entries
      in
      let key_var = Symbols.make_variable "map.key" in
      let k = Logic.Symbol key_var in
      let contains_iff =
        let matches =
          Logic.disjunction
            (List.map (fun (key, _, _) -> Theory.make_equality theory key_ty k key) entries)
        in
        Logic.forall
          ~trigger:[ Logic.Apply (contains_sym, [ map_term; k ]) ]
          ( [ (key_var, key_sort) ],
            Logic.equal (Logic.Apply (contains_sym, [ map_term; k ])) matches )
      in
      {
        term = map_term;
        assumptions = size_fact :: contains_iff :: entry_facts;
        checks = dup_checks;
      }
  | _ ->
      let location = Env.locate env source origin in
      Env.raise_unsupported location (Literal_of map_ty)

let eval_buffer_intrinsic theory ~source ~origin (operation : Intrinsic.buffer) type_arguments
    result_type operands =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  let location = Env.locate env source origin in
  let element_from_args () =
    match List.filter_map (function Types.Type ty -> Some ty | _ -> None) type_arguments with
    | element :: _ -> Some element
    | [] -> None
  in
  match (operation, operands) with
  | Storage_model, [ storage ] -> (
      match Encoding.find_sequence_type_element result_type with
      | Some element ->
          let storage_ty = make_storage_type element in
          Theory.ensure_model_axioms theory storage_ty;
          pure (Logic.Apply (Logic.Symbol.Model storage_ty, [ storage ]))
      | None ->
          let sym = Symbols.fresh symbols "storage_model" (Encoding.sort_of result_type) in
          pure (Logic.Symbol sym))
  | Array_model, [ array ] -> (
      match (element_from_args (), type_arguments) with
      | Some element, [ Types.Type _; Types.Value count ] ->
          let array_ty =
            Types.Named
              {
                path = Well_known.make_builtin_type_path Array;
                arguments = [ Types.Type element; Types.Value count ];
              }
          in
          Theory.ensure_model_axioms theory array_ty;
          pure (Logic.Apply (Logic.Symbol.Model array_ty, [ array ]))
      | _ ->
          let sym = Symbols.fresh symbols "array_model" (Encoding.sort_of result_type) in
          pure (Logic.Symbol sym))
  | Storage_length, [ storage ] -> (
      match element_from_args () with
      | Some element ->
          let storage_ty = make_storage_type element in
          Theory.ensure_model_axioms theory storage_ty;
          let model = Logic.Apply (Logic.Symbol.Model storage_ty, [ storage ]) in
          let len = make_length theory element model in
          { term = len; assumptions = [ Encoding.make_in_range result_type len ]; checks = [] }
      | None ->
          let sym = Symbols.fresh symbols "storage_length" (Encoding.sort_of result_type) in
          let term = Logic.Symbol sym in
          { term; assumptions = [ Encoding.make_in_range result_type term ]; checks = [] })
  | Storage_capacity, [ storage ] -> (
      match element_from_args () with
      | Some element ->
          let storage_ty = make_storage_type element in
          Theory.ensure_model_axioms theory storage_ty;
          let cap = Logic.Apply (Logic.Symbol.Capacity storage_ty, [ storage ]) in
          { term = cap; assumptions = [ Encoding.make_in_range result_type cap ]; checks = [] }
      | None ->
          let sym = Symbols.fresh symbols "storage_capacity" (Encoding.sort_of result_type) in
          let term = Logic.Symbol sym in
          { term; assumptions = [ Encoding.make_in_range result_type term ]; checks = [] })
  | Compare_bytes, [ left; right ] ->
      let byte_storage = make_storage_type (Types.make_builtin UInt8) in
      Theory.ensure_model_axioms theory byte_storage;
      let left_model = Logic.Apply (Logic.Symbol.Model byte_storage, [ left ]) in
      let right_model = Logic.Apply (Logic.Symbol.Model byte_storage, [ right ]) in
      let term = Logic.Apply (Logic.Symbol.Compare_bytes_order, [ left_model; right_model ]) in
      { term; assumptions = [ Encoding.make_in_range result_type term ]; checks = [] }
  | (Storage_as | Storage_address), _ ->
      let sym = Symbols.fresh symbols "buffer_op" (Encoding.sort_of result_type) in
      let term = Logic.Symbol sym in
      { term; assumptions = [ Theory.make_validity theory result_type term ]; checks = [] }
  | _ ->
      Env.raise_unsupported location
        (Intrinsic_at_parameter { operation = Buffer operation; parameter = result_type })

let eval_runtime_intrinsic theory ~source:_ ~origin:_ (operation : Intrinsic.runtime) result_type
    _operands =
  let symbols = Theory.symbols theory in
  match operation with
  | System_is_os _ | System_is_architecture _ -> pure (Logic.Symbol (Logic.Symbol.System operation))
  | Libc_number number -> pure (Logic.Symbol (Logic.Symbol.Libc_number number))
  | Holds_invariant -> pure (Logic.Boolean true)
  | _ ->
      let sym = Symbols.fresh symbols "runtime" (Encoding.sort_of result_type) in
      let term = Logic.Symbol sym in
      { term; assumptions = [ Theory.make_validity theory result_type term ]; checks = [] }
