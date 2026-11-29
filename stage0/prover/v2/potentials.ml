type buffer = {
  kind : Language.Builtin_type.t;
  element : Types.ty;
  model_of : Logic.term -> Logic.term;
}

let make_held_potential ty term = Logic.Apply (Logic.Symbol.Potential ty, [ term ])
let make_buffer_slack ty term = Logic.Apply (Logic.Symbol.Slack ty, [ term ])

let make_buffer_capacity element term =
  Logic.Apply
    (Logic.Symbol.Capacity (Types.make_builtin Storage ~arguments:[ Type element ]), [ term ])

let make_sequence_sum element seq measure =
  let symbol =
    Logic.Symbol.Function
      { callee = Well_known.make_method_path Sequence_sum; type_arguments = [ Types.Type element ] }
  in
  Logic.Apply (symbol, [ seq; measure ])

let find_buffer theory (ty : Types.ty) =
  let env = Theory.env theory in
  let ty = Types.erase_views ty in
  match Encoding.find_storage_element ty with
  | Some element ->
      Theory.ensure_model_axioms theory ty;
      Some
        {
          kind = Storage;
          element;
          model_of = (fun term -> Logic.Apply (Logic.Symbol.Model ty, [ term ]));
        }
  | None -> (
      match ty with
      | Types.Named { path; arguments = [ Types.Type element; Types.Value _ ] }
        when Well_known.find_builtin_type path = Some Array ->
          Option.map
            (fun model_of -> { kind = Array; element; model_of })
            (Theory.find_model_function theory ty ~model:(Encoding.make_sequence_type element))
      | _ ->
          Option.bind (Encoding.find_storage_wrapper ~visible_only:false env ty)
            (fun (_, _, element) ->
              Option.map
                (fun model_of -> { kind = Storage; element; model_of })
                (Theory.find_model_function theory ty ~model:(Encoding.make_sequence_type element)))
      )

let make_potential_measure theory (element : Types.ty) =
  let element = Types.erase_views element in
  let symbol = Logic.Symbol.Potential_measure element in
  let term = Logic.Symbol symbol in
  Theory.emit_once_potential theory term (fun () ->
      let each = Symbols.make_variable "potential.element" in
      let elem_sort = Encoding.sort_of element in
      let apply_sym = Logic.Symbol.Apply [ elem_sort; Logic.Int ] in
      Theory.add_axiom theory
        (Logic.forall
           ( [ (each, elem_sort) ],
             Logic.equal
               (Logic.Apply (apply_sym, [ term; Logic.Symbol each ]))
               (make_held_potential element (Logic.Symbol each)) )));
  term

let sum_element_potentials theory element seq =
  make_sequence_sum element seq (make_potential_measure theory element)

let choose_by_variant ty term shape compute_variant =
  match shape with
  | [ (None, fields) ] -> compute_variant (None, fields)
  | variants -> (
      match List.rev variants with
      | last :: earlier ->
          List.fold_left
            (fun otherwise ((variant, _) as one) ->
              Logic.ite
                (Logic.Is (Encoding.make_constructor_symbol ty variant, term))
                (compute_variant one) otherwise)
            (compute_variant last) earlier
      | [] -> Costs.zero)

let find_declared_element (declared : Types.ty) ~(erased : Types.ty) =
  match declared with
  | Types.Named { arguments = Types.Type element :: _; _ }
    when Types.equal (Types.erase_views element) erased ->
      element
  | _ -> erased

let find_potential_clause (env : Env.t) (ty : Types.ty) =
  match Contracts.list_type_clauses env ty with
  | Some (source, { potential = Some potential; _ }) -> Some (source, potential)
  | _ -> None

let has_declared_potential (env : Env.t) (ty : Types.ty) =
  Option.is_some (find_potential_clause env (Types.erase_views ty))

let compute_declared_potential theory (ty : Types.ty) term =
  let env = Theory.env theory in
  let ty = Types.erase_views ty in
  match find_potential_clause env ty with
  | Some (source, written) ->
      let substitution =
        match Encoding.find_type_interface env ty with
        | Some (_, substitution) -> substitution
        | None -> Types.no_substitution
      in
      let potential_term, assumes =
        Theory.eval_formula theory ~source ~substitution
          ~self:(Some (ty, term))
          ~locals:[] ~result:None ~binders:[] written
      in
      let valid = Theory.make_validity theory ty term in
      List.iter (fun assume -> Theory.add_axiom theory Logic.(valid ==> assume)) assumes;
      potential_term
  | None -> Costs.zero

