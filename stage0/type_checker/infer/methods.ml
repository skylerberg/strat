let report_missing_receiver state env (value : Syntax.expression) arguments =
  Calls.check_arguments_alone state env arguments
    (State.make_error_type state (Receiver_missing_in_full_call { at = Written value.id }))

let rec check_resolved_call state env (value : Syntax.expression) (resolved : Callees.resolved)
    arguments =
  match resolved with
  | Prepared prepared -> check_prepared_call state env value prepared arguments
  | Method_in_full { method_path; self_type; mode; expected } ->
      check_method_in_full state env ?expected value ~method_path ~self_type ~mode arguments
  | Unknown unknown -> Calls.check_arguments_alone state env arguments unknown
  | Rejected error -> error

and check_method_in_full state env ?expected (value : Syntax.expression) ~method_path ~self_type
    ~mode (arguments : Syntax.argument list) =
  match arguments with
  | [] | { label = Some _; _ } :: _ -> report_missing_receiver state env value arguments
  | receiver :: rest ->
      let inner =
        match receiver.value.kind with
        | Mode (_, inner) when Option.is_none (Places.find_keyword_operation inner) -> inner
        | _ -> receiver.value
      in
      let receiver_type = Hooks.check_expression state env inner in
      let receiver_head = Conversions.read_actual_head state inner receiver_type in
      if inner != receiver.value then begin
        State.record state receiver.value receiver_type;
        Modes.check_keyword_operand state env ~keyword:receiver.value ~mutates:false inner
      end;
      let receiver_as_self =
        match Types.find_list_of_array receiver_head with
        | Some list when Types.is_well_known List self_type -> list
        | _ -> receiver_type
      in
      if not (State.unify ~modulo_views:true state receiver_as_self self_type) then
        Failures.report_mismatch state (Written inner.id) ~expected:self_type ~actual:receiver_type;
      Modes.check_mode state env receiver.value
        ~recipient:(Catalog.Inference.Named_parameter "self") mode receiver_type;
      check_resolved_call state env value
        (Callees.prepare_method_with_receiver state env ?expected value ~receiver:receiver.value
           ~receiver_type method_path)
        rest

and check_prepared_call state env (value : Syntax.expression) (prepared : Callees.prepared)
    arguments =
  let receiver_and_arguments =
    match (prepared.receiver, arguments) with
    | No_receiver, _ -> Ok (None, arguments)
    | Checked_receiver receiver, _ -> Ok (Some receiver, arguments)
    | Written_receiver parameter, ({ Syntax.label = None; _ } as receiver) :: rest ->
        let mode = Calls.check_argument state env receiver.value parameter in
        Ok (Some { Tables.expression = receiver.value; core_argument_index = 0; mode }, rest)
    | Written_receiver _, ([] | { label = Some _; _ } :: _) ->
        Error (report_missing_receiver state env value arguments)
  in
  match receiver_and_arguments with
  | Error error -> error
  | Ok (receiver, arguments) -> (
      match
        Calls.check_arguments state env prepared.site value prepared.parameters
          ~declared:prepared.declared ~flatten:prepared.flatten arguments
          ~has_receiver:(Option.is_some receiver)
      with
      | Error error -> error
      | Ok (checked, left_out) ->
          Callees.finish_call state env value prepared.completion
            (Option.to_list receiver @ checked)
            left_out)

let check_specification_function state env (value : Syntax.expression)
    (function_ : Core.specification_function) (arguments : Syntax.argument list) =
  State.elaborate state value.id (Specification_call (Specification_function function_));
  List.iter
    (fun (argument : Syntax.argument) ->
      match function_ with
      | Log -> Clauses.require_integer state env argument.value ~subject:Log_argument
      | Power -> Clauses.require_integer state env argument.value ~subject:Power_argument
      | Callback_cost _ | Calls -> ignore (Hooks.check_expression state env argument.value)
      | Callback_ensures -> State.raise_bug "`.ensures` checked as an integer function")
    arguments;
  Types.Integer

