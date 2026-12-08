type effects = {
  mutations : (Place.t * Source.origin) list;
  calls : (Place.t * Source.origin) list;
  uses : Place.t list;
}

let is_borrow_of_root (root : Place.root) (view : Actions.view) =
  match view with
  | Borrow_of place -> place.root = root
  | Capture_of local -> root = Local local
  | Copy_of_view_in _ -> false

let is_capture_of_root (root : Place.root) (view : Actions.view) =
  match view with
  | Capture_of local -> root = Local local
  | Borrow_of _ | Copy_of_view_in _ -> false

let lifetime_ends_at_return (context : Context.context) (view : Actions.view) =
  let place = Actions.extract_viewed_place view in
  match place.root with
  | Constant _ -> false
  | Temporary _ | Environment -> true
  | Local local ->
      if local = Self || List.mem local context.parameters then
        Context.classify_binding_mode context place.root = Own && is_borrow_of_root place.root view
      else true

let outlives_function context (place : Place.t) =
  Context.classify_binding_mode context place.root = Mut
  &&
  match place.root with
  | Local local -> List.mem local context.parameters
  | Temporary _ | Constant _ | Environment -> false

type here = {
  views : Dataflow.held_views;
  loans : Actions.loan list;
  is_live_after : Mir.source_local -> bool;
  is_temporary_live_after : Mir.local -> bool;
  origin : Source.origin;
}

let find_loan context ~(at : Source.origin) (loan : Actions.loan) ~is_through_view (place : Place.t)
    ~verb : Catalog.Ownership.loan =
  {
    at;
    place = Context.find_place context place;
    is_mut = loan.mode = Mut;
    lender =
      (match loan.duration with
      | Loop_body -> Loop
      | Provide_body -> Provide_block
      | Rest_of_statement -> Rest_of_statement
      | Operand_evaluation -> Earlier_operand
      | Alias_scope name -> Alias (Context.find_root context (Local name)));
    through = (if is_through_view then Some (Context.find_place context loan.borrowed) else None);
    verb;
  }

let report_dangling_view (context : Context.context) at ~views ~act =
  let report viewed =
    Context.report context (Dangling_view { at; act; viewed; is_constant = context.is_constant });
    true
  in
  match
    Option.map Actions.extract_viewed_place (List.find_opt (lifetime_ends_at_return context) views)
  with
  | Some { root = Environment; _ } -> report Captured_variables
  | Some { root = Temporary _; _ } -> report Temporary_view
  | Some place -> report (View_of (Context.find_root context place.root))
  | None -> false

let check_disjoint (context : Context.context) first second ~on_overlap =
  match Place.classify_overlap first second with
  | Overlapping -> on_overlap ()
  | Maybe_disjoint (first, second) ->
      context.must_be_disjoint <- (min first second, max first second) :: context.must_be_disjoint
  | Disjoint -> ()

