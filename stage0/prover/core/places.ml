type pending_write = {
  inv_assumes : Logic.term list;
  inv_checks : Check.t list;
  commit_assumes : Logic.term list;
  valid_roots : (Types.ty * Logic.term) list;
}

let empty_pending_write =
  { inv_assumes = []; inv_checks = []; commit_assumes = []; valid_roots = [] }

let combine_pending_writes writes =
  {
    inv_assumes = List.concat_map (fun write -> write.inv_assumes) writes;
    inv_checks = List.concat_map (fun write -> write.inv_checks) writes;
    commit_assumes = List.concat_map (fun write -> write.commit_assumes) writes;
    valid_roots = List.concat_map (fun write -> write.valid_roots) writes;
  }

let guard_pending_write cond pending =
  {
    inv_assumes = List.map (Check.imply cond) pending.inv_assumes;
    inv_checks =
      List.map
        (fun (check : Check.t) -> { check with goal = Check.imply cond check.goal })
        pending.inv_checks;
    commit_assumes = List.map (Check.imply cond) pending.commit_assumes;
    valid_roots = [];
  }

let finalize_write (state : State.t) pending =
  State.assumes state pending.inv_assumes;
  State.asserts state pending.inv_checks;
  State.assumes state pending.commit_assumes;
  List.fold_left
    (fun current (ty, term) -> State.note_valid current ty term)
    state pending.valid_roots

let resolve_aliases (state : State.t) (place : Mir.place) =
  let rec resolve seen (place : Mir.place) =
    match place.root with
    | Local local -> (
        let key = Locals.make_key state.infos local in
        if List.mem key seen then [ (Logic.Boolean true, place) ]
        else
          match Locals.find_opt key state.aliases with
          | Some bound ->
              List.concat_map
                (fun (bound_on, bound_place) ->
                  List.map
                    (fun (cond, (resolved : Mir.place)) ->
                      ( Logic.( &&& ) bound_on cond,
                        { resolved with projections = resolved.projections @ place.projections } ))
                    (resolve (key :: seen) bound_place))
                bound
          | None -> [ (Logic.Boolean true, place) ])
    | Constant _ | Literal _ -> [ (Logic.Boolean true, place) ]
  in
  resolve [] place

let find_operand_origin : Mir.operand -> Core.origin option = function
  | Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ } -> Some origin
  | Immediate _ -> None

let should_track_accesses (state : State.t) =
  (not state.is_ghost)
  && (not (State.is_spec state))
  && Env.is_home state.env state.source
  && state.env.lookups.list_must_be_disjoint state.source.key <> []

let resolve_range_stop env base_type current start_term = function
  | Some stop_term -> stop_term
  | None -> (
      match Sequences.model_of env base_type current with
      | Some (elem, model) -> Sequences.make_length elem model
      | None -> start_term)

let rec read_root (state : State.t) ~emit_checks = function
  | Mir.Local local -> (
      match Locals.find_opt (Locals.make_key state.infos local) state.locals with
      | Some term -> (state, term)
      | None ->
          let kind =
            match state.infos.(local).kind with
            | Source { local = Self; _ } -> "self"
            | Source { local = src; _ } -> Option.value (Mir.find_local_name src) ~default:"unnamed"
            | Temporary -> Printf.sprintf "temporary#%d" local
            | Lent _ -> Printf.sprintf "lent#%d" local
          in
          Env.raise_bug "`%s` reads an unbound local `%s`"
            (Resolve.Names.show_key state.source.key)
            kind)
  | Constant { path; substitution = const_sub } ->
      let combined = Types.substitute_substitution state.substitution const_sub in
      let term, assumes, notes =
        Arithmetic_theory.constant_term state.env (State.symbols state) path combined
      in
      if emit_checks then (
        State.notes state notes;
        State.assumes state assumes);
      (state, term)
  | Literal { value; type_ } ->
      let ty = Encoding.substitute_type state.env state.substitution type_ in
      let term, assumes = Sequences.eval_literal state.env (State.symbols state) value ty in
      if emit_checks then (
        State.assumes state assumes;
        (State.note_valid state ty term, term))
      else (state, term)

