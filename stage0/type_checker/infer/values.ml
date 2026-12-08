let takes_literal (state : State.state) (collection : Types.ty) (trait : Types.trait_reference) =
  match collection with
  | Types.Named _ | Types.Parameter _ | Types.Projection _ -> (
      match
        Interface.Impls.find_evidence state.lookups.interface
          ~list_bounds:(State.lookup_bounds state) ~checks_conditions:false collection trait
      with
      | Some (Evidence (Impl _ | Derived_for_view _ | Derived_for_tuple _ | Bound)) -> true
      | Some (Built_in | Accepted _) | None -> false)
  | _ -> false

let record_conversion (state : State.state) (value : Syntax.expression) elements
    (collection : Types.ty) (trait : Types.trait_reference) method_ =
  State.elaborate state value.id
    (Converted_literal
       {
         elements;
         call = Tables.make_method_call trait method_ ~self_type:collection ~result:collection [];
       });
  Solver.require state (Method_call (Written value.id)) collection trait

let find_all options =
  List.fold_right
    (fun option all -> Option.bind option (fun each -> Option.map (List.cons each) all))
    options (Some [])

let check_parameter_annotation (state : State.state) ~mode ~input
    ((annotation : Syntax.parameter_annotation), annotated_mode, annotated) =
  if annotated_mode <> mode then
    State.report state
      (Lambda_parameter_mode
         { at = Written annotation.id; passed = mode; annotated = annotated_mode });
  if not (State.unify state input annotated) then
    ignore
      (Failures.add_mismatch_diagnostic state (Written annotation.type_.id)
         ~sides:[ (input, annotated) ]
         (Lambda_parameter_type
            { passed = State.make_shown state input; annotated = State.make_shown state annotated }))

let require_decided_parameter (state : State.state) (parameter : Syntax.lambda_parameter) input =
  let list_undecided () =
    List.filter
      (function
        | Unify.Unknown_type index -> Option.is_none (Unify.find_domain state.unifier index)
        | Unknown_value _ -> true)
      (Unify.list_unknowns state.unifier input)
  in
  List.iter
    (function Unify.Unknown_type index -> Solver.solve_head state index | Unknown_value _ -> ())
    (list_undecided ());
  match (list_undecided (), parameter.pattern.kind) with
  | [], _ | _, Pattern_error -> ()
  | undecided, _ ->
      let reported =
        State.add_diagnostic state
          (Undetermined { at = Written parameter.pattern.id; undetermined = Lambda_parameter })
      in
      List.iter (fun unknown -> Unify.poison state.unifier unknown reported) undecided

