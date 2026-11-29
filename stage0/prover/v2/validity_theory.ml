type formula_evaluator =
  source:Env.source ->
  substitution:Types.substitution ->
  self:(Types.ty * Logic.term) option ->
  locals:(Locals.local * Types.ty * Logic.term) list ->
  result:Logic.term option ->
  binders:(Logic.symbol * Logic.sort * Logic.term) list ->
  Mir.formula ->
  Logic.term * Logic.term list

let find_module (env : Env.t) path =
  Option.map (fun (key : Resolve.Names.key) -> key.module_) (env.lookups.interface.find_key path)

let is_private_to_another_module (env : Env.t) ~current path =
  match env.lookups.interface.find_key path with
  | Some key -> env.lookups.is_private key && Some key.module_ <> current
  | None -> false

let names_private_definition (env : Env.t) ~current (clause : Mir.formula) =
  let is_hidden = ref false in
  Mir.iter_formula
    (fun (statement : Mir.statement) ->
      match statement.kind with
      | Basic (Call { call; _ }) | Basic (Lend { call; _ }) ->
          let paths =
            match call.callee.target with
            | Core.Function { path; _ } -> [ path ]
            | Core.Trait_method { trait; _ } -> [ trait.trait ]
            | Core.Intrinsic _ | Core.Indirect _ | Core.Capability_method _ -> []
          in
          if List.exists (is_private_to_another_module env ~current) paths then is_hidden := true
      | _ -> ())
    clause;
  !is_hidden

let rec compute_validity_body (env : Env.t) ~eval_formula ~validating ~includes_invariants
    ~includes_ranges ~deep ~binders (ty : Types.ty) term =
  let ty = Types.erase_views ty in
  let range_part = if includes_ranges then [ Encoding.make_in_range ty term ] else [] in
  let own_invariants, own_assumes =
    if not includes_invariants then ([], [])
    else
      match Contracts.list_type_clauses env ty with
      | Some (source, { invariants; _ }) when invariants <> [] ->
          let substitution =
            match Encoding.find_type_interface env ty with
            | Some (_, substitution) -> substitution
            | None -> Types.no_substitution
          in
          let current_module = find_module env env.current in
          let visible, hidden =
            List.partition
              (fun (requirement : Mir.requirement) ->
                not (names_private_definition env ~current:current_module requirement.clause))
              invariants
          in
          let results =
            List.map
              (fun (requirement : Mir.requirement) ->
                eval_formula ~source ~substitution
                  ~self:(Some (ty, term))
                  ~locals:[] ~result:None ~binders requirement.clause)
              visible
          in
          let hidden_part =
            if hidden <> [] then [ Logic.Apply (Logic.Symbol.Hidden_invariants ty, [ term ]) ]
            else []
          in
          (List.map fst results @ hidden_part, List.concat_map snd results)
      | Some _ | None -> ([], [])
  in
  let field_parts, field_assumes =
    if not deep then ([], [])
    else
      match Encoding.find_constructors env ty with
      | Some [ (variant, fields) ] ->
          let parts =
            List.map
              (fun (field, field_type) ->
                let selected = Encoding.select_field env ty variant field term in
                expand_validity env ~eval_formula ~validating ~includes_invariants:true
                  ~includes_ranges:true ~deep:true ~binders field_type selected)
              fields
          in
          (List.map fst parts, List.concat_map snd parts)
      | Some variants ->
          let arms =
            List.map
              (fun (variant, fields) ->
                let parts =
                  List.map
                    (fun (field, field_type) ->
                      let selected = Encoding.select_field env ty variant field term in
                      expand_validity env ~eval_formula ~validating ~includes_invariants:true
                        ~includes_ranges:true ~deep:true ~binders field_type selected)
                    fields
                in
                let fields_valid = Logic.conjunction (List.map fst parts) in
                let is_variant = Logic.Is (Encoding.make_constructor_symbol ty variant, term) in
                let assumes = List.map (Logic.( ==> ) is_variant) (List.concat_map snd parts) in
                (Logic.( ==> ) is_variant fields_valid, assumes))
              variants
          in
          ([ Logic.conjunction (List.map fst arms) ], List.concat_map snd arms)
      | None -> (
          match ty with
          | Types.Named _ when Types.find_builtin ty = None -> (
              match Encoding.find_type_interface env ty with
              | Some (interface, _) when interface.opaque && includes_invariants ->
                  ([ Logic.Apply (Logic.Symbol.Hidden_invariants ty, [ term ]) ], [])
              | Some _ | None -> ([], []))
          | _ -> ([], []))
  in
  (Logic.conjunction (range_part @ own_invariants @ field_parts), own_assumes @ field_assumes)

