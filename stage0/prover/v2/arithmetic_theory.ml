let is_model_built_from_contents : Path.t -> bool = function
  | Path.Impl { trait; for_type; _ } ->
      Well_known.is Model trait.path && Well_known.is_built_from_elements for_type
  | Top _ | Method _ | Member_constant _ | Default _ | Derived _ | Test _ | Law_proof _
  | Unresolved _ ->
      false

let axioms_for_rank (env : Env.t) ~declare (ty : Types.ty) : Types.ty list * Logic.term list =
  let ty = Types.erase_views ty in
  let sort = Encoding.sort_of ty in
  let value_symbol = Symbols.make_variable "rank.value" in
  let value_term = Logic.Symbol value_symbol in
  let parent_rank = Logic.Apply (Logic.Symbol.Rank ty, [ value_term ]) in
  let base_axiom =
    Logic.forall ~trigger:[ parent_rank ]
      ([ (value_symbol, sort) ], Logic.less_equal (Logic.int 0) parent_rank)
  in
  let seq_deps, seq_axioms =
    match Encoding.find_sequence_type_element ty with
    | Some element ->
        let idx_sym = Symbols.make_variable "rank.index" in
        let idx = Logic.Symbol idx_sym in
        let len = Logic.Apply (Encoding.make_sequence_length_symbol element, [ value_term ]) in
        let elem = Logic.Apply (Encoding.make_sequence_at_symbol element, [ value_term; idx ]) in
        let elem_rank = Logic.Apply (Logic.Symbol.Rank element, [ elem ]) in
        ( [ element ],
          [
            Logic.forall ~trigger:[ elem ]
              ( [ (value_symbol, sort); (idx_sym, Logic.Int) ],
                Logic.(less_equal (int 0) idx &&& less idx len ==> less elem_rank parent_rank) );
          ] )
    | None -> ([], [])
  in
  let field_deps, field_axioms =
    match Encoding.find_constructors env ty with
    | Some shape ->
        List.fold_left
          (fun (deps, axioms) (variant, fields) ->
            let guard =
              match shape with
              | [ (None, _) ] -> Logic.Boolean true
              | _ -> Logic.Is (Encoding.make_constructor_symbol ty variant, value_term)
            in
            List.fold_left
              (fun (deps, axioms) (field, field_type) ->
                let field_type = Types.erase_views field_type in
                match Encoding.sort_of field_type with
                | Logic.Type_sort _ ->
                    let selected = Encoding.select_field env ty variant field value_term in
                    let child_rank = Logic.Apply (Logic.Symbol.Rank field_type, [ selected ]) in
                    let ax =
                      Logic.forall ~trigger:[ parent_rank; selected ]
                        ( [ (value_symbol, sort) ],
                          Logic.( ==> ) guard (Logic.less child_rank parent_rank) )
                    in
                    (field_type :: deps, ax :: axioms)
                | _ -> (deps, axioms))
              (deps, axioms) fields)
          ([], []) shape
    | None -> (
        let model_trait : Types.trait_reference =
          { trait = Well_known.make_path Model; trait_arguments = []; associated = [] }
        in
        match Encoding.find_impl env model_trait ty with
        | Some (impl, _) when is_model_built_from_contents impl ->
            let model_ty =
              Types.erase_views
                (Interface.Impls.normalize env.lookups.interface
                   ~list_bounds:Interface.Impls.list_no_bounds
                   (Projection
                      {
                        base = ty;
                        trait = model_trait;
                        name = Well_known.show_associated Model_value;
                      }))
            in
            if Types.is_error model_ty then ([], [])
            else
              let model_fn_sym =
                Logic.Symbol.Function
                  {
                    callee = Well_known.make_impl_method_path Model_model ~impl;
                    type_arguments =
                      Encoding.list_method_type_arguments model_trait ~self_type:ty [];
                  }
              in
              declare (Logic.Function (model_fn_sym, [ sort ], Encoding.sort_of model_ty));
              let model_app = Logic.Apply (model_fn_sym, [ value_term ]) in
              let model_rank = Logic.Apply (Logic.Symbol.Rank model_ty, [ model_app ]) in
              let raw_model = Logic.Apply (Logic.Symbol.Model ty, [ value_term ]) in
              let raw_model_rank = Logic.Apply (Logic.Symbol.Rank model_ty, [ raw_model ]) in
              ( [ model_ty ],
                [
                  Logic.forall ~trigger:[ model_app ]
                    ([ (value_symbol, sort) ], Logic.less_equal model_rank parent_rank);
                  Logic.forall ~trigger:[ raw_model ]
                    ([ (value_symbol, sort) ], Logic.less_equal raw_model_rank parent_rank);
                ] )
        | _ -> ([], []))
  in
  (seq_deps @ List.rev field_deps, (base_axiom :: seq_axioms) @ List.rev field_axioms)

