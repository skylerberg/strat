let rec check_expression (state : State.state) (env : State.env) ?expected
    (value : Syntax.expression) : Types.ty =
  let env =
    match value.kind with
    | If _ | Match _ | Block _ | Parenthesized _ -> env
    | _ -> if env.binds_view then { env with binds_view = false } else env
  in
  let type_ = check_expression_kind state env ?expected value in
  State.record state value type_;
  State.note_compiled_expression state env value;
  match State.resolve state type_ with
  | Types.Variable index
    when env.specification
         && (not (Hashtbl.mem state.unifier.specification_unknowns index))
         && State.is_within state type_ Types.integer_types ->
      Conversions.coerce state env value ~actual:type_ ~expected:Types.Integer;
      Types.Integer
  | _ -> type_

and check_expression_kind state env ?expected (value : Syntax.expression) : Types.ty =
  match value.kind with
  | Integer number ->
      State.elaborate state value.id (Literal (Integer_value number));
      Pattern_typing.check_integer_literal state env ?expected value number
  | Float number ->
      let significand = number.significand and exponent = number.exponent in
      let rounded_float32 = Literals.round_float32 ~significand ~exponent
      and rounded_float64 = Literals.round_float64 ~significand ~exponent in
      let report_too_large target =
        State.add_diagnostic state (Float_too_large { at = Written value.id; target })
      in
      let type_ =
        match
          List.filter_map
            (fun (builtin, rounded) -> Option.map (fun _ -> builtin) rounded)
            [ (Language.Builtin_type.Float32, rounded_float32); (Float64, rounded_float64) ]
        with
        | [] -> Types.Error (report_too_large (Exactly (Types.make_builtin Float64)))
        | allowed ->
            State.make_literal_type state value allowed ~report_excluded:(fun excluded ->
                report_too_large (State.make_shown state excluded))
      in
      State.check_when_final state (fun () ->
          Option.iter
            (fun rounded -> State.elaborate state value.id (Literal (Float_value rounded)))
            (if Types.is_builtin Float32 (State.finalize_type state type_) then rounded_float32
             else rounded_float64));
      type_
  | String literal -> (
      match Pattern_typing.find_character_tag state literal with
      | Some builtin -> Pattern_typing.check_character_literal state value.id literal builtin
      | None -> Values.check_string_literal ~check_expression state env ?expected value literal)
  | True | False -> Types.bool
  | Todo -> ( match expected with Some expected -> expected | None -> Types.Hole)
  | Unreachable ->
      State.reject_in_formula state env (Written value.id) Unreachable_expression;
      Types.Never
  | Break | Continue ->
      State.reject_in_formula state env (Written value.id)
        (match value.kind with Break -> Break_expression | _ -> Continue_expression);
      Types.Never
  | Self_value -> (
      state.locals_read <- state.definition.id :: state.locals_read;
      match env.self with
      | Some self -> self
      | None -> State.make_error_type state (Self_outside_method { at = Written value.id }))
  | Self_type_value -> State.make_error_type state (Self_type_as_value { at = Written value.id })
  | Name name | Resolved { name; _ } -> (
      match State.find_head state value with
      | Some resolution -> Name_lookup.check_name state env value resolution
      | None -> State.raise_bug "the name `%s` is not resolved" name.text)
  | Member (base, member) -> (
      match State.find_head state value with
      | Some resolution -> Name_lookup.check_name state env value resolution
      | None -> check_member_value state env value base member)
  | Bracket (base, items) -> check_bracket state env ?expected value base items
  | Call (callee, arguments) ->
      Methods.check_call ~check_expression state env ?expected value callee arguments
  | Try inner -> Operators.try_ ~check_expression state env value inner
  | With (base, updates) -> Calls.check_record_update ~check_expression state env value base updates
  | Prefix (operator, inner) ->
      Operators.check_prefix ~check_expression state env ?expected value operator inner
  | Mode (mode, inner) -> (
      match Places.find_keyword_operation inner with
      | Some (call_id, _) ->
          state.keyword_modes <-
            (call_id, match mode with Mut -> Language.Mode.Mut | Own -> Language.Mode.Own)
            :: state.keyword_modes;
          let checked = check_expression state env ?expected inner in
          Modes.check_keyword_operand state env ~keyword:value ~mutates:(mode = Mut) inner;
          checked
      | None when mode = Mut -> (
          let inner_expected =
            Option.bind expected (fun expected ->
                Types.find_mut_inner (Conversions.read_expected_head state expected))
          in
          let checked = check_expression state env ?expected:inner_expected inner in
          let inner_type = Modes.read_mutated_type state inner checked in
          Modes.check_keyword_operand state env ~keyword:value ~mutates:true inner;
          match State.normalize state inner_type with
          | (Types.Error _ | Types.Hole | Types.Never) as special -> special
          | viewed when Types.is_view viewed ->
              State.make_error_type state (View_passed_mut { at = Written value.id })
          | inner_type -> Types.make_mut inner_type)
      | None ->
          let checked = check_expression state env ?expected inner in
          Modes.check_keyword_operand state env ~keyword:value ~mutates:false inner;
          checked)
  | Binary { operator; left; right; _ } ->
      Operators.check_binary ~check_expression state env ?expected value operator left right
  | Is { value = tested; pattern = written; _ } ->
      let tested_type =
        Solver.run_in_statement state env (Written tested.id) (fun () ->
            match tested.kind with
            | Mode (Mut, inner) when Option.is_none (Places.find_keyword_operation inner) ->
                let checked = check_expression state env inner in
                let actual = Modes.read_mutated_type state inner checked in
                State.record state tested actual;
                Modes.check_keyword_operand state env ~keyword:tested ~mutates:true inner;
                actual
            | _ ->
                let checked = check_expression state env tested in
                Types.strip_mut (State.normalize state checked))
      in
      let mode = Places.classify_scrutinee_mode state.State.resolved state.State.tables tested in
      Pattern_typing.check_pattern state env written tested_type ~mode;
      Types.bool
  | Range { start; stop; _ } ->
      let element =
        match (start, stop) with
        | Some start, Some stop ->
            let start_type = check_expression state env start in
            let stop_type = check_expression state env ~expected:start_type stop in
            Operators.check_literal_operands state ~left:start_type ~right:stop_type;
            let is_integer type_ =
              State.is_within state type_ (Types.integer_types @ [ Language.Builtin_type.Integer ])
            in
            if State.unify state start_type stop_type then start_type
            else if env.specification && is_integer start_type && is_integer stop_type then begin
              List.iter
                (fun (bound, actual) ->
                  Conversions.coerce state env bound ~actual ~expected:Types.Integer)
                [ (start, start_type); (stop, stop_type) ];
              Types.Integer
            end
            else begin
              Failures.report_mismatch state (Written stop.id) ~expected:start_type
                ~actual:stop_type;
              start_type
            end
        | Some only, None | None, Some only -> check_expression state env only
        | None, None -> Types.Error Catalog.reported_elsewhere
      in
      Types.Named { path = Well_known.make_path Range; arguments = [ Types.Type element ] }
  | Quantified { quantifier; binder; body } ->
      let type_ =
        match binder with
        | Binder_in (written, collection) ->
            let element =
              Values.check_collection_element ~check_expression state env ~quantifier:value
                collection
            in
            Pattern_typing.check_pattern state env written element ~mode:Language.Mode.Read;
            Types.bool
        | Binder_type (bound, written) ->
            State.declare state bound
              (Interface.Elaborator.elaborate_type (State.read_context state) written)
              ~binding:Let ~mode:Language.Mode.Read;
            if env.specification then Types.bool
            else
              Types.Error
                (State.report_proof_only state
                   (Quantifier_over_type_in_code { at = Written value.id; quantifier }))
      in
      Conversions.check_against_type ~check_expression state { env with in_quantifier = true } body
        Types.bool;
      type_
  | Echo inner ->
      let type_ = check_expression state env ?expected inner in
      type_
  | Return inner ->
      State.reject_in_formula state env (Written value.id) Return_expression;
      (match (inner, env.output) with
      | Some inner, Some output ->
          Conversions.check_against_type ~check_expression state env inner output
      | None, Some output ->
          if not (State.unify state output Types.unit) then
            Failures.report_mismatch state (Written value.id) ~expected:output ~actual:Types.unit
      | Some inner, None -> ignore (check_expression state env inner)
      | None, None -> ());
      Types.Never
  | Parenthesized inner ->
      let type_ = check_expression state env ?expected inner in
      type_
  | Tuple_expression items ->
      Values.check_tuple_literal ~check_expression state env ?expected value items
  | List items -> Values.check_list_literal ~check_expression state env ?expected value items
  | Map entries -> Values.check_map_literal ~check_expression state env ?expected value entries
  | Lambda { parameters; modified_captures; body } ->
      Values.check_lambda ~check_expression state env ?expected value parameters modified_captures
        body
  | If { condition = test; then_; else_ } ->
      Values.check_if ~check_expression state env ?expected test then_ else_
  | Match { scrutinees; arms } ->
      Values.match_ ~check_expression state env ?expected scrutinees arms
  | Provide { implementations; body } ->
      List.iter
        (fun (implementation : Syntax.expression) ->
          ignore
            (match implementation.kind with
            | Mode (Mut, inner) when Option.is_none (Places.find_keyword_operation inner) ->
                let checked = check_expression state env inner in
                let actual = Modes.read_mutated_type state inner checked in
                State.record state implementation actual;
                Modes.check_keyword_operand state env ~keyword:implementation ~mutates:true inner;
                actual
            | _ -> check_expression state env implementation))
        implementations;
      Statements.check_block_value ~check_expression state env ?expected body
  | Block body -> Values.check_block ~check_expression state env ?expected body
  | Expression_error -> Types.Error Catalog.reported_elsewhere

