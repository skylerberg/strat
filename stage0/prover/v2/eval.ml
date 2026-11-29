let eval_constant (ty : Types.ty) (constant : Mir.constant) =
  match constant with
  | Unit -> Logic.Apply (Logic.Symbol.Unit, [])
  | Integer number -> Logic.Integer number
  | Boolean truth -> Logic.Boolean truth
  | Float number -> (
      match Encoding.find_float_format ty with
      | Some format -> Operations.make_float_literal format number
      | None -> Env.raise_unsupported Whole_definition Float_literal_without_type)

let find_operand_origin : Mir.operand -> Core.origin option = function
  | Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ } -> Some origin
  | Immediate _ -> None

let read_root theory ~substitution ~read_local (root : Mir.root) : Vc.evaluated =
  let env = Theory.env theory in
  match root with
  | Local local -> Vc.pure (read_local local)
  | Constant { path; substitution = const_sub } ->
      let combined = Types.substitute_substitution substitution const_sub in
      Vc.pure (Theory.evaluate_constant theory path combined)
  | Literal { value; type_ } ->
      let ty = Encoding.substitute_type env substitution type_ in
      let term, assumptions = Sequences.eval_literal theory value ty in
      { term; assumptions; checks = [] }

let eval_operand theory ~substitution ~read_place (operand : Mir.operand) : Vc.evaluated =
  let env = Theory.env theory in
  match operand with
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> read_place place
  | Immediate { value; type_ } ->
      let ty = Encoding.substitute_type env substitution type_ in
      Vc.pure (eval_constant ty value)

let read_resolved_place theory ~source ~substitution ~infos ?from ~read_local ~read_place
    (place : Mir.place) : Vc.evaluated =
  let env = Theory.env theory in
  let root_eval = read_root theory ~substitution ~read_local place.root in
  let eval_op = eval_operand theory ~substitution ~read_place in
  let _, result =
    List.fold_left
      (fun (prefix, (acc : Vc.evaluated)) (projection : Mir.projection) ->
        let base = { place with projections = prefix } in
        let base_type = Encoding.compute_place_type ?from env substitution infos base in
        let next_prefix = prefix @ [ projection ] in
        let projected = { place with projections = next_prefix } in
        match projection with
        | Field field ->
            if Encoding.find_constructors ?from env base_type = None then
              Env.raise_unsupported Whole_definition (Hidden_field_of base_type);
            let field_type = Encoding.compute_place_type ?from env substitution infos projected in
            let selected = Encoding.select_field ?from env base_type None field acc.term in
            let range = Encoding.make_in_range field_type selected in
            (next_prefix, { acc with term = selected; assumptions = acc.assumptions @ [ range ] })
        | Variant_field { variant; field } ->
            if Encoding.find_constructors ?from env base_type = None then
              Env.raise_unsupported Whole_definition (Hidden_field_of base_type);
            let field_type = Encoding.compute_place_type ?from env substitution infos projected in
            let selected =
              Encoding.select_field ?from env base_type (Some variant) field acc.term
            in
            let range = Encoding.make_in_range field_type selected in
            (next_prefix, { acc with term = selected; assumptions = acc.assumptions @ [ range ] })
        | Element { index; origin; _ } ->
            let index_eval = eval_op index in
            let elem_eval =
              Sequences.read_element theory ~source ~origin ~is_ghost:false base_type acc.term
                index_eval.term
            in
            ( next_prefix,
              {
                term = elem_eval.term;
                assumptions = acc.assumptions @ index_eval.assumptions @ elem_eval.assumptions;
                checks = acc.checks @ index_eval.checks @ elem_eval.checks;
              } )
        | Range { start; stop; origin; _ } ->
            let start_eval = eval_op start in
            let stop_eval = Option.map eval_op stop in
            let range_eval =
              Sequences.read_range theory ~source ~origin ~is_ghost:false base_type acc.term
                start_eval.term
                (Option.map (fun (ev : Vc.evaluated) -> ev.term) stop_eval)
            in
            let stop_assumes =
              Option.fold ~none:[] ~some:(fun (ev : Vc.evaluated) -> ev.assumptions) stop_eval
            in
            let stop_checks =
              Option.fold ~none:[] ~some:(fun (ev : Vc.evaluated) -> ev.checks) stop_eval
            in
            ( next_prefix,
              {
                term = range_eval.term;
                assumptions =
                  acc.assumptions @ start_eval.assumptions @ stop_assumes @ range_eval.assumptions;
                checks = acc.checks @ start_eval.checks @ stop_checks @ range_eval.checks;
              } ))
      ([], root_eval) place.projections
  in
  result

