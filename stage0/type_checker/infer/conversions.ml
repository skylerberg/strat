let read_head (state : State.state) ?default_at type_ =
  match State.normalize state type_ with
  | Types.Variable root ->
      Solver.solve_head state ?default_at root;
      State.normalize state type_
  | head -> head

let read_expected_head state type_ = read_head state type_

let read_actual_head state (value : Syntax.expression) type_ =
  read_head state ~default_at:(Written value.id) type_

let read_checked_head ~(check_expression : State.check_expression) state env
    (value : Syntax.expression) =
  read_actual_head state value (check_expression state env value)

let holds_view_for_owner (state : State.state) ~view ~owner =
  let is_copyable =
    State.decide_property state Interface.Properties.Copyable owner = Interface.Properties.Holds
  in
  let is_view_of_owner =
    match Types.find_viewed (State.normalize state view) with
    | Some viewed -> State.unify ~modulo_views:true state viewed owner
    | None -> false
  in
  (is_copyable && is_view_of_owner)
  ||
  let view_type = State.zonk state view and owner_type = State.zonk state owner in
  (not (Types.equal view_type owner_type)) && Types.equal (Types.erase_views view_type) owner_type

let convert_scalar_or_function (state : State.state) (env : State.env)
    ?(expression : Syntax.expression option) at ~is_argument ~is_read ~refuse ~actual ~expected
    ~actual_type ~wanted =
  match (actual_type, wanted, expression) with
  | Types.Never, _, _ -> Some (Tables.From_never, expected)
  | Types.Integer, _, Some _
    when is_argument && env.specification && State.is_within state wanted Types.integer_types ->
      Some (Tables.From_integer, expected)
  | _, Types.Integer, _
    when env.specification && State.is_within state actual_type Types.integer_types ->
      Some (Tables.To_integer, expected)
  | Types.Function actual_function, Types.Function wanted_function, _
    when not (Types.has_same_clauses actual_function wanted_function) ->
      let unlisted =
        Types.compute_missing_capabilities
          ~implies:
            (Interface.Impls.implies_condition state.lookups.interface
               ~list_bounds:(State.lookup_bounds state))
          ~required:actual_function.uses ~available:wanted_function.uses
      in
      let unknown =
        Types.has_unsolved_capabilities actual_function.uses
        || Types.has_unsolved_capabilities wanted_function.uses
      in
      let views_satisfied =
        Types.views_imply ~provided:actual_function.views ~required:wanted_function.views
        || not
             (Interface.Impls.may_be_view state.lookups.interface
                ~list_bounds:(State.lookup_bounds state) actual_function.return_type)
      in
      let proven =
        Types.costs_imply ~provided:actual_function.costs ~required:wanted_function.costs
        && Types.modifies_imply ~provided:actual_function.modifies
             ~required:wanted_function.modifies
        && views_satisfied
        && ((not actual_function.may_modify_captures) || wanted_function.may_modify_captures)
      in
      if
        Unify.unify state.unifier wanted
          (Types.Function
             {
               actual_function with
               uses = wanted_function.uses;
               costs = wanted_function.costs;
               modifies = wanted_function.modifies;
               views = wanted_function.views;
               may_modify_captures = wanted_function.may_modify_captures;
             })
        && (unlisted = Types.no_capabilities || unknown)
        && proven
      then begin
        if unlisted <> Types.no_capabilities then
          state.capability_constraints <-
            {
              subset = actual_function.uses;
              restriction = None;
              superset = wanted_function.uses;
              report_missing =
                (fun _ ->
                  Failures.report_mismatch state at
                    ~expected:(State.finalize_type state expected)
                    ~actual:(State.finalize_type state actual));
            }
            :: state.capability_constraints;
        Some (Tables.Function_widening, expected)
      end
      else refuse ()
  | _ ->
      if
        State.unify ~modulo_views:is_read ~ignores_views:(State.is_formula env) state wanted
          actual_type
      then None
      else refuse ()