and walk_resolved (state : State.t) ~record_accesses ~guard ~emit_checks (place : Mir.place) =
  let env = state.env and symbols = State.symbols state in
  let state, root_term = read_root state ~emit_checks place.root in
  let _, state, term =
    List.fold_left
      (fun (prefix, current_state, current) (projection : Mir.projection) ->
        let base_type =
          Encoding.compute_place_type env state.substitution state.infos
            { place with projections = prefix }
        in
        let next_prefix = prefix @ [ projection ] in
        match projection with
        | Field field | Variant_field { field; _ } ->
            if Encoding.find_constructors env base_type = None then
              Env.raise_unsupported Whole_definition (Hidden_field_of base_type);
            let variant =
              match projection with Variant_field { variant; _ } -> Some variant | _ -> None
            in
            let selected = Encoding.select_field env base_type variant field current in
            (if emit_checks then
               let field_type =
                 Encoding.compute_place_type env state.substitution state.infos
                   { place with projections = next_prefix }
               in
               State.assume current_state (Encoding.make_in_range field_type selected));
            (next_prefix, current_state, selected)
        | Element { node; index; origin; _ } ->
            let idx_term = read_index current_state ~emit_checks index in
            let ev =
              Sequences.read_element env ~source:state.source ~origin ~is_ghost:(not emit_checks)
                base_type current idx_term
            in
            if emit_checks then State.emit_evaluated current_state ev;
            let current_state =
              if record_accesses then
                State.note_element_access current_state ~node ~origin ~guard (State.Single idx_term)
              else current_state
            in
            (next_prefix, current_state, ev.term)
        | Range { node; start; stop; origin; _ } ->
            let start_term = read_index current_state ~emit_checks start in
            let stop_opt = Option.map (read_index current_state ~emit_checks) stop in
            let ev =
              Sequences.read_range env symbols ~source:state.source ~origin
                ~is_ghost:(not emit_checks) base_type current start_term stop_opt
            in
            if emit_checks then State.emit_evaluated current_state ev;
            let current_state =
              if record_accesses then
                let resolved_stop = resolve_range_stop env base_type current start_term stop_opt in
                State.note_element_access current_state ~node ~origin ~guard
                  (State.Slice { start = start_term; stop = resolved_stop })
              else current_state
            in
            (next_prefix, current_state, ev.term))
      ([], state, root_term) place.projections
  in
  (state, term)

and read_index current_state ~emit_checks op =
  snd
    (read_operand_inner current_state ~record_accesses:false ~emit_checks ~allow_callback:false op)

and read_place_inner (state : State.t) ~record_accesses ~emit_checks ~allow_callback
    (place : Mir.place) =
  let track = record_accesses && should_track_accesses state in
  let walk_guarded current_state guard resolved =
    let guarded = if emit_checks then State.restrict current_state guard else current_state in
    let next, term = walk_resolved guarded ~record_accesses:track ~guard ~emit_checks resolved in
    ({ next with condition = current_state.condition }, term)
  in
  let state, term =
    if State.is_spec state then
      walk_resolved state ~record_accesses:false ~guard:(Logic.Boolean true) ~emit_checks place
    else
      match List.rev (resolve_aliases state place) with
      | [] -> Env.raise_bug "a place with no alias resolution"
      | [ (guard, resolved) ] -> walk_guarded state guard resolved
      | (last_guard, last) :: earlier ->
          let state, last_term = walk_guarded state last_guard last in
          List.fold_left
            (fun (current_state, acc) (cond, resolved) ->
              let current_state, term = walk_guarded current_state cond resolved in
              (current_state, Logic.ite cond term acc))
            (state, last_term) earlier
  in
  if emit_checks && (not allow_callback) && not (State.is_spec state) then
    state.hooks.check_escaping_callback state term;
  (state, term)