let rec check_string_literal ~(check_expression : State.check_expression) state env ?expected
    (value : Syntax.expression) (literal : Syntax.string_literal) =
  let interpolations =
    List.map
      (fun (interpolated, _) -> (interpolated, check_expression state env interpolated))
      literal.rest
  in
  match literal.tag with
  | None ->
      if interpolations <> [] then
        State.check_when_final state (fun () ->
            let display = Types.make_trait_reference ~arguments:[] (Well_known.make_path Display) in
            Option.iter
              (fun displays ->
                State.elaborate state value.id (Template (Interpolated { displays })))
              (find_all
                 (List.map
                    (fun ((interpolated : Syntax.expression), interpolated_type) ->
                      let interpolated_type = State.finalize_type state interpolated_type in
                      match State.find_evidence state interpolated_type display with
                      | Some _ ->
                          Some
                            (Tables.make_method_call display Display_display
                               ~self_type:interpolated_type ~result:Types.unit
                               [ (interpolated, Read) ])
                      | None ->
                          State.report state
                            (Not_displayable
                               { at = Written interpolated.id; type_ = interpolated_type });
                          None)
                    interpolations)));
      Types.string_type
  | Some tag -> (
      match State.find_target state tag.last with
      | Some (Definition (Type, tag_path)) ->
          let tag_type =
            Types.Named
              {
                path = tag_path;
                arguments = Instantiation.instantiate_type state ~written:tag.last.id tag_path;
              }
          in
          List.iter
            (fun (interpolated, _) -> Modes.note_owned_value state env interpolated)
            interpolations;
          (match expected with
          | Some expected -> ignore (State.unify state tag_type expected)
          | None -> ());
          let template_trait =
            Types.make_trait_reference ~arguments:[] (Well_known.make_path From_template)
          in
          State.check_when_final state (fun () ->
              let tag_type = State.finalize_type state tag_type in
              match State.find_evidence state tag_type template_trait with
              | Some _ ->
                  let from_template =
                    Tables.make_method_call template_trait From_template_from_template
                      ~self_type:tag_type ~result:tag_type []
                  in
                  let interpolation_type =
                    Solver.resolve_associated_type state tag_type template_trait
                      From_template_interpolation ~at:(Written literal.id)
                  in
                  Option.iter
                    (fun conversions ->
                      State.elaborate state value.id
                        (Template (Tagged { from_template; interpolation_type; conversions })))
                    (find_all
                       (List.map
                          (fun ((interpolated : Syntax.expression), interpolated_type) ->
                            let interpolated_type = State.finalize_type state interpolated_type in
                            let make_from source =
                              Types.make_trait_reference ~arguments:[ Types.Type source ]
                                (Well_known.make_path From)
                            in
                            let convert_from from =
                              Some
                                (Some
                                   (Tables.make_method_call from From_from
                                      ~self_type:interpolation_type ~result:interpolation_type
                                      [ (interpolated, Own) ]))
                            in
                            let view = Types.make_view interpolated_type in
                            if
                              State.is_header state interpolated_type
                              && Places.is_borrowed state.State.resolved state.State.tables
                                   interpolated
                              && Option.is_some
                                   (State.find_evidence state interpolation_type (make_from view))
                            then begin
                              let rec strip_parentheses (written : Syntax.expression) =
                                match written.kind with
                                | Parenthesized inner -> strip_parentheses inner
                                | _ -> written
                              in
                              let place = strip_parentheses interpolated in
                              state.places_without_keyword <-
                                List.filter
                                  (fun (noted, _) -> noted <> place.id)
                                  state.places_without_keyword;
                              Conversions.convert state env ~expression:interpolated
                                (Written interpolated.id) ~actual:interpolated_type ~expected:view;
                              convert_from (make_from view)
                            end
                            else if Types.equal interpolated_type interpolation_type then Some None
                            else
                              let from = make_from interpolated_type in
                              match State.find_evidence state interpolation_type from with
                              | Some _ -> convert_from from
                              | None ->
                                  State.report state
                                    (Interpolation_not_convertible
                                       {
                                         at = Written interpolated.id;
                                         interpolated_type;
                                         interpolation_type;
                                         tag_type;
                                       });
                                  None)
                          interpolations))
              | None ->
                  if not (Types.is_error tag_type) then
                    State.report state (Not_a_tag { at = Written literal.id; tag_type }));
          tag_type
      | _ -> State.make_error_type state (Tag_not_a_type { at = Written tag.last.id }))

and check_owned ~(check_expression : State.check_expression) state env (value : Syntax.expression)
    expected =
  let actual = check_expression state env ~expected value in
  Modes.infer_view_of_borrowed_place state env value ~actual ~expected;
  Conversions.coerce state env value ~actual ~expected;
  Modes.note_owned_value state env value

and is_deferred_element (written : Syntax.expression) =
  match written.kind with
  | If _ | Match _ | Block _ | Lambda _ -> true
  | Parenthesized inner | Mode (_, inner) -> is_deferred_element inner
  | _ -> false

and could_match_viewable state ~viewed actual =
  match (State.normalize state viewed, State.normalize state actual) with
  | _, (Types.Never | Types.Hole | Types.Error _) -> true
  | _, Types.Variable index -> Option.is_none (Unify.find_domain state.unifier index)
  | expected, actual -> (
      let actual =
        match Types.find_viewed actual with
        | Some inner -> inner
        | None -> Option.value (Types.find_list_of_array actual) ~default:actual
      in
      match (expected, actual) with
      | ( Types.Named { path = expected_path; arguments = expected_arguments },
          Types.Named { path = actual_path; arguments = actual_arguments } )
        when Path.equal expected_path actual_path
             && List.length expected_arguments = List.length actual_arguments ->
          List.for_all2
            (fun left right ->
              match (left, right) with
              | Types.Type left, Types.Type right -> could_match_viewable state ~viewed:left right
              | Types.Value _, Types.Value _ -> true
              | _ -> false)
            expected_arguments actual_arguments
      | Types.Tuple expected_elements, Types.Tuple actual_elements
        when List.length expected_elements = List.length actual_elements ->
          List.for_all2
            (fun expected_element actual_element ->
              could_match_viewable state ~viewed:expected_element actual_element)
            expected_elements actual_elements
      | _ -> Types.equal (Types.erase_views expected) (Types.erase_views actual))

