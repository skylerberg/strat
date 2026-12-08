type matching = {
  matched : (Syntax.argument * int) list;
  unmatched : Syntax.argument list;
  left_out : string list;
  error : Types.ty option;
}

let check_arguments_alone ~(check_expression : State.check_expression) state env
    (arguments : Syntax.argument list) (unknown : Types.ty) =
  (match unknown with
  | Types.Error _ | Types.Hole -> ()
  | _ -> State.raise_bug "arguments without parameters checked against `%s`" (Types.show unknown));
  List.iter
    (fun (argument : Syntax.argument) ->
      match argument.value.kind with
      | Lambda _ -> ignore (check_expression state env ~expected:unknown argument.value)
      | _ -> ignore (State.unify state (check_expression state env argument.value) unknown))
    arguments;
  unknown

let make_arity_error state site ~has_receiver (value : Syntax.expression) ~parameter_count
    ~argument_count =
  State.make_error_type state
    (Argument_count
       {
         at = Written value.id;
         callee =
           (match Argument_matching.find_owner site with
           | Some owner -> Fields_of owner
           | None when has_receiver -> Method_besides_self
           | None -> Plain_function);
         expected = parameter_count;
         given = argument_count;
       })

let rec check_modifying_function_use (state : State.state) (written : Syntax.expression) =
  match written.kind with
  | Parenthesized inner -> check_modifying_function_use state inner
  | Name name -> (
      match Modes.find_immutable_name state name with
      | Some (Captured _) ->
          State.report state
            (Unlisted_modifying_capture { at = Written written.id; name = name.text })
      | Some (Read_only _ | Not_a_place) | None -> ())
  | Lambda _ -> ()
  | _ ->
      State.report state
        (Copied_modifying_function { at = Written written.id; copy = Computed_copy })

let rec check_function_value_call ~(check_expression : State.check_expression) state env
    (value : Syntax.expression) (callee : Syntax.expression) arguments =
  let callee_type = Conversions.read_checked_head ~check_expression state env callee in
  match callee_type with
  | Types.Function function_type when List.length function_type.parameters <> List.length arguments
    ->
      check_arguments_alone ~check_expression state env arguments
        (make_arity_error state Argument_matching.Call ~has_receiver:false value
           ~parameter_count:(List.length function_type.parameters)
           ~argument_count:(List.length arguments))
  | Types.Function function_type -> (
      if function_type.may_modify_captures then check_modifying_function_use state callee;
      let label_errors =
        List.filter_map
          (fun (argument : Syntax.argument) ->
            Option.map
              (fun (label : Syntax.name) ->
                State.make_error_type state (Label_in_indirect_call { label = Written label.id }))
              argument.label)
          arguments
      in
      let check_no_mut_in_parameter (value : Syntax.expression) type_ =
        State.check_when_final state (fun () ->
            let type_ = State.normalize state type_ in
            if
              (not (Types.contains_unsolved type_))
              && (not (Types.is_error type_))
              && State.decide_property state Holds_mut type_ = Holds
            then
              State.report state
                (Interface (Misplaced_mut { at = Written value.id; place = Mut_in_parameter })))
      in
      let checked =
        List.mapi
          (fun index (argument : Syntax.argument) ->
            let mode, parameter = List.nth function_type.parameters index in
            let mode =
              check_passed ~check_expression state env argument.value
                ~recipient:Catalog.Inference.Function_value ~mode parameter
            in
            check_no_mut_in_parameter argument.value parameter;
            { Tables.expression = argument.value; core_argument_index = index; mode })
          arguments
      in
      match label_errors with
      | error :: _ -> error
      | [] ->
          let result = function_type.return_type in
          State.elaborate state value.id
            (Call
               {
                 callee = Indirect;
                 arguments = checked;
                 omitted_defaults = [];
                 callee_result = result;
               });
          result)
  | Types.Error _ | Types.Hole ->
      check_arguments_alone ~check_expression state env arguments callee_type
  | _ ->
      check_arguments_alone ~check_expression state env arguments
        (State.make_error_type state
           (Not_callable { at = Written callee.id; callee = State.make_shown state callee_type }))