and check_member_value state env (value : Syntax.expression) (base : Syntax.expression)
    (member : Syntax.name) =
  match Instantiation.find_static state base with
  | Some (Static_type type_) -> Name_lookup.check_static_member state env value type_ member
  | Some (Static_trait (trait, trait_arguments)) ->
      Name_lookup.check_trait_value_in_full state env value trait ~trait_arguments member
  | Some (Static_capability _) ->
      State.make_error_type state
        (Static_method_as_value { at = Written value.id; name = member.text })
  | None -> (
      let base_type = Conversions.read_checked_head ~check_expression state env base in
      match base_type with
      | Types.Error _ | Types.Hole -> base_type
      | _ -> Name_lookup.check_field state value base_type member)

and check_bracket state env ?expected (value : Syntax.expression) (base : Syntax.expression) items =
  match state.resolved.brackets.(value.id) with
  | Some Type_arguments -> (
      match State.find_head state value with
      | Some resolution -> Name_lookup.check_name state env value resolution
      | None -> State.raise_bug "type arguments are written after an expression that is not a name")
  | Some Method_bracket -> (
      match base.kind with
      | Member (inner, member)
        when Option.is_none (Instantiation.find_static state inner)
             && is_field state env inner member ->
          check_index state env ?expected value base items
      | _ ->
          State.make_error_type state
            (Method_with_type_arguments_as_value { at = Written value.id }))
  | Some Index | None -> check_index state env ?expected value base items