and check_owned_elements ~(check_expression : State.check_expression) state env
    (values : Syntax.expression list) expected =
  match Conversions.read_expected_head state expected with
  | Types.Variable undecided when values <> [] ->
      let deferred, direct = List.partition is_deferred_element values in
      let checked = List.map (fun item -> (item, check_expression state env item)) direct in
      let find_view_candidate (item, actual) =
        let actual = State.normalize state actual in
        if Types.is_view actual then Some actual
        else Modes.find_view_of_borrowed_place state env item ~actual
      in
      (match List.find_map find_view_candidate checked with
      | Some view
        when Modes.view_satisfies_goals state undecided view
             && List.for_all
                  (fun (_, actual) ->
                    could_match_viewable state ~viewed:(Types.strip_view view) actual)
                  checked ->
          ignore (State.unify state expected view)
      | _ -> ());
      List.iter
        (fun (item, actual) ->
          Modes.infer_view_of_borrowed_place state env item ~actual ~expected;
          Conversions.coerce state env item ~actual ~expected;
          Modes.note_owned_value state env item)
        checked;
      List.iter (fun item -> check_owned ~check_expression state env item expected) deferred
  | _ -> List.iter (fun item -> check_owned ~check_expression state env item expected) values

and check_tuple_literal ~(check_expression : State.check_expression) state env ?expected
    (_value : Syntax.expression) items =
  let expected_elements =
    Option.bind expected (fun expected ->
        match Types.strip_view (Conversions.read_expected_head state expected) with
        | Types.Tuple elements when List.length elements = List.length items -> Some elements
        | _ -> None)
  in
  match expected_elements with
  | Some elements ->
      List.iter2
        (fun item element -> check_owned ~check_expression state env item element)
        items elements;
      Types.Tuple elements
  | None ->
      let element_types =
        List.map
          (fun item ->
            let actual = check_expression state env item in
            Modes.note_owned_value state env item;
            actual)
          items
      in
      Types.Tuple element_types

and check_list_literal ~(check_expression : State.check_expression) state env ?expected
    (value : Syntax.expression) items =
  let check_items element = check_owned_elements ~check_expression state env items element in
  let from_elements =
    Types.make_trait_reference ~arguments:[] (Well_known.make_path From_elements)
  in
  let expected =
    Option.map
      (fun expected -> Types.strip_view (Conversions.read_expected_head state expected))
      expected
  in
  match expected with
  | Some (Types.Named { path; arguments = [ Types.Type element ] } as collection)
    when Well_known.is List path || Well_known.is Sequence path || Well_known.is Finite_set path ->
      check_items element;
      collection
  | Some (Types.Named { path; arguments = [ Types.Type element; count ] } as array)
    when Well_known.find_builtin_type path = Some Array ->
      (match count with
      | Types.Value (Known count)
        when (not (Z.fits_int count)) || Z.to_int count <> List.length items ->
          State.report state
            (Array_length { at = Written value.id; given = List.length items; count })
      | _ -> ());
      check_items element;
      array
  | Some collection when takes_literal state collection from_elements ->
      let collection =
        if Option.is_some (State.find_evidence state collection from_elements) then collection
        else Types.erase_views collection
      in
      let element =
        Solver.resolve_associated_type state collection from_elements From_elements_element
          ~at:(Written value.id)
      in
      check_items element;
      record_conversion state value (List_element element) collection from_elements
        From_elements_from_elements;
      collection
  | _ ->
      let element = State.make_fresh_type state (List_literal value.id) in
      check_items element;
      Types.make_named (Well_known.make_path List) [ element ]