and read_operand_inner (state : State.t) ~record_accesses ~emit_checks ~allow_callback = function
  | Mir.Use { place; _ } | Borrow { place; _ } | Take { place; _ } ->
      read_place_inner state ~record_accesses ~emit_checks ~allow_callback place
  | Immediate { value; type_ } ->
      let ty = Encoding.substitute_type state.env state.substitution type_ in
      let term =
        match value with
        | Unit -> Logic.Apply (Logic.Symbol.Unit, [])
        | Integer number -> Logic.Integer number
        | Boolean truth -> Logic.Boolean truth
        | Float number -> (
            match Encoding.find_float_format ty with
            | Some format -> Operations.make_float_literal format number
            | None -> Env.raise_unsupported Whole_definition Float_literal_without_type)
      in
      (state, term)

let read_place ?(allow_callback = false) state place =
  snd (read_place_inner state ~record_accesses:false ~emit_checks:true ~allow_callback place)

let read_place_pure state place =
  snd (read_place_inner state ~record_accesses:false ~emit_checks:false ~allow_callback:true place)

let read_operand ?(allow_callback = false) state op =
  snd (read_operand_inner state ~record_accesses:false ~emit_checks:true ~allow_callback op)

let read_operand_pure state op =
  snd (read_operand_inner state ~record_accesses:false ~emit_checks:false ~allow_callback:true op)

let read_operand_recording ?(allow_callback = false) state op =
  read_operand_inner state ~record_accesses:true ~emit_checks:true ~allow_callback op

let record_place_accesses (state : State.t) (place : Mir.place) =
  if not (should_track_accesses state) then state
  else
    List.fold_left
      (fun current_state (guard, resolved) ->
        fst (walk_resolved current_state ~record_accesses:true ~guard ~emit_checks:false resolved))
      state (resolve_aliases state place)

let expand_validity (state : State.t) ~includes_ranges ~deep ty term =
  Validity_theory.expand_validity state.env ~eval_formula:(State.eval_theory_formula state)
    ~validating:[] ~includes_invariants:true ~includes_ranges ~deep ~binders:[] ty term