and expand_validity (env : Env.t) ~eval_formula ~validating ~includes_invariants ~includes_ranges
    ~deep ~binders (ty : Types.ty) term =
  let ty = Types.erase_views ty in
  let is_constructor =
    match term with Logic.Apply (Logic.Symbol.Constructor _, _) -> true | _ -> false
  in
  if not (Contracts.has_deep_validity env ty) then (Logic.Boolean true, [])
  else if Encoding.find_bounds ty <> None then
    ((if includes_ranges then Encoding.make_in_range ty term else Logic.Boolean true), [])
  else if List.exists (Types.equal ty) validating then
    (Logic.Apply (Logic.Symbol.Valid ty, [ term ]), [])
  else if is_constructor then
    compute_validity_body env ~eval_formula ~validating ~includes_invariants ~includes_ranges ~deep
      ~binders ty term
  else if
    includes_invariants && includes_ranges && deep
    && Option.is_some (Encoding.find_constructors env ty)
  then (Logic.Apply (Logic.Symbol.Valid ty, [ term ]), [])
  else
    compute_validity_body env ~eval_formula ~validating:(ty :: validating) ~includes_invariants
      ~includes_ranges ~deep ~binders ty term

let make_valid_term (env : Env.t) (ty : Types.ty) term =
  let ty = Types.erase_views ty in
  if not (Contracts.has_deep_validity env ty) then Logic.Boolean true
  else if Encoding.find_bounds ty <> None then Encoding.make_in_range ty term
  else if Option.is_some (Encoding.find_constructors env ty) then
    Logic.Apply (Logic.Symbol.Valid ty, [ term ])
  else
    match ty with
    | Types.Named _ when Types.find_builtin ty = None -> (
        match Encoding.find_type_interface env ty with
        | Some (interface, _) when interface.opaque ->
            Logic.Apply (Logic.Symbol.Hidden_invariants ty, [ term ])
        | Some _ | None -> Logic.Boolean true)
    | _ -> Logic.Boolean true

let axioms_for_valid (env : Env.t) ~eval_formula (ty : Types.ty) : Logic.term list =
  let ty = Types.erase_views ty in
  let symbol = Logic.Symbol.Valid ty in
  let value_symbol = Symbols.make_variable "valid.value" in
  let value_term = Logic.Symbol value_symbol in
  let sort = Encoding.sort_of ty in
  let applied = Logic.Apply (symbol, [ value_term ]) in
  let binders = [ (value_symbol, sort, Logic.Boolean true) ] in
  let body, extra_assumes =
    compute_validity_body env ~eval_formula ~validating:[ ty ] ~includes_invariants:true
      ~includes_ranges:true ~deep:true ~binders ty value_term
  in
  let def_axiom =
    Logic.forall ~trigger:[ applied ] ([ (value_symbol, sort) ], Logic.equal applied body)
  in
  let assume_axioms =
    List.map
      (fun assume ->
        let conclusion =
          match assume with
          | Logic.Apply (Logic.Symbol.Can_call _, _) -> assume
          | _ -> Logic.( ==> ) applied assume
        in
        Logic.forall ~trigger:[ applied ] ([ (value_symbol, sort) ], conclusion))
      extra_assumes
  in
  let field_axioms =
    match Encoding.find_constructors env ty with
    | Some shape ->
        List.concat_map
          (fun (variant, fields) ->
            let guard =
              match shape with
              | [ (None, _) ] -> applied
              | _ ->
                  Logic.(applied &&& Is (Encoding.make_constructor_symbol ty variant, value_term))
            in
            List.filter_map
              (fun (field, field_type) ->
                if not (Contracts.has_deep_validity env field_type) then None
                else
                  let selected = Encoding.select_field env ty variant field value_term in
                  let field_valid, _ =
                    expand_validity env ~eval_formula ~validating:[ ty ] ~includes_invariants:true
                      ~includes_ranges:true ~deep:true ~binders field_type selected
                  in
                  match field_valid with
                  | Logic.Boolean true -> None
                  | field_valid ->
                      Some
                        (Logic.forall ~trigger:[ selected ]
                           ([ (value_symbol, sort) ], Logic.( ==> ) guard field_valid)))
              fields)
          shape
    | None -> []
  in
  (def_axiom :: assume_axioms) @ field_axioms