and check_map_literal ~(check_expression : State.check_expression) state env ?expected
    (value : Syntax.expression) entries =
  let check_entries key value_type =
    match
      (Conversions.read_expected_head state key, Conversions.read_expected_head state value_type)
    with
    | Types.Variable _, _ | _, Types.Variable _ ->
        check_owned_elements ~check_expression state env (List.map fst entries) key;
        check_owned_elements ~check_expression state env (List.map snd entries) value_type
    | _ ->
        List.iter
          (fun (entry_key, entry_value) ->
            check_owned ~check_expression state env entry_key key;
            check_owned ~check_expression state env entry_value value_type)
          entries
  in
  let from_entries = Types.make_trait_reference ~arguments:[] (Well_known.make_path From_entries) in
  let expected =
    Option.map
      (fun expected -> Types.strip_view (Conversions.read_expected_head state expected))
      expected
  in
  match expected with
  | Some (Types.Named { path; arguments = [ Types.Type key; Types.Type value_type ] } as map)
    when Well_known.is Finite_map path ->
      check_entries key value_type;
      map
  | expected ->
      let map =
        match expected with
        | Some collection when takes_literal state collection from_entries ->
            if Option.is_some (State.find_evidence state collection from_entries) then collection
            else Types.erase_views collection
        | _ ->
            Types.make_named (Well_known.make_path Map)
              [
                State.make_fresh_type state (Map_literal value.id);
                State.make_fresh_type state (Map_literal value.id);
              ]
      in
      let at = Core.Written value.id in
      let key = Solver.resolve_associated_type state map from_entries From_entries_key ~at in
      let value_type =
        Solver.resolve_associated_type state map from_entries From_entries_value ~at
      in
      check_entries key value_type;
      record_conversion state value
        (Map_entry { key; value = value_type })
        map from_entries From_entries_from_entries;
      map

and check_modified_capture (state : State.state) env (target : Syntax.modified_capture) =
  let at : Source.origin = Written target.id in
  let refuse declaration name ~is_captured =
    State.report state (Unmodifiable_capture { at; name; is_captured });
    declaration
  in
  let accept_borrowed_capture declaration name type_ =
    State.check_when_final state (fun () ->
        match State.decide_property state Interface.Properties.View type_ with
        | Fails -> ()
        | Holds | Depends_on _ ->
            State.report state
              (Modified_view_capture { at; name; type_ = State.finalize_type state type_ }));
    declaration
  in
  match target.kind with
  | Capture_name name -> (
      match State.find_target state name with
      | Some (Local id) -> (
          let type_ =
            match Hashtbl.find_opt state.locals id with
            | Some local -> State.normalize state local.type_
            | None -> State.raise_bug "a lambda lists a local that nothing declares"
          in
          match Modes.find_immutable_name state name with
          | Some (Captured _) -> refuse (Some id) name.text ~is_captured:true
          | _ when Types.may_modify_captures type_ -> Some id
          | None -> accept_borrowed_capture (Some id) name.text type_
          | Some _ -> refuse (Some id) name.text ~is_captured:false)
      | _ -> refuse None name.text ~is_captured:false)
  | Capture_self -> (
      let self = Some state.definition.id in
      match (Modes.find_immutable_self state env, env.self) with
      | None, Some self_type -> accept_borrowed_capture self "self" self_type
      | None, None -> self
      | Some (Captured _), _ -> refuse self "self" ~is_captured:true
      | Some _, _ -> refuse self "self" ~is_captured:false)

