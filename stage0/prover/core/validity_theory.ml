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
      List.iter
        (fun (edge : Mir.Call_edges.edge) ->
          let paths = match edge with Calls path -> [ path ] | Passes { code; _ } -> code in
          if List.exists (is_private_to_another_module env ~current) paths then is_hidden := true)
        (Mir.Call_edges.list_statement_edges env.lookups.interface Types.no_substitution statement))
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
      let check_field field_type selected =
        if not includes_ranges then
          if
            (not (Contracts.has_deep_validity env field_type))
            || Encoding.find_bounds field_type <> None
          then (Logic.Boolean true, [])
          else
            match selected with
            | Logic.Apply (Logic.Symbol.Constructor _, _) ->
                expand_validity env ~eval_formula ~validating ~includes_invariants:true
                  ~includes_ranges:false ~deep:true ~binders field_type selected
            | _ ->
                let valid =
                  if Option.is_some (Encoding.find_constructors env field_type) then
                    Logic.Apply (Logic.Symbol.Valid field_type, [ selected ])
                  else Logic.Boolean true
                in
                (valid, [])
        else
          expand_validity env ~eval_formula ~validating ~includes_invariants:true
            ~includes_ranges:true ~deep:true ~binders field_type selected
      in
      match Encoding.find_constructors env ty with
      | Some [ (variant, fields) ] ->
          let parts =
            List.map
              (fun (field, field_type) ->
                check_field field_type (Encoding.select_field env ty variant field term))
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
                      check_field field_type (Encoding.select_field env ty variant field term))
                    fields
                in
                let fields_valid = Logic.conjunction (List.map fst parts) in
                let is_variant = Logic.Is (Encoding.make_constructor_symbol ty variant, term) in
                let assumes = List.map (Logic.( ==> ) is_variant) (List.concat_map snd parts) in
                (Logic.( ==> ) is_variant fields_valid, assumes))
              variants
          in
          ([ Logic.conjunction (List.map fst arms) ], List.concat_map snd arms)
      | None -> ([], [])
  in
  (Logic.conjunction (range_part @ own_invariants @ field_parts), own_assumes @ field_assumes)

and expand_validity (env : Env.t) ~eval_formula ~validating ~includes_invariants ~includes_ranges
    ~deep ~binders (ty : Types.ty) term =
  let ty = Types.erase_views ty in
  let is_constructor =
    match term with Logic.Apply (Logic.Symbol.Constructor _, _) -> true | _ -> false
  in
  match term with
  | Logic.Operation (Ite, [ cond; left; right ]) when not includes_ranges ->
      let left_goal, left_assumes =
        expand_validity env ~eval_formula ~validating ~includes_invariants ~includes_ranges ~deep
          ~binders ty left
      and right_goal, right_assumes =
        expand_validity env ~eval_formula ~validating ~includes_invariants ~includes_ranges ~deep
          ~binders ty right
      in
      ( Logic.ite cond left_goal right_goal,
        List.map (Logic.( ==> ) cond) left_assumes
        @ List.map (Logic.( ==> ) (Logic.not_ cond)) right_assumes )
  | _ ->
      if not (Contracts.has_deep_validity env ty) then (Logic.Boolean true, [])
      else if Encoding.find_bounds ty <> None then
        ((if includes_ranges then Encoding.make_in_range ty term else Logic.Boolean true), [])
      else if (not includes_ranges) && Option.is_none (Encoding.find_constructors env ty) then
        (Logic.Boolean true, [])
      else if List.exists (Types.equal ty) validating then
        if includes_ranges then (Logic.Apply (Logic.Symbol.Valid ty, [ term ]), [])
        else (Logic.Boolean true, [])
      else if is_constructor then
        compute_validity_body env ~eval_formula ~validating ~includes_invariants ~includes_ranges
          ~deep ~binders ty term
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
  else Logic.Boolean true

