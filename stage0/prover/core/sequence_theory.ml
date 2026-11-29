let axioms_for_sequence (env : Env.t) ~include_ranges (element : Types.ty) : Logic.term list =
  let element = Types.erase_views element in
  let seq_ty = Encoding.make_sequence_type element in
  let seq_sort = Encoding.sort_of seq_ty in
  let seq_var = Symbols.make_variable "seq.value" in
  let seq = Logic.Symbol seq_var in
  let idx_var = Symbols.make_variable "seq.index" in
  let idx = Logic.Symbol idx_var in
  let start_var = Symbols.make_variable "seq.start" in
  let start = Logic.Symbol start_var in
  let stop_var = Symbols.make_variable "seq.stop" in
  let stop = Logic.Symbol stop_var in
  let len_sym = Encoding.make_sequence_length_symbol element in
  let at_sym = Encoding.make_sequence_at_symbol element in
  let range_sym = Logic.Symbol.Sequence_range element in
  let len s = Logic.Apply (len_sym, [ s ]) in
  let at s i = Logic.Apply (at_sym, [ s; i ]) in
  let range s a b = Logic.Apply (range_sym, [ s; a; b ]) in
  let elem_valid_axioms =
    if Contracts.has_invariants env element then
      match Validity_theory.make_valid_term env element (at seq idx) with
      | Logic.Boolean true -> []
      | elem_valid ->
          [
            Logic.forall
              ~trigger:[ at seq idx ]
              ( [ (seq_var, seq_sort); (idx_var, Logic.Int) ],
                Logic.(less_equal (int 0) idx &&& less idx (len seq) ==> elem_valid) );
          ]
    else if not include_ranges then []
    else
      match Encoding.make_in_range element (at seq idx) with
      | Logic.Boolean true -> []
      | range ->
          [
            Logic.forall
              ~trigger:[ at seq idx ]
              ([ (seq_var, seq_sort); (idx_var, Logic.Int) ], range);
          ]
  in
  let sliced = range seq start stop in
  let valid_slice =
    Logic.(less_equal (int 0) start &&& less_equal start stop &&& less_equal stop (len seq))
  in
  [
    Logic.forall
      ~trigger:[ len seq ]
      ([ (seq_var, seq_sort) ], Logic.less_equal (Logic.int 0) (len seq));
  ]
  @ elem_valid_axioms
  @ [
      Logic.forall ~trigger:[ sliced ]
        ( [ (seq_var, seq_sort); (start_var, Logic.Int); (stop_var, Logic.Int) ],
          Logic.(valid_slice ==> equal (len sliced) (subtract stop start)) );
      Logic.forall ~trigger:[ sliced ]
        ( [ (seq_var, seq_sort); (start_var, Logic.Int); (stop_var, Logic.Int) ],
          Logic.(equal start (int 0) &&& equal stop (len seq) ==> equal sliced seq) );
      Logic.forall
        ~trigger:[ at sliced idx ]
        ( [
            (seq_var, seq_sort); (start_var, Logic.Int); (stop_var, Logic.Int); (idx_var, Logic.Int);
          ],
          Logic.(
            valid_slice
            &&& less_equal (int 0) idx
            &&& less idx (subtract stop start)
            ==> equal (at sliced idx) (at seq (add start idx))) );
      Logic.forall
        ~trigger:[ sliced; at seq idx ]
        ( [
            (seq_var, seq_sort); (start_var, Logic.Int); (stop_var, Logic.Int); (idx_var, Logic.Int);
          ],
          Logic.(
            valid_slice &&& less_equal start idx &&& less idx stop
            ==> equal (at seq idx) (at sliced (subtract idx start))) );
    ]

let axioms_for_element_field (env : Env.t) (type_ : Types.ty) ~variant ~field : Logic.term list =
  let elem = Types.erase_views type_ in
  match Encoding.find_field_type env elem variant field with
  | Some field_ty -> (
      let seq_var = Symbols.make_variable "seq.value" in
      let idx_var = Symbols.make_variable "seq.index" in
      let seq_sort = Encoding.sort_of (Encoding.make_sequence_type elem) in
      let at_term =
        Logic.Apply
          (Encoding.make_sequence_at_symbol elem, [ Logic.Symbol seq_var; Logic.Symbol idx_var ])
      in
      let proj = Encoding.select_field env elem variant field at_term in
      match Encoding.make_in_range field_ty proj with
      | Logic.Boolean true -> []
      | range ->
          let body =
            match variant with
            | None -> range
            | Some _ ->
                Logic.(Is (Encoding.make_constructor_symbol elem variant, at_term) ==> range)
          in
          [ Logic.forall ~trigger:[ proj ] ([ (seq_var, seq_sort); (idx_var, Logic.Int) ], body) ])
  | None -> []