let check_callback_ensures state env (value : Syntax.expression) (base : Syntax.expression)
    (arguments : Syntax.argument list) =
  let at : Core.origin = Written value.id in
  let reject diagnostic =
    Calls.check_arguments_alone state env arguments (State.make_error_type state diagnostic)
  in
  let base_type = Conversions.read_actual_head state base (Hooks.check_expression state env base) in
  match (base.kind, base_type) with
  | Name last, Types.Function function_type
    when match State.find_local state last with
         | Some { binding = Parameter; _ } -> true
         | _ -> false -> (
      let expected =
        List.concat_map
          (fun ((mode : Language.Mode.t), input) ->
            match mode with Mut -> [ input; input ] | Read | Own -> [ input ])
          function_type.inputs
        @ if Types.equal function_type.output Types.unit then [] else [ function_type.output ]
      in
      match List.find_map (fun (argument : Syntax.argument) -> argument.label) arguments with
      | _ when not env.specification ->
          Calls.check_arguments_alone state env arguments
            (Types.Error
               (State.report_specification_only state
                  (Callback_ensures_in_code { at; name = last.text })))
      | Some label ->
          Calls.check_arguments_alone state env arguments
            (State.make_error_type state
               (Callback_ensures_label { at = Written label.id; name = last.text }))
      | None when List.length expected <> List.length arguments ->
          reject
            (Callback_ensures_arity
               {
                 at;
                 name = last.text;
                 inputs = List.map fst function_type.inputs;
                 has_result = not (Types.equal function_type.output Types.unit);
                 given = List.length arguments;
               })
      | None ->
          List.iter2
            (fun (argument : Syntax.argument) expected_type ->
              Hooks.check state env argument.value expected_type)
            arguments expected;
          State.elaborate state value.id
            (Specification_call (Specification_function Callback_ensures));
          Types.bool)
  | Name last, Types.Function _ -> reject (Ensures_of_non_parameter { at; name = last.text })
  | _, (Types.Error _ as error) -> Calls.check_arguments_alone state env arguments error
  | _ -> reject (Ensures_without_function { at; base = State.make_shown state base_type })

let check_method_cost state (value : Syntax.expression) (metric : Language.Metric.t)
    (type_ : Types.ty) (member : Syntax.name) =
  match Interface.Elaborator.list_bound_methods (State.read_context state) type_ member.text with
  | [ { self_type; trait; name } ] ->
      State.elaborate state value.id
        (Specification_call (Method_cost { metric; trait; name; self_type }));
      Types.Integer
  | [] ->
      State.make_error_type state
        (No_bound_method
           { at = Written member.id; type_ = State.normalize_known state type_; name = member.text })
  | _ :: _ :: _ ->
      State.make_error_type state
        (Ambiguous_cost_method
           {
             at = Written member.id;
             type_ = State.normalize_known state type_;
             name = member.text;
             metric;
           })

let check_callee_cost state env (value : Syntax.expression) (metric : Language.Metric.t)
    (arguments : Syntax.argument list) =
  let report_not_a_callee operand =
    State.make_error_type state (Cost_operand_not_callee { at = Written value.id; metric; operand })
  in
  match arguments with
  | [ { value = { kind = Member (base, member); _ }; _ } ] -> (
      match Interface.Elaborator.find_bounded_type (State.read_context state) base with
      | Some type_ -> check_method_cost state value metric type_ member
      | None -> report_not_a_callee Operand_is_neither)
  | [ { value = { kind = Name last; _ } as operand; _ } ] -> (
      match
        ( State.find_target state last,
          Option.map (Conversions.read_actual_head state operand) (State.find_local_type state last)
        )
      with
      | ( Some (Local _),
          (Some (Types.Function _ | Types.Variable _ | Types.Hole | Types.Error _) | None) ) ->
          check_specification_function state env value (Callback_cost metric) arguments
      | Some (Local _), Some other ->
          report_not_a_callee
            (Local_of_type { name = last.text; type_ = State.normalize_known state other })
      | _ -> report_not_a_callee (Name_is_neither last.text))
  | _ -> report_not_a_callee Operand_is_neither

let check_method_call state env ?expected (value : Syntax.expression) (base : Syntax.expression)
    (member : Syntax.name) ~type_arguments arguments =
  let written_receiver_type =
    let head = Conversions.read_expected_head state (Hooks.check_expression state env base) in
    if Name_lookup.has_sealed_method state head member.text then head
    else
      Solver.decide_default state ~site:Method_call ~at:(Written value.id)
        (Conversions.read_actual_head state base head)
  in
  let receiver_type =
    Conversions.read_expected_head state (Types.strip_view written_receiver_type)
  in
  match receiver_type with
  | Types.Error _ | Types.Hole ->
      List.iter
        (fun (argument : Syntax.argument) ->
          ignore (Hooks.check_expression state env argument.value))
        arguments;
      receiver_type
  | _ ->
      check_resolved_call state env value
        (Callees.resolve_method_call state env ?expected value ~base ~written_receiver_type
           ~receiver_type member ~type_arguments)
        arguments