and check_argument ~(check_expression : State.check_expression) state env value
    (parameter : Types.parameter_info) =
  check_passed ~check_expression state env value
    ~recipient:(Catalog.Inference.Named_parameter parameter.name) ~mode:parameter.mode
    parameter.type_

and check_passed ~(check_expression : State.check_expression) state env (value : Syntax.expression)
    ~recipient ~(mode : Language.Mode.t) type_ =
  let accepts_mut_value =
    mode = Language.Mode.Own
    &&
    match Conversions.read_expected_head state type_ with
    | Types.Variable _ -> true
    | head -> Types.is_mut head
  in
  let inner =
    match value.kind with
    | Mode (Mut, _) when accepts_mut_value -> value
    | Mode (_, inner) when Option.is_none (Places.find_keyword_operation inner) -> inner
    | _ -> value
  in
  let satisfies_bounds path arguments =
    let generics = Instantiation.read_type_generics state path in
    if List.length generics <> List.length arguments then true
    else
      let substitution = Types.make_substitution generics arguments in
      List.for_all
        (fun (subject, bound) -> Option.is_some (State.find_evidence state subject bound))
        (Interface.Impls.list_required_bounds generics substitution)
  in
  let rec view_parts type_ =
    match State.normalize state type_ with
    | Types.Named { path; arguments } as known when not (Types.is_view known) ->
        let arguments =
          List.fold_left
            (fun (prefix, remaining) argument ->
              match remaining with
              | [] -> (prefix, [])
              | _ :: suffix ->
                  let viewed =
                    match argument with
                    | Types.Type inner ->
                        let inner = view_parts inner in
                        Types.Type
                          (if State.is_header state inner then Types.make_view inner else inner)
                    | Types.Value _ as count -> count
                  in
                  let chosen =
                    if
                      viewed = argument
                      || satisfies_bounds path (List.rev_append prefix (viewed :: suffix))
                    then viewed
                    else argument
                  in
                  (chosen :: prefix, suffix))
            ([], arguments) arguments
          |> fst |> List.rev
        in
        Types.Named { path; arguments }
    | other -> other
  in
  let rec list_tail_expressions (written : Syntax.expression) =
    match written.kind with
    | Parenthesized inner -> list_tail_expressions inner
    | Block body -> list_block_tail_expressions body
    | If { then_; else_ = Some else_; _ } ->
        list_block_tail_expressions then_ @ list_block_tail_expressions else_
    | Match { arms; _ } ->
        List.concat_map
          (fun (arm : Syntax.arm) ->
            match arm.body.kind with Expression value -> list_tail_expressions value | _ -> [])
          arms
    | _ -> [ written ]
  and list_block_tail_expressions (body : Syntax.block) =
    match List.rev body.statements with
    | { kind = Expression value; _ } :: _ -> list_tail_expressions value
    | _ -> []
  in
  let rec is_branching (written : Syntax.expression) =
    match written.kind with
    | If _ | Match _ | Block _ -> true
    | Parenthesized inner -> is_branching inner
    | _ -> false
  in
  let is_value_construction (written : Syntax.expression) =
    match written.kind with
    | List _ | Map _ -> true
    | Call ({ kind = Name { case = Upper; _ } | Member (_, { case = Upper; _ }); _ }, _) -> true
    | _ -> false
  in
  let is_dataless_variant (written : Syntax.expression) =
    match written.kind with
    | Name { case = Upper; _ } | Member (_, { case = Upper; _ }) -> true
    | _ -> false
  in
  let is_diverging_tail (written : Syntax.expression) =
    match written.kind with Return _ | Break | Continue | Unreachable | Todo -> true | _ -> false
  in
  let expected =
    match mode with
    | Read ->
        let head = Conversions.read_expected_head state type_ in
        let live_tails =
          List.filter (fun tail -> not (is_diverging_tail tail)) (list_tail_expressions inner)
        in
        let has_construction = List.exists is_value_construction live_tails in
        if State.is_header state head then
          if is_branching inner then
            let viewed = if has_construction then view_parts type_ else type_ in
            Types.make_view viewed
          else if has_construction then view_parts type_
          else type_
        else if
          has_construction
          && List.for_all
               (fun tail -> is_value_construction tail || is_dataless_variant tail)
               live_tails
        then view_parts type_
        else type_
    | Mut | Own -> type_
  in
  let checked = check_expression state env ~expected inner in
  let actual = if mode = Mut then Modes.read_mutated_type state inner checked else checked in
  if inner != value then begin
    State.record state value actual;
    Modes.check_keyword_operand state env ~keyword:value ~mutates:false inner
  end;
  if Types.may_modify_captures (State.normalize state actual) then
    check_modifying_function_use state inner;
  if mode = Own then Modes.infer_view_of_borrowed_place state env value ~actual ~expected:type_;
  Conversions.coerce state env ~argument:mode value ~actual ~expected:type_;
  Modes.check_mode state env value ~recipient mode actual;
  mode