let eval_pure_rvalue theory ~source ~substitution ~infos ~is_spec ~read_place ~origin ~result_type
    (value : Mir.rvalue) : Vc.evaluated option =
  let env = Theory.env theory in
  let location = Env.locate env source origin in
  let eval_op = eval_operand theory ~substitution ~read_place in
  match value with
  | Operand _ | Copy _ | Lambda _ | Specification _ -> None
  | Compare { comparison; left; right } ->
      let left_ty = Encoding.substitute_type env substitution (Mir.extract_operand_type left) in
      let left_eval = eval_op left in
      let right_eval = eval_op right in
      Some
        {
          term = Operations.compare_terms left_ty comparison left_eval.term right_eval.term;
          assumptions = left_eval.assumptions @ right_eval.assumptions;
          checks = left_eval.checks @ right_eval.checks;
        }
  | Not inner ->
      let inner_eval = eval_op inner in
      Some { inner_eval with term = Logic.not_ inner_eval.term }
  | Is_variant { place; variant } ->
      let ty = Encoding.compute_place_type env substitution infos place in
      if Encoding.find_constructors env ty = None then
        Env.raise_unsupported location (Hidden_variant_of ty);
      let place_eval = read_place place in
      Some
        {
          place_eval with
          term = Logic.Is (Encoding.make_constructor_symbol ty (Some variant), place_eval.term);
        }
  | Value_parameter parameter ->
      let symbol = Logic.Symbol.Generic_value { owner = parameter.owner; name = parameter.name } in
      Some (Vc.pure (Logic.Symbol symbol))
  | Convert { conversion = Widen | To_integer | To_view; value; _ } -> Some (eval_op value)
  | Convert { conversion = From_integer; value; _ } ->
      let inner_eval = eval_op value in
      let converted =
        Operations.convert_from_integer ~is_spec theory ~source ~origin result_type inner_eval.term
      in
      Some
        {
          term = converted.term;
          assumptions = inner_eval.assumptions @ converted.assumptions;
          checks = inner_eval.checks @ converted.checks;
        }
  | Operation { operation; operands; type_arguments } ->
      let types =
        let substituted =
          List.filter_map
            (function
              | Types.Type ty -> Some (Encoding.substitute_type env substitution ty) | _ -> None)
            type_arguments
        in
        match substituted with [] -> [ result_type ] | types -> types
      in
      let op_evals = List.map eval_op operands in
      let res =
        Operations.eval_primitive ~is_spec theory ~source ~origin operation types
          (List.map (fun (ev : Vc.evaluated) -> ev.term) op_evals)
          ~arguments:(List.map find_operand_origin operands)
          ~fallback:(fun () ->
            let prefix = if is_spec then "spec_op" else "result" in
            Logic.Symbol
              (Symbols.fresh (Theory.symbols theory) prefix (Encoding.sort_of result_type)))
      in
      Some
        {
          term = res.term;
          assumptions =
            List.concat_map (fun (ev : Vc.evaluated) -> ev.assumptions) op_evals @ res.assumptions;
          checks = List.concat_map (fun (ev : Vc.evaluated) -> ev.checks) op_evals @ res.checks;
        }
  | Construct { variant; fields; type_ } ->
      let ty = Encoding.substitute_type env substitution type_ in
      if Types.equal ty Types.unit then Some (Vc.pure (Logic.Apply (Logic.Symbol.Unit, [])))
      else
        let field_evals = List.map (fun (name, op) -> (name, eval_op op)) fields in
        let built =
          match Encoding.find_constructors env ty with
          | Some shape ->
              let shaped = Option.value (List.assoc_opt variant shape) ~default:[] in
              let args =
                List.map
                  (fun (name, _) ->
                    match List.assoc_opt name field_evals with
                    | Some (ev : Vc.evaluated) -> ev.term
                    | None ->
                        Env.raise_bug "a construction of %s without its field %s" (Types.show ty)
                          name)
                  shaped
              in
              Logic.Apply (Encoding.make_constructor_symbol ty variant, args)
          | None ->
              Logic.Symbol (Symbols.fresh (Theory.symbols theory) "built" (Encoding.sort_of ty))
        in
        Some
          {
            term = built;
            assumptions =
              List.concat_map (fun (_, (ev : Vc.evaluated)) -> ev.assumptions) field_evals;
            checks = List.concat_map (fun (_, (ev : Vc.evaluated)) -> ev.checks) field_evals;
          }
  | Array elements ->
      let elem_evals = List.map eval_op elements in
      let term, assumes =
        Sequences.build_array theory result_type
          (List.map (fun (ev : Vc.evaluated) -> ev.term) elem_evals)
      in
      Some
        {
          term;
          assumptions =
            List.concat_map (fun (ev : Vc.evaluated) -> ev.assumptions) elem_evals @ assumes;
          checks = List.concat_map (fun (ev : Vc.evaluated) -> ev.checks) elem_evals;
        }
  | Function_value { path; instantiation; _ } ->
      let type_arguments =
        List.map
          (function
            | Types.Type ty -> Types.Type (Encoding.substitute_type env substitution ty)
            | other -> other)
          instantiation.type_arguments
      in
      let fn_val_sym = Logic.Symbol.Function_value { callee = path; type_arguments } in
      Symbols.declare (Theory.symbols theory)
        (Logic.Constant (fn_val_sym, Encoding.sort_of result_type));
      Some (Vc.pure (Logic.Symbol fn_val_sym))