let check_named_method_call state env ?expected (value : Syntax.expression)
    (callee : Syntax.expression) ({ name; target; type_arguments } : Resolve.head)
    (arguments : Syntax.argument list) =
  match target with
  | Old -> (
      match arguments with
      | [ argument ] ->
          State.elaborate state value.id (Specification_call Old);
          Hooks.check_expression state env ?expected argument.value
      | _ ->
          Calls.check_arguments_alone state env arguments
            (State.make_error_type state
               (Old_arity { at = Written value.id; given = List.length arguments })))
  | Final -> (
      let names_result (argument : Syntax.expression) =
        match argument.kind with
        | Name name -> State.find_target state name = Some Result_value
        | _ -> false
      in
      match (arguments, env.output) with
      | [ argument ], Some (Lends part) when names_result argument.value ->
          ignore (Hooks.check_expression state env argument.value);
          let part = State.normalize state part in
          state.tables.resolutions.(value.id) <- Some Specification_value;
          State.elaborate state value.id (Specification_call Final);
          part
      | _ ->
          Calls.check_arguments_alone state env arguments
            (State.make_error_type state (Final_misused { at = Written value.id })))
  | Identical -> (
      match arguments with
      | [ first; second ] ->
          State.elaborate state value.id (Specification_call Identical);
          let first_type = Hooks.check_expression state env first.value in
          let second_type = Hooks.check_expression state env ~expected:first_type second.value in
          if not (State.unify ~ignores_views:true state first_type second_type) then
            Failures.report_mismatch state (Written second.value.id) ~expected:first_type
              ~actual:second_type;
          Types.bool
      | _ ->
          Calls.check_arguments_alone state env arguments
            (State.make_error_type state
               (Identical_arity { at = Written value.id; given = List.length arguments })))
  | Specification_function (Call_cost metric) -> check_callee_cost state env value metric arguments
  | Specification_function Log -> check_specification_function state env value Log arguments
  | Specification_function Power -> check_specification_function state env value Power arguments
  | Specification_function Calls -> check_specification_function state env value Calls arguments
  | Definition (Type, path) -> (
      match Instantiation.check_named_type state callee path type_arguments with
      | Types.Named { arguments = type_arguments; _ } ->
          check_resolved_call state env value
            (Callees.prepare_construction state ?expected ~type_arguments value path None)
            arguments
      | Types.Error _ as error -> Calls.check_arguments_alone state env arguments error
      | _ ->
          check_resolved_call state env value
            (Callees.prepare_construction state ?expected value path None)
            arguments)
  | Variant (type_path, variant) ->
      check_resolved_call state env value
        (Callees.prepare_construction state ?expected value type_path (Some variant))
        arguments
  | Definition ((Function | Theorem), path) -> (
      match Instantiation.find_function_signature state.signatures state.lookups path with
      | Some signature ->
          check_resolved_call state env value
            (Callees.prepare_function state ?expected value path signature
               ~type_arguments:(Option.value ~default:[] type_arguments))
            arguments
      | None -> State.raise_bug "`%s` has no signature" (Path.show path))
  | Definition ((Trait | Capability), _) | Type_parameter _ | Capability_parameter _ ->
      Calls.check_arguments_alone state env arguments
        (State.make_error_type state
           (Not_a_function_or_type { at = Written callee.id; name = name.text }))
  | Local _ | Law_parameter _ | Value_parameter _
  | Definition (Constant, _)
  | Field _ | Result_value | Visited ->
      Calls.check_function_value_call state env value callee arguments
  | Binding | Module _ -> State.raise_bug "the name `%s` is not resolved" name.text

let check_call state env ?expected (value : Syntax.expression) (callee : Syntax.expression)
    (arguments : Syntax.argument list) : Types.ty =
  match (callee.kind, State.find_head state callee) with
  | Member (base, { text = "ensures"; _ }), None ->
      check_callback_ensures state env value base arguments
  | Member (base, member), None -> (
      match Instantiation.find_static state base with
      | Some (Static_type type_) ->
          check_resolved_call state env value
            (Callees.resolve_static_call state ?expected value type_ member arguments)
            arguments
      | Some (Static_trait (trait, trait_arguments)) ->
          check_resolved_call state env value
            (Callees.resolve_trait_call_in_full state value trait ~trait_arguments member)
            arguments
      | Some (Static_capability capability) ->
          check_resolved_call state env value
            (Callees.resolve_capability_call state value capability member)
            arguments
      | None -> check_method_call state env ?expected value base member ~type_arguments:[] arguments
      )
  | Bracket ({ kind = Member (base, member); _ }, items), _
    when state.resolved.brackets.(callee.id) = Some Method_bracket ->
      check_method_call state env ?expected value base member ~type_arguments:items arguments
  | _, Some resolution ->
      check_named_method_call state env ?expected value callee resolution arguments
  | _, None -> Calls.check_function_value_call state env value callee arguments