let make_power_facts base exponent =
  let power exponent = Logic.Apply (Logic.Symbol.Integer_power, [ base; exponent ]) in
  let previous = Logic.subtract exponent (Logic.int 1) in
  ( Logic.
      [
        equal exponent (int 0) ==> equal (power exponent) (int 1);
        greater_equal base (int 1)
        &&& greater_equal exponent (int 0)
        ==> greater_equal (power exponent) (int 1);
        greater_equal base (int 2)
        &&& greater_equal exponent (int 0)
        ==> greater (power exponent) exponent;
      ],
    ( Logic.(
        greater_equal exponent (int 1) ==> equal (power exponent) (multiply base (power previous))),
      previous ) )

let make_power_order base left right =
  let power exponent = Logic.Apply (Logic.Symbol.Integer_power, [ base; exponent ]) in
  Logic.(
    greater_equal base (int 1)
    ==> (less_equal left right
        ==> less_equal (power left) (power right)
        &&& (less_equal right left ==> less_equal (power right) (power left))))

let make_log_facts number ~halving =
  let log number = Logic.Apply (Logic.Symbol.Integer_log, [ number ]) in
  let basic =
    Logic.(
      less_equal (int 0) (log number)
      &&& (less_equal number (int 0) ==> equal (log number) (int 0))
      &&& (greater_equal number (int 0) ==> less_equal (log number) number))
  in
  if halving then
    let half = Logic.Operation (Div, [ number; Logic.int 2 ]) in
    ( [ basic; Logic.(greater_equal number (int 1) ==> equal (log number) (add (log half) (int 1))) ],
      Some half )
  else ([ basic ], None)

let make_log_order left right =
  let log number = Logic.Apply (Logic.Symbol.Integer_log, [ number ]) in
  Logic.(
    less_equal left right
    ==> less_equal (log left) (log right)
    &&& (less_equal right left ==> less_equal (log right) (log left)))

let axioms_for_potential_credit (symbols : Symbols.t) credit_symbol =
  let is_credited = Symbols.make_variable "cost.is_credited" in
  let saved = Symbols.make_variable "cost.saved" in
  Symbols.declare symbols (Logic.Constant (is_credited, Logic.Bool));
  Symbols.declare symbols (Logic.Function (credit_symbol, [ Logic.Int ], Logic.Int));
  let applied = Logic.Apply (credit_symbol, [ Logic.Symbol saved ]) in
  [
    Logic.forall ~trigger:[ applied ]
      ( [ (saved, Logic.Int) ],
        Logic.equal applied
          (Logic.ite (Logic.Symbol is_credited) (Logic.Symbol saved) (Logic.int 0)) );
  ]

let find_default_constant_value (env : Env.t) (path : Path.t) : Interface.Constants.outcome =
  match env.lookups.interface.find_constant_value path with
  | Known _ as known -> known
  | other -> (
      match path with
      | Path.Default { owner; variant; name } -> (
          match Interface.Impls.find_implemented_method env.lookups.interface owner with
          | Some implemented ->
              let trait_default = Path.Default { owner = implemented.declaration; variant; name } in
              env.lookups.interface.find_constant_value trait_default
          | None -> other)
      | _ -> other)

let find_constant_owner (path : Path.t) =
  match path with Default { owner; _ } -> owner | _ -> path

let find_constant_initializer (env : Env.t) (path : Path.t) =
  let owner = find_constant_owner path in
  let source_opt =
    match Env.find_source env.lookups owner with Some (src, _, _) -> Some src | None -> None
  in
  match Mir.read_initializer env.lookups.mir path with
  | Some { form = code; _ } -> Some (source_opt, code)
  | None -> (
      match path with
      | Path.Default { owner; variant; name } -> (
          match Interface.Impls.find_implemented_method env.lookups.interface owner with
          | Some implemented -> (
              let trait_default = Path.Default { owner = implemented.declaration; variant; name } in
              match Mir.read_initializer env.lookups.mir trait_default with
              | Some { form = code; _ } ->
                  let trait_src =
                    Option.map
                      (fun (src, _, _) -> src)
                      (Env.find_source env.lookups implemented.declaration)
                  in
                  Some (trait_src, code)
              | None -> None)
          | None -> None)
      | _ -> None)

let initializer_calls_function (env : Env.t) (code : Mir.t) =
  let lookups : Mir.Call_edges.lookups =
    { interface = env.lookups.interface; mir = env.lookups.mir }
  in
  List.exists
    (fun (dep : Mir.Call_edges.dependency) ->
      match dep.kind with
      | Direct_call | Passed _ -> true
      | Read -> (
          match env.lookups.interface.find_constant_value dep.path with
          | Known _ -> false
          | Calls_function | Depends_on_itself | Unevaluated -> true))
    (Mir.Call_edges.list_dependencies lookups Types.no_substitution code)