let rec has_potential theory ?(seen = []) (declared : Types.ty) =
  let env = Theory.env theory in
  let ty = Types.erase_views declared in
  if Types.is_view declared || List.exists (Types.equal declared) seen then false
  else
    match ty with
    | Parameter _ -> not (Interface.Impls.is_plain env.lookups.interface ~list_bounds:env.bounds ty)
    | Named _ when find_potential_clause env ty <> None -> true
    | Named _ when Option.is_some (find_buffer theory ty) -> (
        match find_buffer theory ty with
        | Some { kind = Storage; _ } -> true
        | Some { element; _ } ->
            has_potential theory ~seen:(declared :: seen)
              (find_declared_element declared ~erased:element)
        | None -> false)
    | Types.Named _ when Types.find_builtin ty = None -> (
        match Encoding.find_declared_fields env declared with
        | Some fields ->
            List.exists
              (fun (_, field_type) -> has_potential theory ~seen:(declared :: seen) field_type)
              fields
        | None -> false)
    | Types.Named { arguments; _ } ->
        if
          List.exists
            (function
              | Types.Type element -> has_potential theory ~seen:(ty :: seen) element | _ -> false)
            arguments
        then Env.raise_unsupported Whole_definition Potential_of_elements
        else false
    | _ -> false

let may_hold_potential theory ty = try has_potential theory ty with Env.Unsupported _ -> true

let rec compute_potential theory ?(bound = []) ?(seen = []) (declared : Types.ty) term =
  if not (has_potential theory declared) then Costs.zero
  else
    let env = Theory.env theory in
    let ty = Types.erase_views declared in
    let held = make_held_potential declared term in
    if not (Logic.mentions bound term) then
      Theory.emit_once_potential theory held (fun () ->
          Theory.add_axiom theory
            Logic.(Theory.make_validity theory ty term ==> less_equal (int 0) held);
          match (find_potential_clause env ty, Encoding.find_constructors env ty) with
          | None, None when Option.is_some (find_buffer theory ty) -> (
              match find_buffer theory ty with
              | Some { kind; element; model_of } ->
                  let sequence = model_of term in
                  let slack = make_buffer_slack ty term in
                  let length = Sequences.make_length theory element sequence in
                  (match (ty, kind) with
                  | Types.Named { path; _ }, _ when Well_known.find_builtin_type path = Some Storage
                    ->
                      let capacity = make_buffer_capacity element term in
                      Theory.add_axiom theory (Logic.less_equal (Logic.int 0) capacity);
                      let saved = Logic.subtract (Logic.multiply (Logic.int 2) length) capacity in
                      Theory.define_term theory slack
                        (Logic.ite (Logic.greater_equal saved (Logic.int 0)) saved (Logic.int 0))
                  | _, Array -> Theory.define_term theory slack (Logic.int 0)
                  | _ ->
                      Theory.add_axiom theory
                        Logic.(
                          less_equal (int 0) slack &&& less_equal slack (multiply (int 2) length)));
                  let elements =
                    if has_potential theory (find_declared_element declared ~erased:element) then
                      sum_element_potentials theory element sequence
                    else Costs.zero
                  in
                  Theory.define_term theory held (Logic.add slack elements)
              | None -> ())
          | _, Some shape -> (
              try
                let declared_potential = compute_declared_potential theory ty term in
                let parts =
                  choose_by_variant ty term shape
                    (compute_parts_potential theory ~bound ~seen declared term)
                in
                Theory.define_term theory held (Logic.add declared_potential parts)
              with Env.Unsupported _ -> ())
          | _ -> ());
    match (find_potential_clause env ty, Encoding.find_constructors env ty) with
    | None, Some [ (None, fields) ] -> (
        try compute_parts_potential theory ~bound ~seen declared term (None, fields)
        with Env.Unsupported _ -> held)
    | _ -> held