and match_arguments state site (value : Syntax.expression) (parameters : Types.parameter_info list)
    (arguments : Syntax.argument list) =
  let rec find_name (expression : Syntax.expression) =
    match expression.kind with
    | Name last -> Some last.text
    | Mode (_, inner) -> find_name inner
    | _ -> None
  in
  let indexes =
    Argument_matching.list_indexes state site
      ~parameter_names:
        (List.map (fun (parameter : Types.parameter_info) -> parameter.name) parameters)
      (List.map
         (fun (argument : Syntax.argument) ->
           {
             Argument_matching.label = argument.label;
             punned = find_name argument.value;
             origin = Written argument.value.id;
           })
         arguments)
  in
  let assignments = List.combine arguments (List.map Result.to_option indexes) in
  let is_given index = List.exists (fun (_, given) -> given = Some index) assignments in
  let argument_error =
    List.find_map (function Error error -> Some error | Ok _ -> None) indexes
  in
  let missing_errors =
    match argument_error with
    | Some _ -> []
    | None ->
        List.filter_map Fun.id
          (List.mapi
             (fun index (parameter : Types.parameter_info) ->
               if is_given index || parameter.has_default then None
               else
                 Some
                   (State.make_error_type state
                      (Missing_parameter { at = Written value.id; parameter = parameter.name })))
             parameters)
  in
  {
    matched =
      List.filter_map
        (fun (argument, index) -> Option.map (fun index -> (argument, index)) index)
        assignments;
    unmatched =
      List.filter_map
        (fun (argument, index) -> if Option.is_none index then Some argument else None)
        assignments;
    left_out =
      List.filter_map Fun.id
        (List.mapi
           (fun index (parameter : Types.parameter_info) ->
             if (not (is_given index)) && parameter.has_default then Some parameter.name else None)
           parameters);
    error =
      (match argument_error with Some _ -> argument_error | None -> List.nth_opt missing_errors 0);
  }

and check_arguments ~(check_expression : State.check_expression) state env site
    (value : Syntax.expression) (parameters : Types.parameter_info list)
    ~(declared : Types.parameter_info list) ~flatten (arguments : Syntax.argument list)
    ~has_receiver =
  if List.length arguments > List.length parameters then
    Error
      (check_arguments_alone ~check_expression state env arguments
         (make_arity_error state site ~has_receiver value ~parameter_count:(List.length parameters)
            ~argument_count:(List.length arguments)))
  else
    let { matched; unmatched; left_out; error } =
      match_arguments state site value parameters arguments
    in
    let is_lambda ((argument : Syntax.argument), _) =
      match argument.value.kind with Lambda _ -> true | _ -> false
    in
    let is_checked_late (_, index) =
      match (List.nth declared index).type_ with
      | Types.Projection _ -> true
      | Types.Parameter _ -> (List.nth parameters index).mode = Read
      | _ -> false
    in
    let check ((argument : Syntax.argument), index) =
      let parameter = List.nth parameters index in
      let parameter = { parameter with type_ = flatten parameter.type_ } in
      let mode = check_argument ~check_expression state env argument.value parameter in
      (match site with
      | Argument_matching.Construction _ -> ()
      | _ ->
          State.check_when_final state (fun () ->
              let type_ = State.finalize_type state parameter.type_ in
              if
                (not (Types.contains_unsolved type_))
                && (not (Types.is_error type_))
                && State.decide_property state Holds_mut type_ = Holds
              then
                State.report state
                  (Interface
                     (Misplaced_mut { at = Written argument.value.id; place = Mut_in_parameter }))));
      {
        Tables.expression = argument.value;
        core_argument_index = (if has_receiver then index + 1 else index);
        mode;
      }
    in
    let values, lambdas = List.partition (fun pair -> not (is_lambda pair)) matched in
    let late, others = List.partition is_checked_late values in
    let others = List.map check others in
    let late = List.map check late in
    let lambdas = List.map check lambdas in
    match (error, unmatched) with
    | Some error, _ -> Error (check_arguments_alone ~check_expression state env unmatched error)
    | None, _ :: _ -> State.raise_bug "an argument has no parameter, and no diagnostic says why"
    | None, [] ->
        let order = List.map (fun ((argument : Syntax.argument), _) -> argument.value.id) matched in
        Ok
          ( List.filter_map
              (fun id ->
                List.find_opt
                  (fun (checked : Tables.argument) -> checked.expression.id = id)
                  (others @ late @ lambdas))
              order,
            left_out )

