type element_write = {
  term : Logic.term;
  bounds_checks : Vc.check list;
  frame_assumptions : Logic.term list;
  commit_assumptions : Logic.term list;
  invariant_checks : Vc.check list;
}

let pure = Vc.pure

let make_length (element : Types.ty) seq =
  Logic.Apply (Encoding.make_sequence_length_symbol element, [ seq ])

let make_at (element : Types.ty) seq index =
  Logic.Apply (Encoding.make_sequence_at_symbol element, [ seq; index ])

let make_range (element : Types.ty) seq start stop =
  Logic.Apply (Logic.Symbol.Sequence_range (Types.erase_views element), [ seq; start; stop ])

let make_sum_symbol element =
  let element = Types.erase_views element in
  Logic.Symbol.Function
    { callee = Well_known.make_method_path Sequence_sum; type_arguments = [ Types.Type element ] }

let make_each_sum (symbols : Symbols.t) element relation =
  let element = Types.erase_views element in
  let measure_var = Symbols.fresh_name symbols "measure" in
  let measure = Logic.Symbol measure_var in
  let sum_sym = make_sum_symbol element in
  let apply_sym = Logic.Symbol.Apply [ Encoding.sort_of element; Logic.Int ] in
  Logic.forall
    ( [ (measure_var, Logic.Function_sort 1) ],
      relation
        (fun sequence -> Logic.Apply (sum_sym, [ sequence; measure ]))
        (fun value -> Logic.Apply (apply_sym, [ measure; value ])) )

let make_storage_type element =
  Types.Named
    { path = Well_known.make_builtin_type_path Storage; arguments = [ Types.Type element ] }

let model_of (env : Env.t) (ty : Types.ty) term =
  let ty = Types.erase_views ty in
  match Encoding.find_sequence_type_element ty with
  | Some element -> Some (element, term)
  | None -> (
      match Encoding.find_array_shape ty with
      | Some (element, _) -> Some (element, Logic.Apply (Logic.Symbol.Model ty, [ term ]))
      | None -> (
          match Encoding.find_storage_element ty with
          | Some element -> Some (element, Logic.Apply (Logic.Symbol.Model ty, [ term ]))
          | None -> (
              let storage_or_trait_model element =
                if Option.is_some (Encoding.find_constructors env ty) then
                  let storage_ty = make_storage_type element in
                  let storage = Encoding.select_field env ty None "storage" term in
                  Some (element, Logic.Apply (Logic.Symbol.Model storage_ty, [ storage ]))
                else
                  Option.map
                    (fun (sym, _, _) -> (element, Logic.Apply (sym, [ term ])))
                    (Sequence_theory.find_model_symbol env ty
                       ~model:(Encoding.make_sequence_type element))
              in
              match ty with
              | Types.Named { path; arguments = [ Types.Type element ] }
                when Well_known.is List path ->
                  storage_or_trait_model element
              | Types.Named { path; arguments = [] } when Well_known.is String path ->
                  storage_or_trait_model (Types.make_builtin UInt8)
              | _ -> None)))

let read_element_checked (env : Env.t) ~source ~origin ~is_ghost ~make_check seq_ty seq_term
    index_term : Vc.evaluated =
  let location = Env.locate env source origin in
  match model_of env seq_ty seq_term with
  | None -> Env.raise_unsupported location (Elements_of seq_ty)
  | Some (element, model) ->
      let len = make_length element model in
      let in_bounds = Logic.(less_equal (int 0) index_term &&& less index_term len) in
      let checks = if is_ghost then [] else [ make_check location in_bounds ] in
      let elem = make_at element model index_term in
      let assumptions =
        match Encoding.make_in_range element elem with
        | Logic.Boolean true -> []
        | range -> [ range ]
      in
      Vc.make_evaluated ~assumptions ~checks ~notes:[ Register_sequence_elements element ] elem