let check_body context (actions : Actions.t) moves ~returns_to_caller ~function_ ~allowed_views =
  let states = Dataflow.forward context actions in
  let parameter_positions =
    List.mapi
      (fun position local ->
        match actions.body.locals.(local).kind with
        | Source { local = source; _ } -> Some (source, position)
        | Temporary | Lent _ -> None)
      actions.body.parameters
    |> List.filter_map Fun.id
  in
  let rec extract_field_path = function
    | Place.Field field :: rest -> field :: extract_field_path rest
    | (Place.Tuple_element _ | Place.Element _ | Place.Range _) :: _ | [] -> []
  in
  let is_view_permitted (allowed : Types.viewed list) (view : Actions.view) =
    let place = Actions.extract_viewed_place view in
    match (view, place.root) with
    | _, Constant _ -> true
    | Capture_of _, _ -> false
    | (Borrow_of _ | Copy_of_view_in _), Local local -> (
        match List.assoc_opt local parameter_positions with
        | None -> false
        | Some position ->
            let is_copy =
              match view with Copy_of_view_in _ -> true | Borrow_of _ | Capture_of _ -> false
            in
            let field_path = extract_field_path place.steps in
            List.exists
              (fun (part : Types.viewed) ->
                part.position = position
                && Types.is_field_path_prefix part.field_path field_path
                && ((not part.carried_only) || is_copy))
              allowed)
    | _, (Temporary _ | Environment) -> false
  in
  let is_live_after = Moves.compute_live_after moves actions.body in
  let mir_local = Context.Local_table.create 16 in
  Array.iteri
    (fun local (info : Mir.local_info) ->
      match info.kind with
      | Source { local = core; _ } -> Context.Local_table.replace mir_local core local
      | Temporary | Lent _ -> ())
    actions.body.locals;
  let is_live_after ({ block; index } : Actions.position) core =
    match Context.Local_table.find_opt mir_local core with
    | Some local -> is_live_after block index local
    | None -> false
  and is_temporary_live_after ({ block; index } : Actions.position) local =
    is_live_after block index local
  in
  let resolve = Dataflow.resolve context in
  let list_viewed_places here views =
    List.map Actions.extract_viewed_place (resolve here.views views)
  in
  let check_each_step positions check_step =
    List.iter
      (fun ({ block; index } as position : Actions.position) ->
        match states.(block) with
        | Some before ->
            List.iteri
              (fun step_index (step : Actions.step) ->
                let { views; loans } : Dataflow.state = before.(index).(step_index) in
                check_step
                  {
                    views;
                    loans = List.concat_map (fun (_, loans) -> List.rev loans) loans;
                    is_live_after = is_live_after position;
                    is_temporary_live_after = is_temporary_live_after position;
                    origin = step.origin;
                  }
                  step)
              actions.steps.(block).(index)
        | None -> ())
      positions
  in
  let all_positions =
    List.concat
      (List.mapi
         (fun block positions ->
           List.init (Array.length positions) (fun index : Actions.position -> { block; index }))
         (Array.to_list actions.steps))
  in
  let list_covering_loans (here : here) (place : Place.t) =
    List.filter_map
      (fun (loan : Actions.loan) ->
        if Place.classify_overlap loan.borrowed place <> Disjoint then Some (loan, false)
        else if
          List.exists
            (fun viewed -> Place.classify_overlap viewed place <> Disjoint)
            (list_viewed_places here [ Borrow_of loan.borrowed ])
        then Some (loan, true)
        else None)
      here.loans
  in
  let is_mut ((loan : Actions.loan), _) = loan.mode = Mut in
  let reported_owners = Hashtbl.create 4 in
  let check_use (here : here) (place : Place.t) =
    match List.find_opt is_mut (list_covering_loans here place) with
    | Some (loan, is_through_view) ->
        Context.report context
          (Conflicting_loan
             (find_loan context ~at:here.origin loan ~is_through_view place ~verb:Be_used));
        true
    | None -> false
  in
  let check_mutations (here : here) (places : Place.t list) ~verb =
    let at = here.origin in
    let covering =
      List.concat_map
        (fun place ->
          List.map
            (fun (loan, is_through_view) -> (place, loan, is_through_view))
            (list_covering_loans here place))
        places
    in
    match
      (List.find_opt (fun (_, (loan : Actions.loan), _) -> loan.mode = Mut) covering, covering)
    with
    | Some (place, loan, is_through_view), _ ->
        Context.report context
          (Conflicting_loan (find_loan context ~at loan ~is_through_view place ~verb))
    | None, (place, loan, is_through_view) :: _ ->
        Context.report context
          (Mutated_while_lent (find_loan context ~at loan ~is_through_view place ~verb))
    | None, [] ->
        List.iter
          (fun ((holder : Place.root), viewed) ->
            let in_use =
              match holder with
              | Local local when not (outlives_function context { root = holder; steps = [] }) ->
                  here.is_live_after local
              | Temporary _ -> false
              | Local _ | Constant _ | Environment -> true
            in
            if in_use then
              Option.iter
                (fun place ->
                  Context.report context
                    (Mutated_while_viewed
                       {
                         at;
                         place = Context.find_place context place;
                         verb;
                         holder = Context.find_root context holder;
                       }))
                (List.find_opt
                   (fun place ->
                     List.exists
                       (fun view ->
                         match view with
                         | Actions.Copy_of_view_in _ -> false
                         | Borrow_of _ | Capture_of _ ->
                             Place.classify_overlap (Actions.extract_viewed_place view) place
                             <> Disjoint)
                       viewed)
                   places))
          here.views
  in
  check_each_step all_positions (fun here (step : Actions.step) ->
      let at = here.origin in
      match step.action with
      | Read place | Call_modifying_function place -> ignore (check_use here place)
      | Mutate { place; modified } ->
          if not (check_use here place) then check_mutations here modified ~verb:Be_passed_mut
      | Assign place -> check_mutations here [ place ] ~verb:Be_assigned
      | Move { place; type_; is_returned; is_captured; is_inside_view } -> (
          ignore (check_use here place);
          match
            Move_rules.decide_move context place ~origin:here.origin ~type_ ~is_returned
              ~is_captured ~is_inside_view
          with
          | Moves -> check_mutations here [ place ] ~verb:Be_moved
          | Reads -> ()
          | Refused diagnostic -> Context.report context diagnostic)
      | Move_out_of_lent -> Context.report context (Moved_out_of_lent { at })
      | Arguments { borrowed_arguments; view_arguments } ->
          List.iteri
            (fun first_index (first : Actions.borrowed_argument) ->
              List.iteri
                (fun second_index (second : Actions.borrowed_argument) ->
                  if
                    second_index > first_index
                    && not
                         (Actions.modifies_through_captures first
                         && Actions.modifies_through_captures second)
                  then begin
                    let reported = ref false in
                    let check_pair (owner : Actions.borrowed_argument) exclusive also =
                      List.iter
                        (fun exclusive_place ->
                          List.iter
                            (fun also_place ->
                              if not !reported then
                                check_disjoint context exclusive_place also_place
                                  ~on_overlap:(fun () ->
                                    reported := true;
                                    Context.report context
                                      (Arguments_overlap
                                         {
                                           at =
                                             Context.cover_with_mode_keyword context second.origin;
                                           exclusive = Context.find_place context exclusive;
                                           access = owner.access;
                                           also = Context.find_place context also;
                                           call = here.origin;
                                         })))
                            (Dataflow.list_aliased_places context here.views also))
                        (Dataflow.list_aliased_places context here.views exclusive)
                    in
                    List.iter
                      (fun exclusive -> check_pair first exclusive second.place)
                      first.modified;
                    List.iter
                      (fun exclusive -> check_pair second exclusive first.place)
                      second.modified
                  end)
                borrowed_arguments)
            borrowed_arguments;
          List.iter
            (fun (argument : Actions.view_argument) ->
              let viewed =
                List.filter_map
                  (function
                    | Actions.Copy_of_view_in _ -> None
                    | (Borrow_of _ | Capture_of _) as view ->
                        Some (Actions.extract_viewed_place view))
                  (resolve here.views argument.views)
              in
              List.iter
                (fun (passed : Actions.borrowed_argument) ->
                  if passed.position <> argument.position && passed.modified <> [] then begin
                    let reported = ref false in
                    List.iter
                      (fun modified ->
                        List.iter
                          (fun viewed_place ->
                            if not !reported then
                              check_disjoint context viewed_place modified ~on_overlap:(fun () ->
                                  reported := true;
                                  Context.report context
                                    (View_argument_overlap
                                       {
                                         at =
                                           Context.cover_with_mode_keyword context argument.origin;
                                         passed = Context.find_place context modified;
                                         access = passed.access;
                                         call = here.origin;
                                       })))
                          viewed)
                      passed.modified
                  end)
                borrowed_arguments)
            view_arguments
      | End_scopes ended ->
          List.iter
            (fun (ended : Actions.scope_end) ->
              let is_owner = Context.classify_binding_mode context ended.root = Own in
              let ends_view =
                if is_owner then is_borrow_of_root ended.root else is_capture_of_root ended.root
              in
              let holds_ended_view ((holder : Place.root), viewed) =
                (match holder with
                  | Local local ->
                      here.is_live_after local
                      && not (outlives_function context { root = holder; steps = [] })
                  | Temporary local -> here.is_temporary_live_after local
                  | Constant _ | Environment -> false)
                && List.exists ends_view viewed
              in
              match List.find_opt holds_ended_view here.views with
              | Some (holder, _) when not (Hashtbl.mem reported_owners ended.origin) -> (
                  Hashtbl.replace reported_owners ended.origin ();
                  let holder =
                    match holder with
                    | Local local -> Context.Local_table.find_opt context.names local
                    | _ -> None
                  in
                  match ended.root with
                  | Temporary _ ->
                      Context.report context
                        (Temporary_dropped_while_viewed { at = ended.origin; holder })
                  | Local _ | Constant _ | Environment ->
                      let root = Context.find_root context ended.root in
                      Context.report context
                        (if is_owner then
                           Dropped_while_viewed { at = ended.origin; owner = root; holder }
                         else
                           Captured_view_out_of_scope { at = ended.origin; variable = root; holder })
                  )
              | _ -> ())
            ended
      | Bind_lent_part -> Context.report context (Lent_part_bound { at })
      | Pass_owned_function views -> (
          match
            List.find_opt
              (fun (viewed : Place.t) ->
                match viewed.root with
                | Environment -> true
                | Temporary _ | Constant _ -> false
                | Local _ -> Context.classify_binding_mode context viewed.root <> Own)
              (list_viewed_places here views)
          with
          | Some { root = Environment; _ } ->
              Context.report context (Capturing_lambda_stored { at })
          | Some viewed ->
              Context.report context
                (Unowned_function_stored { at; viewed = Context.find_place context viewed })
          | None -> ())
      | Return_view views ->
          let views = resolve here.views views in
          let is_dangling =
            returns_to_caller
            && report_dangling_view context at ~views
                 ~act:(if context.is_constant then Is else Returns)
          in
          if
            (not is_dangling) && returns_to_caller && context.implements_capability
            && List.exists (is_borrow_of_root (Local Self)) views
          then Context.report context (Returned_view_of_implementation { at })
          else if not is_dangling then
            Option.iter
              (fun allowed ->
                match List.find_opt (fun view -> not (is_view_permitted allowed view)) views with
                | Some view ->
                    Context.report context
                      (Undeclared_view
                         {
                           at;
                           function_;
                           viewed = Context.find_place context (Actions.extract_viewed_place view);
                           carried_only =
                             (match view with
                             | Copy_of_view_in _ -> true
                             | Borrow_of _ | Capture_of _ -> false);
                         })
                | None -> ())
              allowed_views
      | Store { place; views; _ } -> (
          if outlives_function context place then
            let resolved = resolve here.views views in
            let views_borrowed_parameter (view : Actions.view) =
              match view with
              | Copy_of_view_in _ | Capture_of _ -> false
              | Borrow_of place -> (
                  match place.root with
                  | Local local when local = Self || List.mem local context.parameters -> (
                      match Context.Local_table.find_opt context.types local with
                      | Some type_ -> not (Context.is_view context type_)
                      | None -> false)
                  | Local _ | Temporary _ | Constant _ | Environment -> false)
            in
            let stores_argument_view (view : Actions.view) =
              context.implements_capability && place.root = Local Self
              &&
              match (Actions.extract_viewed_place view).root with
              | Local local -> local <> Self && List.mem local context.parameters
              | Temporary _ | Constant _ | Environment -> false
            in
            if
              not
                (report_dangling_view context at ~views:resolved
                   ~act:(Stores_in (Context.find_root context place.root)))
            then
              match
                ( List.find_opt stores_argument_view resolved,
                  List.exists (is_borrow_of_root place.root) resolved,
                  List.find_opt views_borrowed_parameter resolved )
              with
              | Some stored_view, _, _ ->
                  Context.report context
                    (Stored_view_in_implementation
                       {
                         at;
                         viewed =
                           Context.find_root context (Actions.extract_viewed_place stored_view).root;
                       })
              | None, true, _ ->
                  Context.report context
                    (Self_referential_store { at; root = Context.find_root context place.root })
              | None, false, Some parameter_view ->
                  let parameter = (Actions.extract_viewed_place parameter_view).root in
                  let view_type =
                    match parameter with
                    | Local local
                      when local <> Self && Context.classify_binding_mode context parameter = Read
                      -> (
                        match Context.Local_table.find_opt context.types local with
                        | Some type_ ->
                            let view =
                              Interface.Impls.normalize context.lookups.interface
                                ~list_bounds:context.list_bounds (Types.make_view type_)
                            in
                            if Types.equal view type_ then None else Some view
                        | None -> None)
                    | Local _ | Temporary _ | Constant _ | Environment -> None
                  in
                  Context.report context
                    (Stored_view_of_borrowed
                       {
                         at;
                         parameter = Context.find_root context parameter;
                         holder = Context.find_root context place.root;
                         view_type;
                       })
              | None, false, None -> ())
      | Yield_point { views; escaping } -> (
          let is_dangling =
            report_dangling_view context at ~views:(resolve here.views views) ~act:Lends
          in
          match escaping with
          | _ when is_dangling -> ()
          | Some (Owned_by_method root) ->
              Context.report context (Lent_owned_part { at; part = Context.find_root context root })
          | Some (Other_parameter root) ->
              Context.report context
                (Lent_other_parameter { at; root = Context.find_root context root })
          | None -> ())
      | Bind _ | Bind_views _ | Start_loan _ | End_loans _ -> ());
  let list_effects positions =
    let mutations = ref [] and calls = ref [] and uses = ref [] in
    check_each_step positions (fun here (step : Actions.step) ->
        let list_viewed place = list_viewed_places here [ Copy_of_view_in place ] in
        match step.action with
        | Read place -> uses := (place :: list_viewed place) @ !uses
        | Call_modifying_function place ->
            uses := place :: !uses;
            calls := (place, here.origin) :: !calls
        | Mutate { place; modified } ->
            uses := (place :: list_viewed place) @ !uses;
            List.iter
              (fun part ->
                uses := (part :: list_viewed part) @ !uses;
                mutations := (part, here.origin) :: !mutations)
              modified
        | Assign place -> mutations := (place, here.origin) :: !mutations
        | Move { place; type_; is_returned; is_captured; is_inside_view } -> (
            uses := place :: !uses;
            match
              Move_rules.decide_move context place ~origin:here.origin ~type_ ~is_returned
                ~is_captured ~is_inside_view
            with
            | Moves -> mutations := (place, here.origin) :: !mutations
            | Reads | Refused _ -> ())
        | Move_out_of_lent | Bind _ | Yield_point _ | Bind_views _ | Store _ | Return_view _
        | End_scopes _ | Bind_lent_part | Pass_owned_function _ | Start_loan _ | End_loans _
        | Arguments _ ->
            ());
    { mutations = !mutations; calls = List.rev !calls; uses = !uses }
  in
  List.iter
    (fun ({ branches } : Actions.fork_join_block) ->
      let branches = List.map list_effects branches in
      List.iteri
        (fun index (effects : effects) ->
          let reported_origins = Hashtbl.create 4 in
          let check_races accesses ~report =
            List.iteri
              (fun other (other_effects : effects) ->
                if other <> index then
                  let used = other_effects.uses @ List.map fst other_effects.mutations in
                  List.iter
                    (fun (place, origin) ->
                      List.iter
                        (fun used_place ->
                          if not (Hashtbl.mem reported_origins origin) then
                            check_disjoint context place used_place ~on_overlap:(fun () ->
                                Hashtbl.replace reported_origins origin ();
                                Context.report context
                                  (report origin (Context.find_place context place))))
                        used)
                    accesses)
              branches
          in
          check_races effects.mutations ~report:(fun at place -> Branch_data_race { at; place });
          check_races effects.calls ~report:(fun at function_ -> Branch_call_race { at; function_ });
          List.iteri
            (fun other (other_effects : effects) ->
              match (effects.calls, other_effects.calls) with
              | (function_, at) :: _, (other_function, _) :: _
                when other <> index && not (Hashtbl.mem reported_origins at) ->
                  Hashtbl.replace reported_origins at ();
                  Context.report context
                    (Concurrent_modifying_calls
                       {
                         at;
                         function_ = Context.find_place context function_;
                         other = Context.find_place context other_function;
                       })
              | _ -> ())
            branches)
        branches)
    actions.fork_join_blocks;
  List.iter
    (fun ({ body; pattern_locals; temporaries } : Actions.fork_join_loop) ->
      let iteration_locals = ref pattern_locals in
      check_each_step body (fun _ (step : Actions.step) ->
          match step.action with
          | Bind locals -> iteration_locals := locals @ !iteration_locals
          | _ -> ());
      let is_outside_iteration (place : Place.t) =
        match place.root with
        | Constant _ | Environment | Local Self -> true
        | Local local -> not (List.mem local !iteration_locals)
        | Temporary local -> not (List.mem local temporaries)
      in
      let effects = list_effects body in
      List.iter
        (fun (place, at) ->
          if is_outside_iteration place then Context.report context (Iteration_data_race { at }))
        effects.mutations;
      List.iter
        (fun (place, at) ->
          if is_outside_iteration place then
            Context.report context
              (Iteration_call_race { at; function_ = Context.find_place context place }))
        effects.calls)
    actions.fork_join_loops

let check context ~read_moves ~returns_to_caller ~function_ ~allowed_views (mir : Mir.Graph.t) =
  let check_one body ~returns_to_caller ~function_ ~allowed_views =
    let moves = read_moves body in
    check_body context
      (Actions.of_body context moves body ~returns_to_caller
         ~has_views_clause:(Option.is_some allowed_views))
      moves ~returns_to_caller ~function_ ~allowed_views
  in
  check_one mir.body ~returns_to_caller ~function_ ~allowed_views;
  Array.iter
    (fun (lambda : Mir.Graph.body) ->
      check_one lambda ~returns_to_caller:false ~function_:None ~allowed_views:lambda.views)
    mir.lambdas