let find_written_equal (env : Env.t) ~declare ty left right =
  let equal = Well_known.locate_method Equal_equal in
  let trait : Types.trait_reference =
    { trait = Well_known.make_path equal.owner; trait_arguments = []; associated = [] }
  in
  match Encoding.find_impl env trait ty with
  | Some (((Impl { is_derived = false; _ } : Path.t) as impl), substitution) -> (
      let evidence : Types.evidence = Impl { impl; substitution } in
      match Contracts.find_method_contract env trait equal.name evidence with
      | Some contract when contract.is_logic_function ->
          let symbol =
            Logic.Symbol.Function
              {
                callee = Well_known.make_impl_method_path Equal_equal ~impl;
                type_arguments = [ Types.Type ty ];
              }
          in
          let sort = Encoding.sort_of ty in
          declare (Logic.Function (symbol, [ sort; sort ], Logic.Bool));
          Some (Logic.Apply (symbol, [ left; right ]))
      | _ -> None)
  | _ -> None

let make_equality (env : Env.t) (symbols : Symbols.t) (ty : Types.ty) left right =
  let ty = Types.erase_views ty in
  if Encoding.is_equality_identity env ty then Logic.equal left right
  else if Encoding.find_float_format ty <> None then Encoding.make_float_equal left right
  else
    match find_written_equal env ~declare:(Symbols.declare symbols) ty left right with
    | Some equal -> equal
    | None -> Logic.Apply (Logic.Symbol.Equal ty, [ left; right ])

let axioms_for_derived_equality (env : Env.t) (symbols : Symbols.t) (ty : Types.ty) :
    Logic.term list =
  let ty = Types.erase_views ty in
  match (Encoding.find_visible_type env ty, Encoding.find_constructors env ty) with
  | Some (interface, _), Some shape when List.exists Encoding.is_standard_equal interface.derives ->
      let symbol = Logic.Symbol.Equal ty in
      let left_sym = Symbols.make_variable "equal.left" in
      let right_sym = Symbols.make_variable "equal.right" in
      let left_var = Logic.Symbol left_sym and right_var = Logic.Symbol right_sym in
      let sort = Encoding.sort_of ty in
      let fields_equal (variant, fields) =
        Logic.conjunction
          (List.map
             (fun (field, field_type) ->
               let select = Encoding.select_field env ty variant field in
               make_equality env symbols field_type (select left_var) (select right_var))
             fields)
      in
      let defined =
        match shape with
        | [ ((None, _) as record) ] -> fields_equal record
        | variants ->
            Logic.disjunction
              (List.map
                 (fun ((variant, _) as one) ->
                   let is_variant term =
                     Logic.Is (Encoding.make_constructor_symbol ty variant, term)
                   in
                   Logic.(is_variant left_var &&& is_variant right_var &&& fields_equal one))
                 variants)
      in
      let applied = Logic.Apply (symbol, [ left_var; right_var ]) in
      [
        Logic.forall ~trigger:[ applied ]
          ([ (left_sym, sort); (right_sym, sort) ], Logic.equal applied defined);
      ]
  | _ -> []