let make_length_in_range value =
  Logic.(less_equal (int 0) value &&& Encoding.make_in_range (Types.make_builtin Int64) value)

let axioms_for_model (env : Env.t) (ty : Types.ty) : Types.ty option * Logic.term list =
  let _ = env in
  let ty = Types.erase_views ty in
  let value_var = Symbols.make_variable "model.value" in
  let value = Logic.Symbol value_var in
  let sort = Encoding.sort_of ty in
  let model = Logic.Apply (Logic.Symbol.Model ty, [ value ]) in
  match Encoding.find_array_shape ty with
  | Some (element, count_opt) ->
      let len = Logic.Apply (Encoding.make_sequence_length_symbol element, [ model ]) in
      let range_axiom =
        Logic.forall ~trigger:[ model ] ([ (value_var, sort) ], make_length_in_range len)
      in
      let axioms =
        match count_opt with
        | Some count ->
            [
              Logic.forall ~trigger:[ model ] ([ (value_var, sort) ], Logic.equal len count);
              range_axiom;
            ]
        | None -> [ range_axiom ]
      in
      (Some element, axioms)
  | None -> (
      match Encoding.find_storage_element ty with
      | Some element ->
          let len = Logic.Apply (Encoding.make_sequence_length_symbol element, [ model ]) in
          let cap = Logic.Apply (Logic.Symbol.Capacity ty, [ value ]) in
          ( Some element,
            [
              Logic.forall ~trigger:[ model ]
                ( [ (value_var, sort) ],
                  Logic.(
                    make_length_in_range len &&& less_equal len cap &&& make_length_in_range cap) );
              Logic.forall ~trigger:[ cap ]
                ([ (value_var, sort) ], Logic.(make_length_in_range cap &&& less_equal len cap));
            ] )
      | None ->
          if Types.is_well_known String ty then (Some (Types.make_builtin UInt8), []) else (None, [])
      )

let make_extensionality (symbols : Symbols.t) (element : Types.ty) left right =
  let len_sym = Encoding.make_sequence_length_symbol element in
  let at_sym = Encoding.make_sequence_at_symbol element in
  let witness = Logic.Symbol (Symbols.fresh symbols "seq.diff" Logic.Int) in
  let len_left = Logic.Apply (len_sym, [ left ]) in
  let len_right = Logic.Apply (len_sym, [ right ]) in
  Logic.(
    equal len_left len_right
    &&& (less_equal (int 0) witness
        &&& less witness len_left
        ==> equal (Apply (at_sym, [ left; witness ])) (Apply (at_sym, [ right; witness ])))
    ==> equal left right)

let model_trait : Types.trait_reference =
  { trait = Well_known.make_path Model; trait_arguments = []; associated = [] }

let find_model_symbol (env : Env.t) (ty : Types.ty) ~(model : Types.ty) =
  let ty = Types.erase_views ty in
  let model = Types.erase_views model in
  let normalized =
    Types.erase_views
      (Interface.Impls.normalize env.lookups.interface ~list_bounds:Interface.Impls.list_no_bounds
         (Projection
            { base = ty; trait = model_trait; name = Well_known.show_associated Model_value }))
  in
  if not (Types.equal normalized model) then None
  else
    match Encoding.find_impl env model_trait ty with
    | None -> None
    | Some (impl, _) ->
        let symbol =
          Logic.Symbol.Function
            {
              callee = Well_known.make_impl_method_path Model_model ~impl;
              type_arguments = Encoding.list_method_type_arguments model_trait ~self_type:ty [];
            }
        in
        Some (symbol, Encoding.sort_of ty, Encoding.sort_of model)

let find_model_function (env : Env.t) (symbols : Symbols.t) (ty : Types.ty) ~(model : Types.ty) =
  match find_model_symbol env ty ~model with
  | None -> None
  | Some (symbol, input_sort, output_sort) ->
      Symbols.declare symbols (Logic.Function (symbol, [ input_sort ], output_sort));
      Some (fun term -> Logic.Apply (symbol, [ term ]))

let axioms_for_array_model_symbol (symbol : Logic.symbol) (ty : Types.ty) =
  match Encoding.find_array_shape (Types.erase_views ty) with
  | Some (element, Some count_term) ->
      let array_var = Symbols.make_variable "array.value" in
      let elements = Logic.Apply (symbol, [ Logic.Symbol array_var ]) in
      let len_sym = Encoding.make_sequence_length_symbol element in
      let axiom =
        Logic.forall ~trigger:[ elements ]
          ( [ (array_var, Encoding.sort_of (Types.erase_views ty)) ],
            Logic.equal (Logic.Apply (len_sym, [ elements ])) count_term )
      in
      Some (element, axiom)
  | _ -> None