and check_lambda ~(check_expression : State.check_expression) (state : State.state) env ?expected
    (value : Syntax.expression) (parameters : Syntax.lambda_parameter list)
    (modified_captures : Syntax.modified_capture list) body =
  let modified =
    List.sort_uniq compare (List.filter_map (check_modified_capture state env) modified_captures)
  in
  let locals_read_before = state.locals_read in
  state.lambdas <- { id = value.id; modified } :: state.lambdas;
  let annotations =
    List.map
      (fun (parameter : Syntax.lambda_parameter) ->
        Option.map
          (fun (annotation : Syntax.parameter_annotation) ->
            ( annotation,
              Interface.Elaborator.elaborate_mode annotation.mode,
              Interface.Elaborator.elaborate_type (State.read_context state) annotation.type_ ))
          parameter.annotation)
      parameters
  in
  let list_annotated_inputs ~make_unannotated =
    List.map
      (function
        | Some (_, mode, annotated) -> (mode, annotated)
        | None -> (Language.Mode.Read, make_unannotated ()))
      annotations
  in
  let make_untyped unknown =
    List.iter2
      (fun (parameter : Syntax.lambda_parameter) (mode, type_) ->
        Pattern_typing.check_pattern state env parameter.pattern type_ ~mode)
      parameters
      (list_annotated_inputs ~make_unannotated:(fun () -> unknown));
    ignore (Statements.check_block_value ~check_expression state env body);
    unknown
  in
  let check_as (function_type : Types.function_type) =
    List.iter2
      (fun ((parameter : Syntax.lambda_parameter), annotation) (mode, parameter_type) ->
        Option.iter (check_parameter_annotation state ~mode ~input:parameter_type) annotation;
        require_decided_parameter state parameter parameter_type;
        Pattern_typing.check_parameter_pattern state env parameter.pattern parameter_type ~mode)
      (List.combine parameters annotations)
      function_type.parameters;
    let return_type = function_type.return_type in
    let lambda_env = { env with output = Some return_type } in
    let body_type =
      Statements.check_block_value ~check_expression state lambda_env ~expected:return_type body
    in
    Conversions.convert state lambda_env ?expression:(find_block_value body) (Written body.id)
      ~actual:body_type ~expected:return_type;
    Types.Function function_type
  in
  let result =
    match Option.map (Conversions.read_expected_head state) expected with
    | Some (Types.Function function_type)
      when List.length function_type.parameters = List.length parameters ->
        check_as function_type
    | Some (Types.Function function_type) ->
        make_untyped
          (State.make_error_type state
             (Lambda_arity
                {
                  at = Written value.id;
                  given = List.length parameters;
                  function_type = Types.Function function_type;
                  expected = List.length function_type.parameters;
                }))
    | Some ((Types.Error _ | Types.Hole) as unknown) -> make_untyped unknown
    | _ ->
        check_as
          {
            parameters =
              list_annotated_inputs ~make_unannotated:(fun () ->
                  Unify.make_fresh_type state.unifier);
            return_type = Unify.make_fresh_type state.unifier;
            uses = Unify.make_fresh_capability_variable state.unifier;
            costs = [];
            modifies = [];
            views = None;
            may_modify_captures = false;
          }
  in
  state.lambdas <- List.tl state.lambdas;
  let is_passed_to_modifying_parameter =
    match Option.map (Conversions.read_expected_head state) expected with
    | Some expected_type -> Types.may_modify_captures expected_type
    | None -> false
  in
  if modified <> [] && not is_passed_to_modifying_parameter then
    State.report state (Misplaced_modifying_lambda { at = Written value.id });
  let rec list_newer acc list =
    if list == locals_read_before then acc
    else match list with [] -> acc | id :: rest -> list_newer (id :: acc) rest
  in
  let read = list_newer [] state.locals_read in
  let is_outer id = not (State.contains state ~outer:value.id ~inner:id) in
  let captures =
    List.fold_left
      (fun acc id -> if is_outer id && not (List.mem id acc) then acc @ [ id ] else acc)
      [] (read @ modified)
  in
  State.elaborate state value.id
    (Lambda
       {
         captures =
           List.map
             (fun id : (Syntax.id * Core.local) ->
               if id = state.definition.id then (id, Self)
               else
                 match Hashtbl.find_opt state.locals id with
                 | Some local -> (id, Declared { origin = id; name = local.name })
                 | None -> State.raise_bug "a lambda captures a local that nothing declares")
             captures;
         modified;
       });
  result

and check_if ~(check_expression : State.check_expression) state env ?expected
    (test : Syntax.expression) then_ else_ =
  let condition_type =
    Solver.run_in_statement state env (Written test.id) (fun () -> check_expression state env test)
  in
  Conversions.coerce state env test ~actual:condition_type ~expected:Types.bool;
  match else_ with
  | None ->
      let then_type =
        Statements.check_block_value ~check_expression state env ~expected:Types.unit then_
      in
      (match Conversions.read_expected_head state then_type with
      | Types.Never -> ()
      | _ ->
          if not (State.unify state then_type Types.unit) then
            Failures.report_mismatch state (Written then_.id) ~expected:Types.unit ~actual:then_type);
      Types.unit
  | Some else_ ->
      let then_type = Statements.check_block_value ~check_expression state env ?expected then_ in
      let else_type = Statements.check_block_value ~check_expression state env ?expected else_ in
      join state env ~expected
        [
          (then_type, Core.Written then_.id, find_block_value then_);
          (else_type, Core.Written else_.id, find_block_value else_);
        ]

and check_block ~(check_expression : State.check_expression) state env ?expected
    (body : Syntax.block) =
  let type_ = Statements.check_block_value ~check_expression state env ?expected body in
  join state env ~expected [ (type_, Core.Written body.id, find_block_value body) ]

and find_block_value (written : Syntax.block) =
  match List.rev written.statements with
  | { kind = Expression value; _ } :: _ -> Some value
  | _ -> None