let write_resolved_staged (state : State.t) (place : Mir.place) (value : Logic.term) :
    State.t * pending_write =
  let env = state.env and symbols = State.symbols state in
  let local =
    match place.root with
    | Local local -> local
    | Constant _ | Literal _ -> Env.raise_unsupported Whole_definition Constant_assignment
  in
  let key = Locals.make_key state.infos local in
  let root_ty = Encoding.substitute_type env state.substitution state.infos.(local).type_ in
  match place.projections with
  | [] -> (State.bind state key root_ty value, empty_pending_write)
  | projections ->
      let rec rebuild prefix current = function
        | [] -> ([], [], [], value, [])
        | (projection : Mir.projection) :: rest -> (
            let base_type =
              Encoding.compute_place_type env state.substitution state.infos
                { place with projections = prefix }
            in
            let next_prefix = prefix @ [ projection ] in
            match projection with
            | Field field | Variant_field { field; _ } ->
                let variant =
                  match projection with Variant_field { variant; _ } -> Some variant | _ -> None
                in
                let inv_assumes, inv_checks, commit_assumes, after, accesses =
                  rebuild next_prefix
                    (Encoding.select_field env base_type variant field current)
                    rest
                in
                ( inv_assumes,
                  inv_checks,
                  commit_assumes,
                  Encoding.replace_field env base_type variant field current after,
                  accesses )
            | Element { node; index; origin; _ } ->
                let idx_term = read_operand state index in
                let read_ev =
                  Sequences.read_element env ~source:state.source ~origin ~is_ghost:true
                    ~assume_valid:(not (State.is_spec state))
                    base_type current idx_term
                in
                State.assumes state read_ev.assumptions;
                let inv_assumes, inv_checks, commit_assumes, after, accesses =
                  rebuild next_prefix read_ev.term rest
                in
                let elem_inv_assumes, elem_inv_checks =
                  if rest = [] then ([], [])
                  else
                    let elem_ty =
                      Encoding.compute_place_type env state.substitution state.infos
                        { root = place.root; projections = next_prefix }
                    in
                    if State.is_known_valid state elem_ty after then ([], [])
                    else
                      let goal, assumes =
                        expand_validity state ~includes_ranges:false ~deep:true elem_ty after
                      in
                      match goal with
                      | Logic.Boolean true -> ([], [])
                      | _ ->
                          ( assumes,
                            [
                              Check.make
                                (Env.locate env state.source origin)
                                (Invariant_may_fail { type_ = elem_ty; moment = Element_changed })
                                goal;
                            ] )
                in
                let write_ev =
                  Sequences.write_element env symbols ~source:state.source ~origin base_type current
                    idx_term after
                in
                State.asserts state write_ev.bounds_checks;
                State.assumes state write_ev.frame_assumptions;
                let potential_assumes =
                  if
                    List.exists
                      (fun ((counter : Costs.counter), _) -> counter.amortized)
                      state.costs.spent
                  then
                    Potentials.assume_element_potential_change env symbols base_type ~before:current
                      ~after:write_ev.term ~replaced:read_ev.term ~written:after
                  else []
                in
                let write_inv = if rest = [] then write_ev.invariant_checks else [] in
                ( inv_assumes @ elem_inv_assumes,
                  inv_checks @ elem_inv_checks @ write_inv,
                  commit_assumes @ write_ev.commit_assumptions @ potential_assumes,
                  write_ev.term,
                  (node, origin, State.Single idx_term) :: accesses )
            | Range { node; start; stop; origin; _ } ->
                let start_term = read_operand state start in
                let stop_opt = Option.map (read_operand state) stop in
                let read_ev =
                  Sequences.read_range env symbols ~source:state.source ~origin ~is_ghost:true
                    base_type current start_term stop_opt
                in
                State.assumes state read_ev.assumptions;
                let inv_assumes, inv_checks, commit_assumes, after, accesses =
                  rebuild next_prefix read_ev.term rest
                in
                let write_ev =
                  Sequences.write_range env symbols ~source:state.source ~origin base_type current
                    start_term stop_opt after
                in
                State.emit_evaluated state write_ev;
                let resolved_stop = resolve_range_stop env base_type current start_term stop_opt in
                ( inv_assumes,
                  inv_checks,
                  commit_assumes,
                  write_ev.term,
                  (node, origin, State.Slice { start = start_term; stop = resolved_stop })
                  :: accesses ))
      in
      let _, current = read_root state ~emit_checks:false place.root in
      let inv_assumes, inv_checks, commit_assumes, updated, accesses =
        rebuild [] current projections
      in
      let state =
        List.fold_left
          (fun current_state (node, origin, region) ->
            State.note_element_access current_state ~node ~origin region)
          state accesses
      in
      let state = State.bind (State.mark_changed state local) key root_ty updated in
      let valid_roots =
        match projections with Element _ :: _ -> [ (root_ty, updated) ] | _ -> []
      in
      (state, { inv_assumes; inv_checks; commit_assumes; valid_roots })

let write_place_staged (state : State.t) (place : Mir.place) (value : Logic.term) :
    State.t * pending_write =
  let env = state.env in
  let alternatives = resolve_aliases state place in
  let after_state, pending =
    match alternatives with
    | [ (_, resolved) ] -> write_resolved_staged state resolved value
    | alternatives ->
        let final_state, pendings =
          List.fold_left
            (fun (current, acc) (cond, resolved) ->
              let next, pending =
                write_resolved_staged (State.restrict current cond) resolved value
              in
              ( State.merge ~merged_condition:current.condition ~condition:cond next current,
                guard_pending_write cond pending :: acc ))
            (state, []) alternatives
        in
        (final_state, combine_pending_writes (List.rev pendings))
  in
  let after_state =
    Charges.spend_enclosing_change ~before:state ~after:after_state alternatives
      ~place_type:(fun _ prefix ->
        Encoding.compute_place_type env state.substitution state.infos prefix)
      ~read:read_place_pure
  in
  (after_state, pending)

let write_place state place value =
  let state, pending = write_place_staged state place value in
  finalize_write state pending

