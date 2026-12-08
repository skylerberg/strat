let find_potential_clause (environment : State.environment) (ty : Types.ty) =
  match Validity.find_type_clauses environment ty with
  | Some (source, { potential = Some potential; _ }) -> Some (source, potential)
  | _ -> None

let has_declared_potential (environment : State.environment) (ty : Types.ty) =
  Option.is_some (find_potential_clause environment ty)

let compute_declared_potential (symbolic_state : State.symbolic_state) (ty : Types.ty) term =
  match find_potential_clause symbolic_state.environment ty with
  | Some (source, written) ->
      snd
        (Validity.read_specification
           (Validity.make_type_state symbolic_state source ty term)
           written)
  | None -> Costs.zero

let spend_declared_potential (symbolic_state : State.symbolic_state) ty term =
  if
    (not (has_declared_potential symbolic_state.environment ty))
    || not
         (List.exists
            (fun ((counter : Costs.counter), _) ->
              counter.counting = Units
              && match counter.resource with Metric _ -> true | Calls _ -> false)
            symbolic_state.spent)
  then symbolic_state
  else
    let potential = lazy (compute_declared_potential symbolic_state ty term) in
    Counters.spend symbolic_state (fun (counter : Costs.counter) ->
        match (counter.counting, counter.resource) with
        | Units, Metric _ -> Lazy.force potential
        | _ -> Costs.zero)

let compute_enclosing_change ~(before : State.symbolic_state) ~(after : State.symbolic_state)
    (place : Mir.place) ~place_type ~read =
  let measure_declared (at : State.symbolic_state) prefix =
    let ty = place_type at prefix in
    if has_declared_potential before.environment ty then
      compute_declared_potential at ty (read (State.without_obligations at) prefix)
    else Costs.zero
  in
  snd
    (List.fold_left
       (fun (prefix, total) (projection : Mir.projection) ->
         let base = { place with Mir.projections = prefix } in
         ( prefix @ [ projection ],
           match projection with
           | Field _ | Tuple_element _ | Variant_field _ ->
               Logic.add total
                 (Logic.subtract (measure_declared after base) (measure_declared before base))
           | Element _ | Range _ | Deref -> total ))
       ([], Costs.zero) place.Mir.projections)

let spend_enclosing_change ~before ~(after : State.symbolic_state) alternatives ~place_type ~read =
  let parts =
    List.filter
      (fun (_, (place : Mir.place)) ->
        place.projections <> [] && match place.root with Local _ -> true | _ -> false)
      alternatives
  in
  if
    parts = []
    || not
         (List.exists
            (fun ((counter : Costs.counter), _) ->
              counter.counting = Units
              && match counter.resource with Metric _ -> true | Calls _ -> false)
            after.spent)
  then after
  else
    let change =
      lazy
        (List.fold_left
           (fun total (condition, place) ->
             Logic.add total
               (Costs.make_conditional_amount condition
                  (compute_enclosing_change ~before:(State.restrict before condition)
                     ~after:(State.restrict after condition) place ~place_type ~read)))
           Costs.zero parts)
    in
    Counters.spend after (fun (counter : Costs.counter) ->
        match (counter.counting, counter.resource) with
        | Units, Metric _ ->
            let delta = Lazy.force change in
            if counter.amortized then delta else Logic.at_least_zero delta
        | _ -> Costs.zero)