let rec convert (state : State.state) (env : State.env) ?argument
    ?(expression : Syntax.expression option) at ~actual ~expected =
  let record_conversions conversions =
    match expression with
    | Some (written : Syntax.expression) ->
        state.tables.conversions.(written.id) <- state.tables.conversions.(written.id) @ conversions
    | None -> ()
  in
  let actual_type = read_head state ~default_at:at actual in
  let wanted = read_expected_head state expected in
  let is_read = argument = Some Language.Mode.Read in
  let is_mut = argument = Some Language.Mode.Mut in
  let is_explicit_mut_value =
    match expression with Some { kind = Mode (Mut, _); _ } -> true | _ -> false
  in
  match (Types.find_mut_inner actual_type, Types.find_mut_inner wanted) with
  | Some inner, None when is_mut ->
      convert state env ?argument ?expression at ~actual:inner ~expected
  | Some inner, None
    when not
           (match wanted with
           | Types.Variable _
             when argument = None || (argument = Some Language.Mode.Own && is_explicit_mut_value) ->
               true
           | _ -> false) ->
      record_conversions [ (Tables.Deref_mut, inner) ];
      convert state env ?argument ?expression at ~actual:inner ~expected
  | _ -> (
      let refuse () =
        let is_view_of_wanted () =
          match Types.find_viewed actual_type with
          | Some viewed -> State.unify ~modulo_views:true state viewed wanted
          | None -> false
        in
        if is_mut && is_view_of_wanted () then State.report state (View_passed_mut { at })
        else
          Failures.report_mismatch
            ~holds_view:
              (Option.is_some expression
              && holds_view_for_owner state ~view:actual_type ~owner:wanted)
            state at ~expected ~actual;
        None
      in
      let is_known : Types.ty -> bool = function
        | Variable _ | Error _ | Hole | Never -> false
        | Named _ | Parameter _ | Projection _ | Function _ | Tuple _ | Integer -> true
      in
      let find_list_of_array ~wanted_list =
        match Types.find_list_of_array actual_type with
        | Some list when Types.is_well_known List (read_expected_head state wanted_list) ->
            Some list
        | _ -> None
      in
      let is_wrapper_view () =
        is_known actual_type
        && (not (Types.is_view actual_type))
        && Unify.list_unknowns state.unifier wanted = []
        &&
        let normalized_actual = State.normalize state actual_type in
        let view = State.normalize state (Types.make_view normalized_actual) in
        (not (Types.equal view normalized_actual))
        && Types.equal (State.normalize state wanted) view
      in
      match Types.find_viewed wanted with
      | None when (not is_mut) && is_wrapper_view () ->
          record_conversions [ (Tables.To_view, expected) ]
      | Some viewed when (not is_mut) && is_known actual_type && not (Types.is_view actual_type)
        -> (
          match find_list_of_array ~wanted_list:viewed with
          | Some list ->
              if State.unify ~modulo_views:true state viewed list then
                record_conversions [ (Tables.Array_as_list, list); (Tables.To_view, expected) ]
              else ignore (refuse ())
          | None ->
              if State.unify ~modulo_views:true state viewed actual_type then
                record_conversions [ (Tables.To_view, expected) ]
              else ignore (refuse ()))
      | _ -> (
          match
            match argument with
            | Some (Read | Mut) -> find_list_of_array ~wanted_list:wanted
            | Some Own | None -> None
          with
          | Some list ->
              if State.unify ~modulo_views:is_read state wanted list then
                record_conversions [ (Tables.Array_as_list, expected) ]
              else ignore (refuse ())
          | None ->
              record_conversions
                (Option.to_list
                   (convert_scalar_or_function state env ?expression at
                      ~is_argument:(Option.is_some argument) ~is_read ~refuse ~actual ~expected
                      ~actual_type ~wanted))))

let coerce state env ?argument (value : Syntax.expression) ~actual ~expected =
  convert state env ?argument ~expression:value (Written value.id) ~actual ~expected

let check_against_type ~(check_expression : State.check_expression) state env
    (value : Syntax.expression) expected =
  let actual = check_expression state env ~expected value in
  coerce state env value ~actual ~expected
