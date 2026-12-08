type mutation = Catalog.Inference.mutation = Assignment | Passed_mut
type immutable = Read_only of string | Captured of string | Not_a_place

let find_mode_keyword (state : State.state) (value : Syntax.expression) =
  match value.kind with
  | Mode (mode, operand) ->
      Some (mode, operand, Places.classify_keyword_operand state.resolved state.tables operand)
  | _ -> None

let find_capturing_lambda (state : State.state) declaration =
  match state.lambdas with
  | lambda :: _ when not (State.contains state ~outer:lambda.id ~inner:declaration) -> Some lambda
  | _ -> None

let find_immutable_name state (name : Syntax.name) =
  match State.find_target state name with
  | Some (Local id) -> (
      match (find_capturing_lambda state id, Hashtbl.find_opt state.locals id) with
      | Some lambda, Some local when List.mem id lambda.State.modified ->
          if Types.may_modify_captures (State.normalize state local.type_) then
            Some (Read_only name.text)
          else None
      | Some _, _ -> Some (Captured name.text)
      | None, Some local ->
          if local.binding = Var || local.mode = Mut then None else Some (Read_only name.text)
      | None, None -> None)
  | Some (Definition _ | Law_parameter _) -> Some (Read_only name.text)
  | Some (Value_parameter _ | Variant _ | Type_parameter _ | Capability_parameter _ | Module _) ->
      Some Not_a_place
  | Some
      ( Binding | Field _ | Result_value | Old | Identical | Visited | Final
      | Specification_function _ )
  | None ->
      None

let find_immutable_self (state : State.state) (env : State.env) : immutable option =
  match state.lambdas with
  | lambda :: _ when List.mem state.definition.id lambda.State.modified -> None
  | _ :: _ -> Some (Captured "self")
  | [] -> if env.self_mode = Language.Mode.Mut then None else Some (Read_only "self")

let rec find_immutable state (env : State.env) (value : Syntax.expression) : immutable option =
  match value.kind with
  | Name name -> find_immutable_name state name
  | Member (_, name) when Option.is_some (State.find_target state name) ->
      find_immutable_name state name
  | Self_value -> find_immutable_self state env
  | Member (base, _) | Bracket (base, _) | Parenthesized base -> find_immutable state env base
  | Mode (Mut, inner) when Option.is_some (Places.find_keyword_operation inner) ->
      find_immutable state env inner
  | Call _ ->
      if Places.is_mut_borrow state.State.resolved state.State.tables value then None
      else Some Not_a_place
  | _ -> Some Not_a_place

let rec find_index_view (state : State.state) (value : Syntax.expression) =
  match (value.kind, Tables.find_call state.tables value.id) with
  | Parenthesized inner, _ -> find_index_view state inner
  | Bracket _, Some { callee = Trait_method { trait; name; self_type; _ }; _ }
    when Well_known.is_method Index_at (Method { owner = trait.trait; name }) ->
      Some (self_type, trait)
  | _ -> None

let read_mutated_type state (value : Syntax.expression) type_ =
  match find_index_view state value with
  | Some (self_type, trait) ->
      Solver.resolve_associated_type state self_type trait Index_output ~at:(Written value.id)
  | None -> Types.strip_mut (State.normalize state type_)

let use_mutable_index (state : State.state) ~(report_with : mutation option)
    (value : Syntax.expression) =
  match Tables.find_call state.tables value.id with
  | Some
      ({ callee = Trait_method ({ trait; name; self_type; _ } as method_); arguments; _ } as call)
    when Well_known.is_method Index_at (Method { owner = trait.trait; name }) -> (
      let index_mut_at_mut = Well_known.locate_method Index_mut_at_mut in
      let index_mut =
        Types.make_trait_reference ~arguments:[] (Well_known.make_path index_mut_at_mut.owner)
      in
      match State.find_evidence state self_type index_mut with
      | Some _ ->
          let output =
            Solver.resolve_associated_type state self_type trait Index_output ~at:(Written value.id)
          in
          state.tables.types.(value.id) <- Some output;
          State.elaborate state value.id
            (Call
               {
                 call with
                 callee =
                   Trait_method { method_ with trait = index_mut; name = index_mut_at_mut.name };
                 arguments =
                   List.map
                     (fun (argument : Tables.argument) ->
                       if argument.core_argument_index = 0 then
                         { argument with mode = Language.Mode.Mut }
                       else argument)
                     arguments;
                 callee_result = Types.make_mut output;
               });
          Ok ()
      | None ->
          Option.iter
            (fun by ->
              let assigns =
                Option.is_some
                  (State.find_evidence state self_type
                     (Types.make_trait_reference ~arguments:[] (Well_known.make_path Index_assign)))
              in
              State.report state
                (Index_not_mutable
                   {
                     at = Written value.id;
                     by;
                     self_type = State.normalize_known state self_type;
                     assigns;
                   }))
            report_with;
          Error ())
  | _ -> Ok ()