and compute_parts_potential theory ~bound ~seen declared term (variant, fields) =
  let env = Theory.env theory in
  let ty = Types.erase_views declared in
  let declared_fields = Option.value ~default:[] (Encoding.find_declared_fields env declared) in
  List.fold_left
    (fun total (field, erased_field_type) ->
      let field_type =
        Option.value ~default:erased_field_type (List.assoc_opt (variant, field) declared_fields)
      in
      if has_potential theory field_type then
        let part = Encoding.select_field env ty variant field term in
        Logic.add total
          (if List.exists (Types.equal field_type) (declared :: seen) then
             make_held_potential field_type part
           else compute_potential theory ~bound ~seen:(declared :: seen) field_type part)
      else total)
    Costs.zero fields

let compute_elements_potential theory (declared : Types.ty) term =
  let env = Theory.env theory in
  let rec sum_elements ~enclosing (declared : Types.ty) term =
    if not (has_potential theory declared) then Costs.zero
    else
      let ty = Types.erase_views declared in
      match Encoding.find_constructors env ty with
      | Some shape -> (
          let declared_fields =
            Option.value ~default:[] (Encoding.find_declared_fields env declared)
          in
          let sum_fields (variant, fields) =
            List.fold_left
              (fun total (field, erased_field_type) ->
                let field_type =
                  Option.value ~default:erased_field_type
                    (List.assoc_opt (variant, field) declared_fields)
                in
                if List.exists (Types.equal field_type) (declared :: enclosing) then total
                else
                  Logic.add total
                    (sum_elements ~enclosing:(declared :: enclosing) field_type
                       (Encoding.select_field env ty variant field term)))
              Costs.zero fields
          in
          try choose_by_variant ty term shape sum_fields with Env.Unsupported _ -> Costs.zero)
      | None -> (
          match (find_potential_clause env ty, find_buffer theory ty) with
          | None, Some { element; model_of; _ }
            when has_potential theory (find_declared_element declared ~erased:element) ->
              sum_element_potentials theory element (model_of term)
          | _ -> Costs.zero)
  in
  sum_elements ~enclosing:[] declared term

let compute_arguments_potential_change theory arguments ~changed =
  List.fold_left
    (fun total (position, mode, declared_type, term) ->
      match mode with
      | Language.Mode.Mut -> (
          match List.assoc_opt position changed with
          | Some later ->
              Logic.add total
                (Logic.subtract
                   (compute_potential theory declared_type later)
                   (compute_potential theory declared_type term))
          | None -> total)
      | Own -> Logic.subtract total (compute_potential theory declared_type term)
      | Read -> total)
    Costs.zero arguments

let compute_call_potential_change theory arguments ~changed ~result_type ~result =
  Logic.add
    (compute_arguments_potential_change theory arguments ~changed)
    (compute_potential theory result_type result)

let assume_element_potential_change theory (sequence : Types.ty) ~before ~after ~replaced ~written =
  match find_buffer theory sequence with
  | Some { element; model_of; _ } -> (
      try
        if has_potential theory element then
          let sum term = sum_element_potentials theory element (model_of term) in
          Vc.assume
            (Logic.equal (sum after)
               (Logic.add
                  (Logic.subtract (sum before) (compute_potential theory element replaced))
                  (compute_potential theory element written)))
        else []
      with Env.Unsupported _ -> [])
  | None -> []

let keeps_potential : Intrinsic.operation -> bool = function
  | Scalar _ | Lend _
  | Buffer
      ( Storage_swap | Compare_bytes | Find_byte | Storage_length | Storage_capacity | Storage_range
      | Storage_as | Storage_model | Array_model | Storage_address )
  | Runtime
      ( Crash | Handle_from | Handle_descriptor | Run_test | Report_tests_to | Live_blocks
      | Environment_entry | Coroutine_resume | Coroutine_suspend | Holds_invariant | Shared_key
      | System_is_os _ | System_is_architecture _ | Libc_number _ ) ->
      true
  | Buffer
      ( Storage_empty | Storage_with_capacity | Storage_set_capacity | Storage_lengthen
      | Storage_shorten | Storage_push | Storage_pop | Storage_insert | Storage_remove
      | Storage_from_array | Array_from_storage )
  | Runtime (Handle_release | Coroutine_start | Tasks_spawn | Shared_new | Shared_update | Libc _)
    ->
      false