let read_element (env : Env.t) ~source ~origin ~is_ghost seq_ty seq_term index_term : Vc.evaluated =
  read_element_checked env ~source ~origin ~is_ghost
    ~make_check:(fun location in_bounds ->
      Vc.make_check location (Out_of_bounds { at = Env.quote source origin }) in_bounds)
    seq_ty seq_term index_term

let read_storage_element (env : Env.t) ~source ~origin ~is_ghost seq_ty seq_term index_term :
    Vc.evaluated =
  read_element_checked env ~source ~origin ~is_ghost
    ~make_check:(fun location in_bounds ->
      Vc.make_check location
        (Intrinsic_requirement { at = Env.quote source origin; requirement = Element_at_index })
        in_bounds)
    seq_ty seq_term index_term

let write_element (env : Env.t) (symbols : Symbols.t) ~source ~origin seq_ty seq_term index_term
    new_value =
  let location = Env.locate env source origin in
  let seq_ty = Types.erase_views seq_ty in
  match model_of env seq_ty seq_term with
  | None -> Env.raise_unsupported location (Elements_of seq_ty)
  | Some (element, old_model) ->
      let len = make_length element old_model in
      let in_bounds = Logic.(less_equal (int 0) index_term &&& less index_term len) in
      let bounds_check =
        Vc.make_check location (Out_of_bounds { at = Env.quote source origin }) in_bounds
      in
      let updated_term = Logic.Symbol (Symbols.fresh symbols "updated" (Encoding.sort_of seq_ty)) in
      let new_model =
        match model_of env seq_ty updated_term with
        | Some (_, model) -> model
        | None -> Env.raise_bug "updated sequence has no model"
      in
      let len_new = make_length element new_model in
      let other_var = Symbols.make_variable "seq.other" in
      let other = Logic.Symbol other_var in
      let frame_assumes =
        [
          Logic.equal len_new len;
          Logic.forall
            ~trigger:[ make_at element new_model other ]
            ( [ (other_var, Logic.Int) ],
              Logic.(
                less_equal (int 0) other
                &&& less other len
                &&& not_ (equal other index_term)
                ==> equal (make_at element new_model other) (make_at element old_model other)) );
        ]
      in
      let value_assumes =
        [
          Logic.equal (make_at element new_model index_term) new_value;
          make_each_sum symbols element (fun sum measure ->
              Logic.equal
                (Logic.add (sum new_model) (measure (make_at element old_model index_term)))
                (Logic.add (sum old_model) (measure new_value)));
        ]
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
      let elem_checks =
        if Contracts.has_invariants env element then
          match Validity_theory.make_valid_term env element new_value with
          | Logic.Boolean true -> []
          | goal ->
              [
                Vc.make_check location
                  (Invariant_may_fail { type_ = element; moment = Element_changed })
                  goal;
              ]
        else []
      in
      let valid_assumption = Validity_theory.make_valid_term env seq_ty updated_term in
      {
        term = updated_term;
        bounds_checks = [ bounds_check ];
        frame_assumptions = frame_assumes @ cap_assumes;
        commit_assumptions = value_assumes @ [ valid_assumption ];
        invariant_checks = elem_checks;
      }

let read_range (env : Env.t) (symbols : Symbols.t) ~source ~origin ~is_ghost seq_ty seq_term
    start_term stop_term_opt : Vc.evaluated =
  let location = Env.locate env source origin in
  let seq_ty = Types.erase_views seq_ty in
  match model_of env seq_ty seq_term with
  | None -> Env.raise_unsupported location (Elements_of seq_ty)
  | Some (element, model) ->
      let len = make_length element model in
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
      let sliced_model = make_range element model start_term stop_term in
      if Encoding.find_sequence_type_element seq_ty <> None then
        Vc.make_evaluated ~checks sliced_model
      else
        let result_ty =
          if Types.is_well_known String seq_ty then seq_ty
          else Types.make_named (Well_known.make_path List) [ element ]
        in
        let symbol = Logic.Symbol.Range_of seq_ty in
        Symbols.declare symbols
          (Logic.Function
             (symbol, [ Encoding.sort_of seq_ty; Logic.Int; Logic.Int ], Encoding.sort_of result_ty));
        let result = Logic.Apply (symbol, [ seq_term; start_term; stop_term ]) in
        let result_valid = Validity_theory.make_valid_term env result_ty result in
        let result_model =
          match model_of env result_ty result with
          | Some (_, m) -> [ result_valid; Logic.equal m sliced_model ]
          | None -> [ result_valid ]
        in
        Vc.make_evaluated ~assumptions:result_model ~checks result