let lower_rvalue ?(allow_callback = false) (state : State.t) (value : Mir.rvalue) ~origin
    ~result_type =
  let env = state.env and symbols = State.symbols state in
  let location = Env.locate env state.source origin in
  let is_spec = State.is_spec state in
  let read op = read_operand state op in
  match value with
  | Compare { comparison; left; right } ->
      let left_ty =
        Encoding.substitute_type env state.substitution (Mir.extract_operand_type left)
      in
      (state, Operations.compare_terms left_ty comparison (read left) (read right))
  | Not inner -> (state, Logic.not_ (read inner))
  | Is_variant { place; variant } ->
      let ty = Encoding.compute_place_type env state.substitution state.infos place in
      if Encoding.find_constructors env ty = None then
        Env.raise_unsupported location (Hidden_variant_of ty);
      (state, Logic.Is (Encoding.make_constructor_symbol ty (Some variant), read_place state place))
  | Value_parameter parameter ->
      let rec resolve (value : Types.value) =
        match value with
        | Known number -> Logic.Integer number
        | Value_parameter param -> (
            match Types.find_argument param state.substitution with
            | Some (Types.Value argument) when argument <> Value_parameter param -> resolve argument
            | _ ->
                Logic.Symbol (Logic.Symbol.Generic_value { owner = param.owner; name = param.name })
            )
        | Value_variable _ -> Env.raise_unsupported Whole_definition Unsolved_size
        | Value_error _ -> Env.raise_bug "a value parameter with an error"
      in
      (state, resolve (Value_parameter parameter))
  | Convert { conversion = Widen; value; _ } -> (state, read_operand ~allow_callback state value)
  | Convert { conversion = To_integer | To_view; value; _ } -> (state, read value)
  | Convert { conversion = From_integer; value; _ } ->
      let ev =
        Operations.convert_from_integer ~is_spec env ~source:state.source ~origin result_type
          (read value)
      in
      State.emit_evaluated state ev;
      (state, ev.term)
  | Operation { operation; operands; type_arguments } ->
      let types =
        match
          List.filter_map
            (function
              | Types.Type ty -> Some (Encoding.substitute_type env state.substitution ty)
              | _ -> None)
            type_arguments
        with
        | [] -> [ result_type ]
        | types -> types
      in
      let res =
        Operations.eval_primitive ~is_spec env symbols ~source:state.source ~origin operation types
          (List.map read operands) ~arguments:(List.map find_operand_origin operands)
          ~fallback:(fun () ->
            Symbols.fresh symbols
              (if is_spec then "spec_op" else "result")
              (Encoding.sort_of result_type))
      in
      State.emit_evaluated state res;
      (state, res.term)
  | Construct { variant; fields; type_ } ->
      let ty = Encoding.substitute_type env state.substitution type_ in
      if Types.equal ty Types.unit then (state, Logic.Apply (Logic.Symbol.Unit, []))
      else
        let field_terms = List.map (fun (name, op) -> (name, read op)) fields in
        let built, shaped_fields =
          match Encoding.find_constructors env ty with
          | Some shape ->
              let shaped = Option.value (List.assoc_opt variant shape) ~default:[] in
              let args =
                List.map
                  (fun (name, _) ->
                    match List.assoc_opt name field_terms with
                    | Some term -> term
                    | None ->
                        Env.raise_bug "a construction of %s without its field %s" (Types.show ty)
                          name)
                  shaped
              in
              (Logic.Apply (Encoding.make_constructor_symbol ty variant, args), Some shaped)
          | None -> (Symbols.fresh symbols "built" (Encoding.sort_of ty), None)
        in
        if is_spec then (state, built)
        else
          let fields_known_valid =
            match shaped_fields with
            | Some shaped ->
                List.for_all
                  (fun (name, field_ty) ->
                    (not (Contracts.has_deep_validity env field_ty))
                    ||
                    match List.assoc_opt name field_terms with
                    | Some term -> State.is_known_valid state field_ty term
                    | None -> false)
                  shaped
            | None -> false
          in
          let goal, assumes = expand_validity state ~includes_ranges:false ~deep:false ty built in
          let valid_fact =
            if fields_known_valid then [ Validity_theory.make_valid_term env ty built ] else []
          in
          State.assumes state assumes;
          if goal <> Logic.Boolean true then
            State.assert_ state
              (Check.make ~assumed:valid_fact location
                 (Invariant_may_fail { type_ = ty; moment = Built_here })
                 goal)
          else State.assumes state valid_fact;
          let state = if fields_known_valid then State.note_valid state ty built else state in
          let state =
            Charges.spend_declared_potential (Charges.spend_construction state ty variant) ty built
          in
          (state, built)
  | Array elements ->
      let term, assumes = Sequences.build_array env symbols result_type (List.map read elements) in
      State.assumes state assumes;
      (state, term)
  | Function_value { path; instantiation; _ } ->
      let type_arguments =
        List.map
          (function
            | Types.Type ty -> Types.Type (Encoding.substitute_type env state.substitution ty)
            | other -> other)
          instantiation.type_arguments
      in
      let fn_val_sym = Logic.Symbol.Function_value { callee = path; type_arguments } in
      Symbols.declare symbols (Logic.Constant (fn_val_sym, Encoding.sort_of result_type));
      (state, Logic.Symbol fn_val_sym)
  | Operand operand ->
      if is_spec then (state, read operand)
      else read_operand_recording ~allow_callback state operand
  | Copy copied_operand ->
      let state, term =
        if is_spec then (state, read copied_operand)
        else read_operand_recording state copied_operand
      in
      let declared =
        Encoding.substitute_declared_type env state.substitution
          (Mir.extract_operand_type copied_operand)
      in
      let literal =
        match copied_operand with
        | Borrow { place = { root = Literal { value; _ }; projections = [] }; _ } -> Some value
        | _ -> None
      in
      let state = Charges.spend_copy ?literal state ~declared term in
      (state, term)
  | Specification Result -> (
      match Option.bind state.spec (fun spec -> spec.result) with
      | Some result -> (state, result)
      | None ->
          Env.raise_bug "`%s` reads `result` outside an `ensures`"
            (Resolve.Names.show_key state.source.key))
  | Specification (Entry local) -> (
      match Locals.find_opt (Locals.make_key state.infos local) state.old_locals with
      | Some term -> (state, term)
      | None ->
          Env.raise_bug "`%s` reads the entry value of an unbound local"
            (Resolve.Names.show_key state.source.key))
  | Specification (Identical (first, second)) ->
      let left = read first and right = read second in
      (if not (State.is_in_axiom state) then
         let first_ty =
           Encoding.substitute_type env state.substitution (Mir.extract_operand_type first)
         in
         Option.iter
           (fun elem ->
             State.assume state (Sequence_theory.make_extensionality symbols elem left right))
           (Encoding.find_sequence_type_element first_ty));
      (state, Logic.equal left right)
  | Specification (Applied { function_; arguments; unconverted }) -> (
      let values = List.map read arguments in
      match (function_, values, unconverted) with
      | Log, [ arg ], [ unconverted_ty ] ->
          let ty = Encoding.substitute_type env state.substitution unconverted_ty in
          let log = Encoding.make_log_term arg in
          Option.iter
            (fun (_, high) ->
              State.assume state
                Logic.(less_equal arg (Integer high) ==> less_equal log (int (Z.numbits high))))
            (Encoding.find_bounds ty);
          (state, log)
      | Power, [ base; exponent ], _ -> (state, Encoding.make_power_term base exponent)
      | Callback_cost metric, [ fn_term ], _ ->
          let fn_ty =
            Encoding.substitute_type env state.substitution
              (Mir.extract_operand_type (List.hd arguments))
          in
          (state, Method_costs.make_callback_cost metric fn_ty fn_term)
      | Callback_ensures, _ :: _, _ ->
          let sorts =
            List.map
              (fun op ->
                Encoding.sort_of
                  (Encoding.substitute_type env state.substitution (Mir.extract_operand_type op)))
              arguments
          in
          (state, Logic.Apply (Logic.Symbol.Callback_ensures sorts, values))
      | _ -> Env.raise_unsupported location Specification_function)
  | Specification Visited -> (
      match state.visited with
      | Some visited -> (state, visited)
      | None ->
          Env.raise_bug "`%s` reads `visited` outside a `for` loop"
            (Resolve.Names.show_key state.source.key))
  | Specification (Map entries) ->
      let evaluated_entries =
        List.map
          (fun (key_op, val_op) ->
            (read key_op, read val_op, Option.value (find_operand_origin key_op) ~default:origin))
          entries
      in
      let ev =
        Sequences.eval_map env symbols ~source:state.source ~origin result_type evaluated_entries
      in
      State.emit_evaluated state ev;
      (state, ev.term)
  | Specification Final_result -> (
      match Option.bind state.spec (fun spec -> spec.final_result) with
      | Some final -> (state, final)
      | None ->
          Env.raise_bug "`%s` reads `final(result)` outside a lending `ensures`"
            (Resolve.Names.show_key state.source.key))
  | Specification (Method_cost { metric; method_ }) ->
      let callee =
        Callee.resolve env state.substitution method_ ~lends:None ~uses:Types.no_capabilities
      in
      (state, Method_costs.compute_method_cost metric callee)
  | Lambda _ -> Env.raise_unsupported location Unreadable_function_value
  | Specification (Quantified _) -> Env.raise_unsupported location Specification_function