and is_field state env (inner : Syntax.expression) (member : Syntax.name) =
  let base_type =
    match state.tables.types.(inner.id) with
    | Some type_ -> type_
    | None -> check_expression state env inner
  in
  match Types.strip_view (Types.strip_mut (Conversions.read_actual_head state inner base_type)) with
  | Types.Named { path; arguments } -> (
      match Members.find_fields state.lookups path arguments with
      | Some fields ->
          List.exists (fun (field : Types.field) -> field.field_name = member.text) fields
      | None -> false)
  | _ -> false

and check_index state env ?expected:_ (value : Syntax.expression) (base : Syntax.expression) items =
  let base_type =
    Types.strip_mut
      (Conversions.read_actual_head state base
         (match state.tables.types.(base.id) with
         | Some type_ -> type_
         | None -> check_expression state env base))
  in
  match items with
  | [ Item ({ kind = Range { start; stop; _ }; _ } as range) ] -> (
      let model_element = Types.find_specification_sequence_element base_type in
      let bound_type =
        match model_element with Some _ -> Types.Integer | None -> Types.make_builtin UInt64
      in
      Option.iter
        (fun start -> Conversions.check_against_type ~check_expression state env start bound_type)
        start;
      Option.iter
        (fun stop -> Conversions.check_against_type ~check_expression state env stop bound_type)
        stop;
      State.record state range
        (Types.Named { path = Well_known.make_path Range; arguments = [ Types.Type bound_type ] });
      match (model_element, Types.find_sequence_element base_type, base_type) with
      | Some element, _, _ ->
          Types.Named { path = Well_known.make_path Sequence; arguments = [ Types.Type element ] }
      | None, Some element, _ -> Types.make_named (Well_known.make_path List) [ element ]
      | None, None, _
        when Types.is_well_known String (Types.strip_view base_type)
             && state.package = Path.standard_package ->
          Types.string_type
      | None, None, _ when Types.is_well_known String (Types.strip_view base_type) ->
          State.make_error_type state (String_indexed { at = Written value.id })
      | None, None, (Types.Error _ | Types.Hole) -> base_type
      | None, None, _ ->
          State.make_error_type state
            (Not_sliceable { at = Written value.id; base = State.make_shown state base_type }))
  | [ Item key ] -> (
      if Types.is_well_known String (Types.strip_view base_type) then begin
        State.make_error_type state (String_indexed { at = Written value.id })
      end
      else
        match (Types.find_sequence_element base_type, base_type) with
        | _, (Types.Error _ | Types.Hole) ->
            ignore (check_expression state env key);
            base_type
        | Some element, _ ->
            let uint64 = Types.make_builtin UInt64 in
            let actual = check_expression state env ~expected:uint64 key in
            Conversions.coerce state env ~argument:Read key ~actual ~expected:uint64;
            element
        | None, _ -> (
            let { Well_known.owner; _ } = Well_known.locate_method Index_at in
            let index_trait =
              Types.make_trait_reference ~arguments:[] (Well_known.make_path owner)
            in
            match State.find_evidence state base_type index_trait with
            | Some _ ->
                let resolve_associated associated =
                  Solver.resolve_associated_type state base_type index_trait associated
                    ~at:(Written value.id)
                in
                let key_type = resolve_associated Index_key
                and output = resolve_associated Index_output in
                let actual = check_expression state env ~expected:key_type key in
                Conversions.coerce state env ~argument:Read key ~actual ~expected:key_type;
                let viewed_output = State.normalize state (Types.make_view output) in
                State.elaborate state value.id
                  (Call
                     (Tables.make_method_call index_trait Index_at ~self_type:base_type
                        ~result:viewed_output
                        [ (base, Read); (key, Read) ]));
                viewed_output
            | None ->
                ignore (check_expression state env key);
                State.make_error_type state
                  (Not_indexable { at = Written value.id; base = State.make_shown state base_type })
            ))
  | _ -> State.make_error_type state (Several_indexes { at = Written value.id })
