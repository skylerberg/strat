type mutation = Catalog.Inference.mutation = Assignment | Passed_mut
type immutable = Read_only of string | Captured of string | Not_a_place

let find_immutable_name state (name : Syntax.name) =
  match State.find_target state name with
  | Some (Local id) -> (
      let captured =
        match state.lambdas with
        | lambda :: _ -> not (State.contains state ~outer:lambda ~inner:id)
        | [] -> false
      in
      match Hashtbl.find_opt state.locals id with
      | _ when captured -> Some (Captured name.text)
      | Some local ->
          if local.binding = Var || local.mode = Mut then None else Some (Read_only name.text)
      | None -> None)
  | Some (Definition _ | Law_parameter _) -> Some (Read_only name.text)
  | _ -> None

let rec find_immutable state (env : State.env) (value : Syntax.expression) : immutable option =
  match value.kind with
  | Name name -> find_immutable_name state name
  | Member (_, name) when Option.is_some (State.find_target state name) ->
      find_immutable_name state name
  | Self_value ->
      if state.lambdas <> [] then Some (Captured "self")
      else if env.self_mode = Language.Mode.Mut then None
      else Some (Read_only "self")
  | Member (base, _) | Bracket (base, _) | Parenthesized base -> find_immutable state env base
  | Mode (Mut, inner)
    when Option.is_some
           (Places.find_keyword_operation state.State.resolved state.State.tables inner) ->
      find_immutable state env inner
  | Call _ ->
      if Places.is_lent state.State.resolved state.State.tables value then None
      else Some Not_a_place
  | _ -> Some Not_a_place

let is_mutable state env value = Option.is_none (find_immutable state env value)

let use_mutable_index (state : State.state) ~(report_with : mutation option)
    (value : Syntax.expression) =
  match Tables.find_call state.tables value.id with
  | Some
      ({ callee = Trait_method ({ trait; name; receiver; self_type; _ } as method_); arguments; _ }
       as call) -> (
      let callee_path = Path.Method { owner = trait.trait; name; receiver } in
      let is_index_at = Well_known.is_method Index_at callee_path
      and is_index_mut_at = Well_known.is_method Index_mut_at callee_path in
      if is_index_at || is_index_mut_at then
        let index_mut_at = Well_known.locate_method Index_mut_at in
        let index_mut =
          Types.make_trait_reference ~arguments:[] (Well_known.make_path index_mut_at.owner)
        in
        match State.find_evidence state self_type index_mut with
        | Some _ ->
            if is_index_at then begin
              State.elaborate state value.id
                (Call
                   {
                     call with
                     callee =
                       Trait_method
                         {
                           method_ with
                           trait = index_mut;
                           name = index_mut_at.name;
                           receiver = index_mut_at.receiver;
                         };
                     arguments =
                       List.map
                         (fun (argument : Tables.argument) ->
                           if argument.core_argument_index = 0 then
                             { argument with mode = Language.Mode.Mut }
                           else argument)
                         arguments;
                     callee_result = Types.strip_view call.callee_result;
                     lends = true;
                   });
              match state.tables.types.(value.id) with
              | Some type_ -> state.tables.types.(value.id) <- Some (Types.strip_view type_)
              | None -> ()
            end
        | None ->
            if is_index_mut_at then begin
              let index_at = Well_known.locate_method Index_at in
              let index_trait =
                Types.make_trait_reference ~arguments:[] (Well_known.make_path index_at.owner)
              in
              State.elaborate state value.id
                (Call
                   {
                     call with
                     callee =
                       Trait_method
                         {
                           method_ with
                           trait = index_trait;
                           name = index_at.name;
                           receiver = index_at.receiver;
                         };
                     arguments =
                       List.map
                         (fun (argument : Tables.argument) ->
                           if argument.core_argument_index = 0 then
                             { argument with mode = Language.Mode.Read }
                           else argument)
                         arguments;
                     callee_result = Types.make_view call.callee_result;
                     lends = false;
                   })
            end;
            Option.iter
              (fun by ->
                let assigns =
                  Option.is_some
                    (State.find_evidence state self_type
                       (Types.make_trait_reference ~arguments:[]
                          (Well_known.make_path Index_assign)))
                in
                State.report state
                  (Index_not_mutable
                     {
                       at = Written value.id;
                       by;
                       self_type = State.normalize_known state self_type;
                       assigns;
                     }))
              report_with)
  | _ -> ()

let rec use_mutable_indexes (state : State.state) ~(report_with : mutation option)
    (value : Syntax.expression) =
  match value.kind with
  | Member (base, _) | Parenthesized base | Mode (_, base) ->
      use_mutable_indexes state ~report_with base
  | Bracket (base, _) ->
      State.check_when_final state (fun () -> use_mutable_index state ~report_with value);
      use_mutable_indexes state ~report_with base
  | _ -> ()

let rec find_viewing_base (state : State.state) (place : Syntax.expression) =
  match place.kind with
  | Parenthesized inner | Mode (_, inner) -> find_viewing_base state inner
  | Member (base, _) | Bracket (base, _) -> (
      match Option.map (State.normalize state) state.tables.types.(base.id) with
      | Some type_ when Types.is_view type_ -> Some base
      | _ -> find_viewing_base state base)
  | _ -> None