and join state env ~expected branches =
  let live =
    List.filter
      (fun (type_, _, _) -> Conversions.read_expected_head state type_ <> Types.Never)
      branches
  in
  match (live, expected) with
  | [], _ -> Types.Never
  | _, Some expected ->
      List.iter
        (fun (actual, span, expression) ->
          Conversions.convert state env ?expression span ~actual ~expected)
        live;
      expected
  | (first, _, _) :: rest, None -> (
      let is_view (type_, _, _) = Types.is_view (Conversions.read_expected_head state type_) in
      let is_borrowed_place ((type_, _, (expression : Syntax.expression option)) as branch) =
        (not (is_view branch))
        && State.is_header state (Conversions.read_expected_head state type_)
        &&
        match expression with
        | Some written -> Places.is_borrowed state.State.resolved state.State.tables written
        | None -> false
      in
      let joined_view =
        match List.find_opt is_view live with
        | Some branch -> Some branch
        | None when env.State.binds_view && List.for_all is_borrowed_place live ->
            Some (List.hd live)
        | None -> None
      in
      match joined_view with
      | Some (view, _, _) ->
          let view = Types.make_view (Conversions.read_expected_head state view) in
          List.iter
            (fun (actual, span, expression) ->
              Conversions.convert state env ?expression span ~actual ~expected:view)
            live;
          view
      | None ->
          List.iter
            (fun (type_, span, _) ->
              if not (State.unify state first type_) then
                Failures.report_mismatch state span ~expected:first ~actual:type_)
            rest;
          first)

and match_ ~(check_expression : State.check_expression) state env ?expected scrutinees arms =
  let check_scrutinee (scrutinee : Syntax.expression) =
    match scrutinee.kind with
    | Mode (Mut, inner) when Option.is_none (Places.find_keyword_operation inner) ->
        let checked = check_expression state env inner in
        let actual = Modes.read_mutated_type state inner checked in
        State.record state scrutinee actual;
        Modes.check_keyword_operand state env ~keyword:scrutinee ~mutates:true inner;
        actual
    | _ ->
        let checked = check_expression state env scrutinee in
        Types.strip_mut (State.normalize state checked)
  in
  let types =
    List.map
      (fun (scrutinee : Syntax.expression) ->
        ( scrutinee,
          Solver.run_in_statement state env (Written scrutinee.id) (fun () ->
              check_scrutinee scrutinee) ))
      scrutinees
  in
  let branch_types =
    List.map
      (fun (arm : Syntax.arm) ->
        if List.length arm.patterns <> List.length types then
          let unknown =
            State.make_error_type state
              (Arm_pattern_count
                 {
                   at = Written arm.id;
                   given = List.length arm.patterns;
                   expected = List.length types;
                 })
          in
          List.iter
            (fun written ->
              Pattern_typing.check_pattern state env written unknown ~mode:Language.Mode.Read)
            arm.patterns
        else
          List.iter2
            (fun written (scrutinee, type_) ->
              Pattern_typing.check_pattern state env written type_
                ~mode:
                  (Places.classify_scrutinee_mode state.State.resolved state.State.tables scrutinee))
            arm.patterns types;
        Option.iter
          (fun guard -> Conversions.check_against_type ~check_expression state env guard Types.bool)
          arm.guard;
        ( check_arm_value ~check_expression state env ?expected arm.body,
          Core.Written arm.body.id,
          match arm.body.kind with Expression value -> Some value | _ -> None ))
      arms
  in
  join state env ~expected branch_types

and check_arm_value ~(check_expression : State.check_expression) state env ?expected
    (body : Syntax.statement) =
  match body.kind with
  | Expression value -> check_expression state env ?expected value
  | _ ->
      ignore (Statements.check_statement ~check_expression state env body ~last:false);
      Types.unit

and check_collection_element ~(check_expression : State.check_expression) state env
    ~(quantifier : Syntax.expression) (collection : Syntax.expression) =
  let collection_type = Conversions.read_checked_head ~check_expression state env collection in
  match (collection.kind, collection_type) with
  | ( Range { start = Some _; stop = Some _; inclusive; _ },
      Types.Named { path; arguments = [ Types.Type element ] } )
    when Well_known.is Range path ->
      Statements.record_integer_range state ~loop:quantifier.id ~owner:Range_of_quantifier
        ~admits_integer:true collection element ~inclusive;
      element
  | _, (Types.Error _ | Types.Hole) -> collection_type
  | _ -> (
      let at = Core.Written collection.id in
      match
        Statements.find_elements_loop state ~cause:(Quantifier at) ~at collection_type
          Language.Mode.Read
      with
      | Some (loop, element, _) ->
          State.elaborate state quantifier.id (Loop loop);
          element
      | None ->
          State.make_error_type state
            (Not_iterable_quantifier { at; type_ = State.make_shown state collection_type }))