let check_base_not_view (state : State.state) ~(report_with : mutation option)
    ~(target : Syntax.expression) (base : Syntax.expression) =
  match Option.map (State.normalize state) state.tables.types.(base.id) with
  | Some type_ when Types.is_view type_ ->
      Option.iter
        (fun by ->
          State.report state (View_written { at = Written target.id; by; view = Written base.id }))
        report_with;
      Error ()
  | Some _ | None -> Ok ()

let check_field_not_potential (state : State.state) ~(report_with : mutation option)
    ~(target : Syntax.expression) (place : Syntax.expression) =
  match state.tables.resolutions.(place.id) with
  | Some (Field_access { type_; _ }) -> (
      match Types.strip_view (State.normalize state type_) with
      | Types.Named { path; _ } as owner_type
        when State.declares_potential state path && State.find_owning_type state <> Some path ->
          Option.iter
            (fun by ->
              State.report state
                (Potential_field_mutation
                   { at = Written target.id; by; type_ = State.normalize_known state owner_type }))
            report_with;
          Error ()
      | _ -> Ok ())
  | _ -> Ok ()

let rec check_mutated_place (state : State.state) ~(report_with : mutation option)
    ~(target : Syntax.expression) (place : Syntax.expression) =
  match place.kind with
  | Parenthesized inner | Mode (_, inner) -> check_mutated_place state ~report_with ~target inner
  | Member (base, _) | Bracket (base, _) ->
      Result.bind (check_mutated_place state ~report_with ~target base) (fun () ->
          Result.bind (check_base_not_view state ~report_with ~target base) (fun () ->
              match place.kind with
              | Bracket _ -> use_mutable_index state ~report_with place
              | Member _ -> check_field_not_potential state ~report_with ~target place
              | _ -> Ok ()))
  | _ -> Ok ()

let mutate state env ~(by : mutation) (value : Syntax.expression) =
  let at : Core.origin = Written value.id in
  let immutable = find_immutable state env value in
  (match (immutable, by) with
  | _ when State.is_formula env -> State.report state (Mutation_in_formula { at; by })
  | None, _ -> ()
  | Some (Captured name), _ -> State.report state (Captured_mutation { at; by; name })
  | Some (Read_only name), _ -> State.report state (Read_only_mutation { at; by; name })
  | Some Not_a_place, Assignment -> (
      match find_mode_keyword state value with
      | Some (mode, inner, Places.Place) ->
          State.report state
            (Mode_on_assignment_target
               {
                 at;
                 inner = Written inner.id;
                 keyword = (match mode with Mut -> Mut | Own -> Own);
               })
      | Some (_, _, Places.Temporary) -> ()
      | Some (_, _, Places.Operation _) | None -> State.report state (Not_assignable_place { at }))
  | Some Not_a_place, Passed_mut -> ());
  let report_with =
    if Option.is_none immutable && not (State.is_formula env) then Some by else None
  in
  State.check_when_final state (fun () ->
      ignore (check_mutated_place state ~report_with ~target:value value))

let check_keyword_operand (state : State.state) env ~(keyword : Syntax.expression) ~mutates
    (operand : Syntax.expression) =
  let rec strip_parentheses (value : Syntax.expression) =
    match value.kind with Parenthesized inner -> strip_parentheses inner | _ -> value
  in
  let note_keyword_place (place : Syntax.expression) =
    state.mode_keywords <- ((strip_parentheses place).id, keyword.id) :: state.mode_keywords
  in
  match Places.classify_keyword_operand state.resolved state.tables operand with
  | Places.Operation { receiver } -> note_keyword_place receiver
  | Places.Place ->
      note_keyword_place operand;
      if mutates then mutate state env ~by:Passed_mut operand
  | Places.Temporary ->
      State.report state (Catalog.Inference.Not_a_place { at = Written keyword.id })