let check_view_writes state ~(by : mutation) (value : Syntax.expression) =
  State.check_when_final state (fun () ->
      Option.iter
        (fun (base : Syntax.expression) ->
          State.report state (View_written { at = Written value.id; by; view = Written base.id }))
        (find_viewing_base state value))

let mutate state env ~(by : mutation) (value : Syntax.expression) =
  let at : Core.origin = Written value.id in
  (match (find_immutable state env value, by) with
  | _ when State.is_formula env -> State.report state (Mutation_in_formula { at; by })
  | None, _ -> ()
  | Some (Captured name), _ -> State.report state (Captured_mutation { at; by; name })
  | Some (Read_only name), _ -> State.report state (Read_only_mutation { at; by; name })
  | Some Not_a_place, Assignment -> (
      match value.kind with
      | Mode (mode, inner) when Places.is_place state.State.resolved state.State.tables inner ->
          State.report state
            (Mode_on_assignment_target
               {
                 at;
                 inner = Written inner.id;
                 keyword = (match mode with Mut -> Mut | Own -> Own);
               })
      | _ -> State.report state (Not_assignable_place { at }))
  | Some Not_a_place, Passed_mut -> ());
  use_mutable_indexes state value
    ~report_with:
      (match find_immutable state env value with
      | None when not (State.is_formula env) -> Some by
      | _ -> None);
  match find_immutable state env value with
  | None when not (State.is_formula env) -> check_view_writes state ~by value
  | Some _ | None -> ()

let rec note_place_without_keyword (state : State.state) env (place : Syntax.expression) ~needs =
  match place.kind with
  | Parenthesized inner -> note_place_without_keyword state env inner ~needs
  | _ ->
      if State.runs env then
        state.places_without_keyword <- (place.id, needs) :: state.places_without_keyword

type argument_form =
  | With_mode of Language.Mode.t * Syntax.expression
  | Place
  | Lent_mut
  | Temporary

let classify_argument state (value : Syntax.expression) =
  match value.kind with
  | Mode (mode, inner)
    when Option.is_none
           (Places.find_keyword_operation state.State.resolved state.State.tables inner) ->
      With_mode ((match mode with Mut -> Mut | Own -> Own), inner)
  | _ ->
      if Places.is_lent state.State.resolved state.State.tables value then Lent_mut
      else if Places.is_place state.State.resolved state.State.tables value then Place
      else Temporary

let is_known_not_plain state type_ =
  State.decide_property state Interface.Properties.Plain type_ = Interface.Properties.Fails

let find_lent_field_mode (state : State.state) (value : Syntax.expression) _type_ :
    Language.Mode.t option =
  match (Hashtbl.find_opt state.yielded value.id, classify_argument state value) with
  | Some Mut, With_mode (Mut, _) -> Some Mut
  | _ -> None

let check_mode state env (value : Syntax.expression) ~recipient (mode : Language.Mode.t) type_ =
  match (mode, classify_argument state value) with
  | Read, (Place | Temporary | Lent_mut) -> ()
  | Read, With_mode (_, inner) ->
      State.report state
        (Mode_on_read_argument { at = Written value.id; inner = Written inner.id; recipient })
  | Mut, With_mode (Mut, inner) -> mutate state env ~by:Passed_mut inner
  | Mut, Place -> State.report state (Missing_mut_argument { at = Written value.id; recipient })
  | Mut, Lent_mut -> mutate state env ~by:Passed_mut value
  | Mut, (Temporary | With_mode (Own, _)) ->
      State.report state (Temporary_passed_mut { at = Written value.id; recipient })
  | Own, With_mode (Own, inner) ->
      State.check_when_final state (fun () ->
          let final_type = State.finalize_type state type_ in
          if
            State.decide_property state Interface.Properties.Plain final_type
            = Interface.Properties.Holds
          then
            State.report state
              (Redundant_own { at = Written value.id; inner = Written inner.id; type_ = final_type }))
  | Own, (Temporary | Lent_mut) -> ()
  | Own, Place when Hashtbl.find_opt state.yielded value.id = Some Mut ->
      note_place_without_keyword state env value ~needs:Mut
  | Own, Place -> note_place_without_keyword state env value ~needs:Own
  | Own, With_mode (Mut, _) -> State.report state (Mut_for_own { at = Written value.id; recipient })
  | (Mut | Own), With_mode (Read, _) -> ()

let find_view_of_borrowed_place (state : State.state) env (value : Syntax.expression) ~actual =
  if not (State.runs env) then None
  else
    match (classify_argument state value, Hashtbl.find_opt state.yielded value.id) with
    | Place, None -> (
        match State.normalize state actual with
        | viewed
          when (not (Types.is_view viewed))
               && (Types.is_slice_viewable viewed || is_known_not_plain state viewed) ->
            Some (Types.make_view viewed)
        | _ -> None)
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
  | With_mode _ | Lent_mut | Temporary -> ()