let write_range (env : Env.t) (symbols : Symbols.t) ~source ~origin seq_ty seq_term start_term
    stop_term_opt new_slice : Vc.evaluated =
  let location = Env.locate env source origin in
  let seq_ty = Types.erase_views seq_ty in
  match model_of env seq_ty seq_term with
  | None -> Env.raise_unsupported location (Elements_of seq_ty)
  | Some (element, old_model) ->
      let len = make_length element old_model in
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
        match model_of env seq_ty updated_term with
        | Some (_, model) -> model
        | None -> Env.raise_bug "updated range sequence has no model"
      in
      let slice_ty =
        if Types.is_well_known String seq_ty || Encoding.find_sequence_type_element seq_ty <> None
        then seq_ty
        else Types.make_named (Well_known.make_path List) [ element ]
      in
      let slice_model_opt = model_of env slice_ty new_slice in
      let other_var = Symbols.make_variable "range.other" in
      let other = Logic.Symbol other_var in
      let len_preserved = Logic.equal (make_length element new_model) len in
      let outside_preserved =
        Logic.forall
          ~trigger:[ make_at element new_model other ]
          ( [ (other_var, Logic.Int) ],
            Logic.(
              less_equal (int 0) other
              &&& less other len
              &&& (less other start_term ||| less_equal stop_term other)
              ==> equal (make_at element new_model other) (make_at element old_model other)) )
      in
      let inside_updated =
        match slice_model_opt with
        | Some (_, slice_model) ->
            let inside_var = Symbols.make_variable "range.inside" in
            let inside = Logic.Symbol inside_var in
            let replaced_range = make_range element old_model start_term stop_term in
            [
              Logic.equal (make_range element new_model start_term stop_term) slice_model;
              make_each_sum symbols element (fun sum _ ->
                  Logic.equal
                    (Logic.add (sum new_model) (sum replaced_range))
                    (Logic.add (sum old_model) (sum slice_model)));
              Logic.forall
                ~trigger:[ make_at element new_model inside ]
                ( [ (inside_var, Logic.Int) ],
                  Logic.(
                    less_equal start_term inside &&& less inside stop_term
                    ==> equal
                          (make_at element new_model inside)
                          (make_at element slice_model (subtract inside start_term))) );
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
      let valid_updated = Validity_theory.make_valid_term env seq_ty updated_term in
      Vc.make_evaluated
        ~assumptions:
          (valid_updated :: len_preserved :: outside_preserved :: (inside_updated @ cap_assumes))
        ~checks:[ bounds_check ] updated_term

let make_empty_sum_axiom symbols element empty =
  make_each_sum symbols element (fun sum _ -> Logic.equal (sum empty) (Logic.int 0))

let make_append_axioms symbols element before_seq after_seq appended =
  let len_before = make_length element before_seq in
  let len_after = make_length element after_seq in
  let index_var = Symbols.make_variable "seq.prefix" in
  let index = Logic.Symbol index_var in
  [
    Logic.equal len_after (Logic.add len_before (Logic.int 1));
    Logic.equal (make_at element after_seq len_before) appended;
    Logic.forall
      ~trigger:[ make_at element after_seq index ]
      ( [ (index_var, Logic.Int) ],
        Logic.(
          less_equal (int 0) index
          &&& less index len_before
          ==> equal (make_at element after_seq index) (make_at element before_seq index)) );
    make_each_sum symbols element (fun sum measure ->
        Logic.equal (sum after_seq) (Logic.add (sum before_seq) (measure appended)));
  ]

let sequence_element_facts element model element_terms =
  let len = make_length element model in
  let count = Logic.int (List.length element_terms) in
  let elem_facts =
    List.mapi
      (fun index elem -> Logic.equal (make_at element model (Logic.int index)) elem)
      element_terms
  in
  Logic.equal len count :: elem_facts

let build_array (env : Env.t) (symbols : Symbols.t) array_ty element_terms =
  let array_ty = Types.erase_views array_ty in
  let term = Logic.Symbol (Symbols.fresh symbols "array" (Encoding.sort_of array_ty)) in
  let valid = Validity_theory.make_valid_term env array_ty term in
  let extra =
    match Encoding.find_sequence_type_element array_ty with
    | Some element -> sequence_element_facts element term element_terms
    | None -> (
        match Encoding.find_array_shape array_ty with
        | Some (element, _) ->
            let direct_model = Logic.Apply (Logic.Symbol.Model array_ty, [ term ]) in
            let direct = sequence_element_facts element direct_model element_terms in
            let trait_link =
              match
                Sequence_theory.find_model_function env symbols array_ty
                  ~model:(Encoding.make_sequence_type element)
              with
              | Some model_fn -> [ Logic.equal (model_fn term) direct_model ]
              | None -> []
            in
            direct @ trait_link
        | None -> (
            match array_ty with
            | Types.Named { path; arguments = [ Types.Type element ] }
              when Well_known.is Finite_set path ->
                let elem_sort = Encoding.sort_of element in
                let set_sort = Encoding.sort_of array_ty in
                let contains_sym =
                  Logic.Symbol.Function
                    {
                      callee = Well_known.make_method_path Finite_set_contains;
                      type_arguments = [ Types.Type element ];
                    }
                in
                let size_sym =
                  Logic.Symbol.Function
                    {
                      callee = Well_known.make_method_path Finite_set_size;
                      type_arguments = [ Types.Type element ];
                    }
                in
                Symbols.declare symbols
                  (Logic.Function (contains_sym, [ set_sort; elem_sort ], Logic.Bool));
                Symbols.declare symbols (Logic.Function (size_sym, [ set_sort ], Logic.Int));
                let member_var = Symbols.make_variable "set.member" in
                let member = Logic.Symbol member_var in
                let contains x = Logic.Apply (contains_sym, [ term; x ]) in
                let only_members =
                  Logic.forall
                    ( [ (member_var, elem_sort) ],
                      Logic.( ==> ) (contains member)
                        (Logic.disjunction (List.map (Logic.equal member) element_terms)) )
                in
                let size_bound =
                  Logic.less_equal
                    (Logic.Apply (size_sym, [ term ]))
                    (Logic.int (List.length element_terms))
                in
                size_bound :: only_members :: List.map contains element_terms
            | _ -> []))
  in
  (term, valid :: extra)

let literal_bytes_limit = 256

let rec eval_literal (env : Env.t) (symbols : Symbols.t) (literal : Language.Literal.t)
    (ty : Types.ty) =
  let ty = Types.erase_views ty in
  let term = Logic.Symbol (Logic.Symbol.Literal { type_ = ty; value = literal }) in
  let valid = Validity_theory.make_valid_term env ty term in
  let element, count, elem_terms, nested_assumes =
    match (literal, ty) with
    | Language.Literal.Text text, _ ->
        let byte_count = String.length text in
        let bytes =
          if byte_count <= literal_bytes_limit then
            List.init byte_count (fun index -> Logic.int (Char.code text.[index]))
          else []
        in
        (Some (Types.make_builtin UInt8), byte_count, bytes, [])
    | Language.Literal.Elements items, Types.Named { arguments = Types.Type element :: _; _ } ->
        let evaluated = List.map (fun item -> eval_literal env symbols item element) items in
        (Some element, List.length items, List.map fst evaluated, List.concat_map snd evaluated)
    | Language.Literal.Elements _, _ -> (None, 0, [], [])
  in
  let assumes =
    match element with
    | None -> []
    | Some elem ->
        let facts_for model =
          let len_fact = Logic.equal (make_length elem model) (Logic.int count) in
          let item_facts =
            List.mapi
              (fun index elem_term -> Logic.equal (make_at elem model (Logic.int index)) elem_term)
              elem_terms
          in
          len_fact :: item_facts
        in
        let trait_model =
          Option.map
            (fun model_fn -> model_fn term)
            (Sequence_theory.find_model_function env symbols ty
               ~model:(Encoding.make_sequence_type elem))
        in
        let direct_model = Option.map snd (model_of env ty term) in
        let model_facts =
          match (direct_model, trait_model) with
          | Some direct, Some trait when direct = trait -> facts_for direct
          | Some direct, Some trait -> Logic.equal trait direct :: facts_for direct
          | Some direct, None -> facts_for direct
          | None, Some trait -> facts_for trait
          | None, None -> []
        in
        let wrapper_facts =
          match Encoding.find_constructors env ty with
          | Some [ (None, [ (field, field_type) ]) ] -> (
              let part = Encoding.select_field env ty None field term in
              match Encoding.find_storage_element field_type with
              | Some stored when Types.equal stored elem ->
                  if Option.is_some direct_model then []
                  else facts_for (Logic.Apply (Logic.Symbol.Model field_type, [ part ]))
              | Some _ -> []
              | None ->
                  let inner_term, inner_assumes = eval_literal env symbols literal field_type in
                  Logic.equal part inner_term :: inner_assumes)
          | _ -> []
        in
        nested_assumes @ model_facts @ wrapper_facts
  in
  (term, valid :: assumes)

let eval_map (env : Env.t) (symbols : Symbols.t) ~source ~origin map_ty entries : Vc.evaluated =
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
                    (Logic.not_ (Validity_theory.make_equality env symbols key_ty key earlier_key)))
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
            (List.map
               (fun (key, _, _) -> Validity_theory.make_equality env symbols key_ty k key)
               entries)
        in
        Logic.forall
          ~trigger:[ Logic.Apply (contains_sym, [ map_term; k ]) ]
          ( [ (key_var, key_sort) ],
            Logic.equal (Logic.Apply (contains_sym, [ map_term; k ])) matches )
      in
      Vc.make_evaluated
        ~assumptions:(size_fact :: contains_iff :: entry_facts)
        ~checks:dup_checks map_term
  | _ ->
      let location = Env.locate env source origin in
      Env.raise_unsupported location (Literal_of map_ty)