let axioms_for_valid (env : Env.t) ~eval_formula (ty : Types.ty) : Logic.term list =
  let ty = Types.erase_views ty in
  let symbol = Logic.Symbol.Valid ty in
  let value_symbol = Symbols.make_variable "valid.value" in
  let value_term = Logic.Symbol value_symbol in
  let sort = Encoding.sort_of ty in
  let applied = Logic.Apply (symbol, [ value_term ]) in
  let binders = [ (value_symbol, sort, Logic.Boolean true) ] in
  let own_body, extra_assumes =
    compute_validity_body env ~eval_formula ~validating:[ ty ] ~includes_invariants:true
      ~includes_ranges:true ~deep:false ~binders ty value_term
  in
  let own_axiom =
    match own_body with
    | Logic.Boolean true -> []
    | body ->
        [ Logic.forall ~trigger:[ applied ] ([ (value_symbol, sort) ], Logic.( ==> ) applied body) ]
  in
  let assume_axioms =
    let can_calls, other =
      List.partition
        (function Logic.Apply (Logic.Symbol.Can_call _, _) -> true | _ -> false)
        extra_assumes
    in
    let can_call_axioms =
      match Logic.nest_under_conditions can_calls with
      | Logic.Boolean true -> []
      | nested -> [ Logic.forall ~trigger:[ applied ] ([ (value_symbol, sort) ], nested) ]
    in
    let other_axioms =
      match Logic.nest_under_conditions other with
      | Logic.Boolean true -> []
      | nested ->
          [
            Logic.forall ~trigger:[ applied ]
              ([ (value_symbol, sort) ], Logic.( ==> ) applied nested);
          ]
    in
    can_call_axioms @ other_axioms
  in
  let is_recursive_field field_type =
    let rec reaches seen current =
      let current = Types.erase_views current in
      if Types.equal current ty then true
      else if List.exists (Types.equal current) seen then false
      else
        match Encoding.find_constructors env current with
        | Some shape ->
            List.exists
              (fun (_, fields) ->
                List.exists (fun (_, fty) -> reaches (current :: seen) fty) fields)
              shape
        | None -> false
    in
    reaches [] field_type
  in
  let field_axioms, constructor_axioms =
    match Encoding.find_constructors env ty with
    | Some shape ->
        let fields =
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
                        let trigger =
                          if is_recursive_field field_type then [ field_valid ]
                          else [ applied; selected ]
                        in
                        Some
                          (Logic.forall ~trigger
                             ([ (value_symbol, sort) ], Logic.( ==> ) guard field_valid)))
                fields)
            shape
        in
        let constructors =
          List.filter_map
            (fun (variant, fields) ->
              let part_binders =
                List.mapi
                  (fun index (_, field_type) ->
                    ( Symbols.make_variable "valid.part" ~numbers:[ index ],
                      Encoding.sort_of field_type ))
                  fields
              in
              let constructed =
                Logic.Apply
                  ( Encoding.make_constructor_symbol ty variant,
                    List.map (fun (sym, _) -> Logic.Symbol sym) part_binders )
              in
              let valid_constructed = Logic.Apply (symbol, [ constructed ]) in
              let part_valids =
                List.map2
                  (fun (_, field_type) (sym, _) ->
                    fst
                      (expand_validity env ~eval_formula ~validating:[ ty ]
                         ~includes_invariants:true ~includes_ranges:true ~deep:true ~binders:[]
                         field_type (Logic.Symbol sym)))
                  fields part_binders
              in
              let has_rec_field = List.exists (fun (_, fty) -> is_recursive_field fty) fields in
              let own_at_ctor = Logic.substitute [ (value_symbol, constructed) ] own_body in
              let rhs = Logic.conjunction (own_at_ctor :: part_valids) in
              let stmt =
                if own_body <> Logic.Boolean true && not has_rec_field then
                  Logic.equal valid_constructed rhs
                else Logic.( ==> ) valid_constructed rhs
              in
              if stmt = Logic.Boolean true then None
              else
                Some
                  (match part_binders with
                  | [] -> stmt
                  | _ -> Logic.forall ~trigger:[ valid_constructed ] (part_binders, stmt)))
            shape
        in
        (fields, constructors)
    | None -> ([], [])
  in
  own_axiom @ assume_axioms @ field_axioms @ constructor_axioms

let find_equal (env : Env.t) ~declare ty left right =
  let equal = Well_known.locate_method Equal_equal in
  let trait : Types.trait_reference =
    { trait = Well_known.make_path equal.owner; trait_arguments = []; associated = [] }
  in
  match Encoding.find_impl env trait ty with
  | Some (((Impl _ : Path.t) as impl), substitution) -> (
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
  if Encoding.is_equality_identity ty then Logic.equal left right
  else if Encoding.find_float_format ty <> None then Encoding.make_float_equal left right
  else
    match find_equal env ~declare:(Symbols.declare symbols) ty left right with
    | Some equal -> equal
    | None -> Logic.Apply (Logic.Symbol.Equal ty, [ left; right ])