let find_compiler_given_result theory (callee_trait : Callee.trait_method) operands =
  let env = Theory.env theory in
  let method_ =
    Well_known.find_method
      (Path.Method
         {
           owner = callee_trait.trait.trait;
           name = callee_trait.name;
           receiver = callee_trait.receiver;
         })
  in
  match (method_, callee_trait.evidence, operands) with
  | ( Some
        ( Fixed_width_integer_minimum_value | Fixed_width_integer_maximum_value
        | Fixed_width_integer_bit_width ),
      _,
      [] )
    when Types.find_integer_bits callee_trait.self_type <> None -> (
      match
        ( method_,
          Types.find_integer_range callee_trait.self_type,
          Types.find_integer_bits callee_trait.self_type )
      with
      | Some Fixed_width_integer_minimum_value, Some (low, _), _ -> Some (Logic.Integer low)
      | Some Fixed_width_integer_maximum_value, Some (_, high), _ -> Some (Logic.Integer high)
      | Some Fixed_width_integer_bit_width, _, Some (bits, _) -> Some (Logic.int bits)
      | _ -> None)
  | Some Equal_equal, _, [ left; right ]
    when Encoding.is_equality_identity env callee_trait.self_type ->
      Some (Logic.equal left right)
  | ( Some Equal_equal,
      (Impl { impl = Derived _; _ } | Derived_for_view { viewed = Derived _; _ }),
      [ left; right ] ) ->
      Some (Theory.make_equality theory callee_trait.self_type left right)
  | _ -> None

let eval_intrinsic_call theory ~source ~is_spec ~origin ~result_type
    (operation : Intrinsic.operation) ~type_arguments ~arg_types ~arg_origins ~arg_terms :
    Vc.evaluated =
  let env = Theory.env theory in
  let location = Env.locate env source origin in
  match operation with
  | Scalar scalar ->
      let types =
        match List.filter_map (function Types.Type ty -> Some ty | _ -> None) type_arguments with
        | [] -> ( match arg_types with [] -> [ result_type ] | operand_types -> operand_types)
        | types -> types
      in
      Operations.eval_primitive ~is_spec theory ~source ~origin scalar types arg_terms
        ~arguments:arg_origins ~fallback:(fun () ->
          let prefix = if is_spec then "spec_op" else "result" in
          Logic.Symbol (Symbols.fresh (Theory.symbols theory) prefix (Encoding.sort_of result_type)))
  | Buffer buffer ->
      Sequences.eval_buffer_intrinsic theory ~source ~origin buffer type_arguments result_type
        arg_terms
  | Runtime runtime ->
      Sequences.eval_runtime_intrinsic theory ~source ~origin runtime result_type arg_terms
  | Lend Storage_at -> (
      match (arg_types, arg_terms) with
      | [ storage_ty; _ ], [ storage; index ] ->
          Sequences.read_element theory ~source ~origin ~is_ghost:is_spec storage_ty storage index
      | _ ->
          Env.raise_unsupported location
            (Intrinsic_at_parameter { operation; parameter = result_type }))