let eval_buffer_intrinsic (env : Env.t) (symbols : Symbols.t) ~source ~origin
    (operation : Intrinsic.buffer) type_arguments result_type operands : Vc.evaluated =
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
          pure (Logic.Apply (Logic.Symbol.Model array_ty, [ array ]))
      | _ ->
          let sym = Symbols.fresh symbols "array_model" (Encoding.sort_of result_type) in
          pure (Logic.Symbol sym))
  | Storage_length, [ storage ] -> (
      match element_from_args () with
      | Some element ->
          let storage_ty = make_storage_type element in
          let model = Logic.Apply (Logic.Symbol.Model storage_ty, [ storage ]) in
          let len = make_length element model in
          Vc.make_evaluated ~assumptions:[ Encoding.make_in_range result_type len ] len
      | None ->
          let sym = Symbols.fresh symbols "storage_length" (Encoding.sort_of result_type) in
          let term = Logic.Symbol sym in
          Vc.make_evaluated ~assumptions:[ Encoding.make_in_range result_type term ] term)
  | Storage_capacity, [ storage ] -> (
      match element_from_args () with
      | Some element ->
          let storage_ty = make_storage_type element in
          let cap = Logic.Apply (Logic.Symbol.Capacity storage_ty, [ storage ]) in
          Vc.make_evaluated ~assumptions:[ Encoding.make_in_range result_type cap ] cap
      | None ->
          let sym = Symbols.fresh symbols "storage_capacity" (Encoding.sort_of result_type) in
          let term = Logic.Symbol sym in
          Vc.make_evaluated ~assumptions:[ Encoding.make_in_range result_type term ] term)
  | Compare_bytes, [ left; right ] ->
      let byte_storage = make_storage_type (Types.make_builtin UInt8) in
      let left_model = Logic.Apply (Logic.Symbol.Model byte_storage, [ left ]) in
      let right_model = Logic.Apply (Logic.Symbol.Model byte_storage, [ right ]) in
      let term = Logic.Apply (Logic.Symbol.Compare_bytes_order, [ left_model; right_model ]) in
      Vc.make_evaluated ~assumptions:[ Encoding.make_in_range result_type term ] term
  | Storage_as, [ storage ] ->
      let built = Logic.Apply (Encoding.make_constructor_symbol result_type None, [ storage ]) in
      let checks =
        if Contracts.has_invariants env result_type then
          match Validity_theory.make_valid_term env result_type built with
          | Logic.Boolean true -> []
          | goal ->
              [
                Vc.make_check location
                  (Invariant_may_fail { type_ = result_type; moment = Built_here })
                  goal;
              ]
        else []
      in
      Vc.make_evaluated
        ~assumptions:[ Validity_theory.make_valid_term env result_type built ]
        ~checks built
  | Storage_address, [ storage ] ->
      let sym = Symbols.fresh symbols "storage_address" (Encoding.sort_of result_type) in
      let term = Logic.Symbol sym in
      let scalar_bytes element =
        match Types.find_builtin element with
        | Some (Int8 | UInt8 | Bool) -> Some 1
        | Some (Int16 | UInt16) -> Some 2
        | Some (Int32 | UInt32 | Float32 | Character) -> Some 4
        | Some (Int64 | UInt64 | Float64) -> Some 8
        | _ -> None
      in
      let address_facts =
        match
          Option.bind (element_from_args ()) (fun elem ->
              Option.map (fun b -> (elem, b)) (scalar_bytes elem))
        with
        | Some (element, bytes) ->
            let storage_ty = make_storage_type element in
            let len =
              make_length element (Logic.Apply (Logic.Symbol.Model storage_ty, [ storage ]))
            in
            [
              Logic.(
                less_equal (add term (multiply (int bytes) len)) (Integer (Z.shift_left Z.one 64))
                &&& (greater len (int 0) ==> greater_equal term (int 1)));
            ]
        | None -> []
      in
      Vc.make_evaluated
        ~assumptions:(Validity_theory.make_valid_term env result_type term :: address_facts)
        term
  | _ ->
      Env.raise_unsupported location
        (Intrinsic_at_parameter { operation = Buffer operation; parameter = result_type })

let eval_runtime_intrinsic (env : Env.t) (symbols : Symbols.t) ~source:_ ~origin:_
    (operation : Intrinsic.runtime) result_type _operands : Vc.evaluated =
  match operation with
  | System_is_os _ | System_is_architecture _ -> pure (Logic.Symbol (Logic.Symbol.System operation))
  | Libc_number number -> pure (Logic.Symbol (Logic.Symbol.Libc_number number))
  | _ ->
      let sym = Symbols.fresh symbols "runtime" (Encoding.sort_of result_type) in
      let term = Logic.Symbol sym in
      Vc.make_evaluated ~assumptions:[ Validity_theory.make_valid_term env result_type term ] term