and check_record_update ~(check_expression : State.check_expression) state env
    (value : Syntax.expression) (base : Syntax.expression) updates =
  let base_type = Conversions.read_checked_head ~check_expression state env base in
  (match List.assoc_opt value.id state.keyword_modes with
  | None -> Modes.note_owned_value state env base
  | Some Mut when Places.is_place state.State.resolved state.State.tables base ->
      State.report state (Mut_base_of_with { at = Written base.id })
  | Some (Own | Mut) -> ()
  | Some Read -> State.raise_bug "a mode keyword recorded as `Read`");
  let written =
    List.filter_map
      (fun (update : Syntax.update) ->
        match update.kind with Update { path; value } -> Some (path, value) | Update_error -> None)
      updates
  in
  State.elaborate state value.id
    (Record_update
       {
         paths =
           check_updates ~check_expression state env value ~at:(Core.Written value.id) base_type
             written;
       });
  base_type

and check_updates ~(check_expression : State.check_expression) state env (value : Syntax.expression)
    ~at record_type (updates : (Syntax.name list * Syntax.expression) list) =
  match
    Callees.find_record_fields state at (Conversions.read_actual_head state value record_type)
  with
  | Error unknown ->
      ignore
        (check_arguments_alone ~check_expression state env
           (List.map make_update_argument updates)
           unknown);
      []
  | Ok (path, fields) ->
      ignore (Callees.find_opaque_error state at path record_type);
      let parameters = Callees.make_field_parameters ~keeps_unlisted:true fields in
      let groups = group_updates updates in
      let { matched; unmatched; error; _ } =
        match_arguments state
          (Construction (Type_named (State.zonk state record_type)))
          value parameters (List.map fst groups)
      in
      Option.iter
        (fun error -> ignore (check_arguments_alone ~check_expression state env unmatched error))
        error;
      List.concat_map
        (fun ((argument : Syntax.argument), index) ->
          let declared = List.nth parameters index in
          let parameter =
            {
              declared with
              type_ = Solver.flatten state (Bound { at; of_type = None }) declared.type_;
            }
          in
          match List.assq argument groups with
          | [] ->
              ignore (check_argument ~check_expression state env argument.value parameter);
              [ (argument.value.id, [ parameter.name ]) ]
          | nested ->
              let at =
                match argument.label with Some label -> Core.Written label.id | None -> at
              in
              List.map
                (fun (id, path) -> (id, parameter.name :: path))
                (check_updates ~check_expression state env value ~at parameter.type_ nested))
        matched

and make_update_argument ((path : Syntax.name list), value) : Syntax.argument =
  { label = List.nth_opt path 0; value }

and group_updates (updates : (Syntax.name list * Syntax.expression) list) =
  match updates with
  | [] -> []
  | ((([] | [ _ ]), _) as update) :: rest -> (make_update_argument update, []) :: group_updates rest
  | (((field : Syntax.name) :: _ :: _, _) as first) :: _ ->
      let is_inside (names, _) =
        match names with (name : Syntax.name) :: _ :: _ -> name.text = field.text | _ -> false
      in
      let inside, outside = List.partition is_inside updates in
      ( make_update_argument first,
        List.filter_map
          (fun (names, written) ->
            match names with _ :: rest -> Some (rest, written) | [] -> None)
          inside )
      :: group_updates outside