let rec note_place_without_keyword (state : State.state) env (place : Syntax.expression) ~needs =
  match place.kind with
  | Parenthesized inner -> note_place_without_keyword state env inner ~needs
  | _ ->
      if State.runs env then
        state.places_without_keyword <- (place.id, needs) :: state.places_without_keyword

type argument_form =
  | With_mode of Language.Mode.t * Syntax.expression
  | Keyword_on_temporary
  | Place
  | Mut_borrow
  | Temporary

let classify_argument state (value : Syntax.expression) =
  match find_mode_keyword state value with
  | Some (mode, inner, Places.Place) ->
      if
        mode = Mut
        &&
        match state.tables.types.(value.id) with
        | Some type_ -> Types.is_mut type_
        | None -> false
      then Mut_borrow
      else With_mode ((match mode with Mut -> Mut | Own -> Own), inner)
  | Some (_, _, Places.Temporary) -> Keyword_on_temporary
  | Some (_, _, Places.Operation _) | None ->
      if Places.is_mut_borrow state.State.resolved state.State.tables value then Mut_borrow
      else if Places.is_place state.State.resolved state.State.tables value then Place
      else Temporary

let is_temporary state value = classify_argument state value = Temporary

let check_mode state env (value : Syntax.expression) ~recipient (mode : Language.Mode.t) type_ =
  match (mode, classify_argument state value) with
  | Read, (Place | Temporary | Mut_borrow) -> ()
  | Read, With_mode _ ->
      State.report state (Mode_on_read_argument { at = Written value.id; recipient })
  | Mut, With_mode (Mut, inner) -> mutate state env ~by:Passed_mut inner
  | Mut, Place -> State.report state (Missing_mut_argument { at = Written value.id; recipient })
  | Mut, Mut_borrow -> mutate state env ~by:Passed_mut value
  | Mut, (Temporary | With_mode (Own, _)) when Types.is_view (State.normalize state type_) -> ()
  | Mut, (Temporary | With_mode (Own, _)) ->
      State.report state (Temporary_passed_mut { at = Written value.id; recipient })
  | Own, With_mode (Own, _) ->
      if not (Source.Node_order.is_synthetic state.order) then
        State.check_when_final state (fun () ->
            let final_type = State.finalize_type state type_ in
            if
              State.decide_property state Interface.Properties.Plain final_type
              = Interface.Properties.Holds
            then State.report state (Redundant_own { at = Written value.id; type_ = final_type }))
  | Own, (Temporary | Mut_borrow) -> ()
  | Own, Place -> note_place_without_keyword state env value ~needs:Own
  | Own, With_mode (Mut, _) -> State.report state (Mut_for_own { at = Written value.id; recipient })
  | (Mut | Own), With_mode (Read, _) | _, Keyword_on_temporary -> ()

let find_view_of_borrowed_place (state : State.state) env (value : Syntax.expression) ~actual =
  if not (State.runs env) then None
  else
    match classify_argument state value with
    | Place ->
        let viewed = State.normalize state actual in
        if State.is_header state viewed then Some (Types.make_view viewed) else None
    | _ -> None

let view_satisfies_goals (state : State.state) undecided view =
  List.for_all
    (fun (goal : State.goal) ->
      match (State.normalize state goal.subject, goal.requirement) with
      | Types.Variable subject, Implements bound when subject = undecided ->
          Option.is_some (State.find_evidence state view bound)
      | Types.Variable subject, Within _ -> subject <> undecided
      | _ -> true)
    state.goals

let infer_view_of_borrowed_place (state : State.state) env (value : Syntax.expression) ~actual
    ~expected =
  match
    ( Conversions.read_expected_head state expected,
      find_view_of_borrowed_place state env value ~actual )
  with
  | Types.Variable undecided, Some view when view_satisfies_goals state undecided view ->
      ignore (State.unify state expected view)
  | _ -> ()

let note_owned_value state env (value : Syntax.expression) =
  match classify_argument state value with
  | Place -> note_place_without_keyword state env value ~needs:Own
  | With_mode _ | Keyword_on_temporary | Mut_borrow | Temporary -> ()