let rec is_prefix_of prefix full =
  match (prefix, full) with
  | [], _ -> true
  | x :: xs, y :: ys -> x = y && is_prefix_of xs ys
  | _ :: _, [] -> false

let collapse_modified_parts parts =
  let grouped =
    List.fold_left
      (fun acc (key, fields) ->
        match List.assoc_opt key acc with
        | Some existing -> (key, fields :: existing) :: List.remove_assoc key acc
        | None -> (key, [ fields ]) :: acc)
      [] parts
  in
  List.concat_map
    (fun (key, field_lists) ->
      let unique = List.sort_uniq compare field_lists in
      List.filter_map
        (fun candidate ->
          if List.exists (fun other -> other <> candidate && is_prefix_of other candidate) unique
          then None
          else Some (key, candidate))
        unique)
    (List.rev grouped)

let collect_modified_parts (state : State.t) (blocks : Mir.block list) =
  let env = state.env in
  let local_aliases = ref state.aliases in
  let add_alias key place =
    let existing = Option.value (Locals.find_opt key !local_aliases) ~default:[] in
    if not (List.exists (fun (_, existing_place) -> existing_place = place) existing) then
      local_aliases := Locals.add key ((Logic.Boolean true, place) :: existing) !local_aliases
  in
  List.iter
    (fun (lend : State.active_lend) ->
      match lend.target with
      | Storage_element { storage_place; _ } -> add_alias lend.part_key storage_place
      | Contract_call { passed_args; _ } ->
          List.iter
            (fun (arg : State.passed_arg) ->
              if arg.mode = Language.Mode.Mut then Option.iter (add_alias lend.part_key) arg.place)
            passed_args)
    state.active_lends;
  let uses_provided_mut = ref false in
  List.iter
    (Mir.iter_run_block (fun (stmt : Mir.statement) ->
         match stmt.kind with
         | Basic
             (Assign
                {
                  target = { root = Local local; projections = [] };
                  value = Operand (Borrow { place; mode = Mut; _ });
                }) ->
             add_alias (Locals.make_key state.infos local) place
         | Basic (Lend { part; call }) ->
             if call.callee.uses <> Types.no_capabilities then uses_provided_mut := true;
             let part_key = Locals.make_key state.infos part in
             List.iter
               (fun (arg : Mir.argument) ->
                 if arg.mode = Language.Mode.Mut then
                   match arg.value with
                   | Borrow { place; _ } | Use { place; _ } | Take { place; _ } ->
                       add_alias part_key place
                   | Immediate _ -> ())
               call.arguments
         | Basic (Call { call; _ }) when call.callee.uses <> Types.no_capabilities ->
             uses_provided_mut := true
         | Fork _ -> uses_provided_mut := true
         | _ -> ()))
    blocks;
  let alias_state = { state with aliases = !local_aliases } in
  let parts = ref [] in
  let add_part key fields =
    if not (List.mem (key, fields) !parts) then parts := (key, fields) :: !parts
  in
  let add_place (place : Mir.place) =
    List.iter
      (fun (_, (resolved : Mir.place)) ->
        match resolved.root with
        | Local root ->
            add_part
              (Locals.make_key state.infos root)
              (Mir.list_leading_fields resolved.projections)
        | Constant _ | Literal _ -> ())
      (resolve_aliases alias_state place);
    match place.root with
    | Local local ->
        add_part (Locals.make_key state.infos local) (Mir.list_leading_fields place.projections)
    | Constant _ | Literal _ -> ()
  in
  let list_modified =
    Mir.list_callee_modified_parts ~read_signature:(Env.read_signature env) env.lookups.interface
      state.substitution
  in
  List.iter
    (fun (changed : Mir.changed) -> add_place changed.place)
    (Mir.list_changed_places ~include_borrows:false ~list_modified blocks);
  if !uses_provided_mut then List.iter add_place state.provided_mut;
  collapse_modified_parts (List.rev !parts)

let describe_key : Locals.local -> Catalog.Prover.value = function
  | Core_local Self -> Self_value
  | Core_local local -> (
      match Mir.find_local_name local with Some name -> Named name | None -> Temporary)
  | Mir_local _ -> Temporary

let build_changed_parts (state : State.t) parts =
  let env = state.env in
  List.filter_map
    (fun (key, fields) ->
      let info_opt =
        Array.find_map
          (fun (info : Mir.local_info) ->
            match (key, info.kind) with
            | Locals.Core_local expected, Source { local; _ } when expected = local -> Some info
            | _ -> None)
          state.infos
      in
      let declared_opt =
        match (info_opt, Locals.find_opt key state.types) with
        | Some info, _ -> Some (Encoding.substitute_declared_type env state.substitution info.type_)
        | None, Some ty -> Some ty
        | None, None -> None
      in
      Option.map
        (fun declared_root_type ->
          {
            Loop_costs.root_key = key;
            declared_root_type;
            root_description = describe_key key;
            fields;
          })
        declared_opt)
    parts

let collect_preserved_invariants (state : State.t) parts =
  let env = state.env in
  List.filter_map
    (fun key ->
      match (Locals.find_opt key state.locals, Locals.find_opt key state.types) with
      | Some term, Some ty ->
          let valid = Validity_theory.make_valid_term env ty term in
          if valid = Logic.Boolean true then None
          else
            let valid_on_entry =
              if State.is_known_valid state ty term then Logic.Boolean true else valid
            in
            Some (key, ty, describe_key key, valid_on_entry)
      | _ -> None)
    (List.sort_uniq compare (List.map fst parts))

let assume_preserved_invariants (head_state : State.t) preserved =
  List.iter
    (fun (key, ty, _, valid_on_entry) ->
      Option.iter
        (fun term ->
          let goal, assumptions =
            expand_validity head_state ~includes_ranges:false ~deep:true ty term
          in
          if goal <> Logic.Boolean true then (
            State.assumes head_state assumptions;
            State.assume head_state (Logic.( ==> ) valid_on_entry goal)))
        (Locals.find_opt key head_state.locals))
    preserved

let assert_preserved_invariants (next_state : State.t) location preserved =
  List.iter
    (fun (key, ty, description, valid_on_entry) ->
      match Locals.find_opt key next_state.locals with
      | Some term when not (State.is_known_valid next_state ty term) ->
          let goal, assumptions =
            expand_validity next_state ~includes_ranges:false ~deep:true ty term
          in
          if goal <> Logic.Boolean true then (
            State.assumes next_state assumptions;
            State.assert_ next_state
              (Check.make location
                 (Preserved_invariant { type_ = ty; value = description })
                 (Logic.( ==> ) valid_on_entry goal)))
      | _ -> ())
    preserved
