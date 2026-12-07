type receiver =
  | No_receiver
  | Checked_receiver of Tables.argument
  | Written_receiver of Types.parameter_info

type completion =
  | Function_call of { path : Path.t; callee : Tables.callee; instance : Instantiation.instance }
  | Trait_method_in_full of {
      callee : Tables.callee;
      instance : Instantiation.instance;
      self_type : Types.ty;
      trait : Types.trait_reference;
    }
  | Trait_method_with_receiver of {
      callee : Tables.callee;
      instance : Instantiation.instance;
      receiver_type : Types.ty;
      trait : Types.trait_reference;
    }
  | Capability_method_call of {
      capability : Path.t;
      name : string;
      instance : Instantiation.instance;
    }
  | Construction of { callee : Tables.callee; built : Types.ty; opaque_error : Types.ty option }

type prepared = {
  site : Argument_matching.site;
  parameters : Types.parameter_info list;
  declared : Types.parameter_info list;
  flatten : Types.ty -> Types.ty;
  receiver : receiver;
  completion : completion;
}

type resolved =
  | Prepared of prepared
  | Method_in_full of {
      method_path : Path.t;
      self_type : Types.ty;
      mode : Language.Mode.t;
      expected : Types.ty option;
    }
  | Unknown of Types.ty
  | Rejected of Types.ty

let prepare_instance (instance : Instantiation.instance) receiver completion =
  Prepared
    {
      site = Call;
      parameters = instance.signature.parameters;
      declared = instance.declared.parameters;
      flatten = instance.flatten;
      receiver;
      completion;
    }

let hint_result state ?expected (instance : Instantiation.instance) =
  match (expected, instance.signature.output) with
  | Some expected, Types.Returns output -> State.unify_as_hint state output expected
  | _ -> ()

let read_method_signature (state : State.state) method_path =
  match Instantiation.find_function_signature state.signatures state.lookups method_path with
  | Some signature -> signature
  | None -> State.raise_bug "the method `%s` has no signature" (Path.show method_path)

let prepare_function state ?expected (value : Syntax.expression) path (signature : Types.signature)
    ~type_arguments =
  let instance = Instantiation.instantiate state ~written:value.id ~declared_on:path signature in
  match Name_lookup.check_explicit_type_arguments state value instance type_arguments with
  | Error error -> Unknown error
  | Ok () ->
      hint_result state ?expected instance;
      let callee =
        match Intrinsic.find_operation path with
        | Some operation ->
            Tables.Intrinsic { operation; type_arguments = instance.instantiation.type_arguments }
        | None -> Tables.Function { path; instantiation = instance.instantiation }
      in
      prepare_instance instance No_receiver (Function_call { path; callee; instance })

let find_record_fields state at type_ =
  let report_not_a_record type_ =
    State.make_error_type state
      (Not_a_record_construction { at; type_ = State.normalize_known state type_ })
  in
  match State.normalize state type_ with
  | Types.Named { path; arguments } as type_ -> (
      match Members.find_fields state.lookups path arguments with
      | Some fields -> Ok (path, fields)
      | None -> Error (report_not_a_record type_))
  | (Types.Error _ | Types.Hole) as unknown -> Error unknown
  | type_ -> Error (report_not_a_record type_)

let find_opaque_error (state : State.state) at type_path type_ =
  if not (Members.are_fields_visible state.lookups ~package:state.package type_path) then
    Some
      (State.make_error_type state
         (Opaque_construction { at; type_ = State.normalize_known state type_ }))
  else if State.declares_potential state type_path && State.find_owning_type state <> Some type_path
  then
    Some
      (State.make_error_type state
         (Potential_construction { at; type_ = State.normalize_known state type_ }))
  else None

let make_field_parameters ~keeps_unlisted (fields : Types.field list) =
  List.map
    (fun (field : Types.field) ->
      {
        Types.name = field.field_name;
        mode = Own;
        type_ = field.field_type;
        has_default = keeps_unlisted || field.field_has_default;
      })
    fields

let prepare_construction (state : State.state) ?expected ?type_arguments (value : Syntax.expression)
    type_path variant =
  let type_arguments =
    match type_arguments with
    | Some written -> written
    | None -> Instantiation.instantiate_type state ~written:value.id type_path
  in
  let type_ = Types.Named { path = type_path; arguments = type_arguments } in
  let viewed_header =
    match Option.map (State.normalize state) expected with
    | Some expected -> (
        match Types.find_viewed expected with
        | Some (Types.Named { path; _ } as viewed)
          when path = type_path && State.is_header state viewed ->
            Some viewed
        | Some _ | None -> None)
    | None -> None
  in
  (match (viewed_header, expected) with
  | Some viewed, _ -> State.unify_as_hint state type_ viewed
  | None, Some expected -> State.unify_as_hint state type_ expected
  | None, None -> ());
  let report_unknown_variant variant =
    Error
      (State.make_error_type state
         (Unknown_variant
            { at = Written value.id; type_ = State.normalize_known state type_; variant }))
  in
  let fields =
    match variant with
    | None -> Result.map snd (find_record_fields state (Core.Written value.id) type_)
    | Some variant -> (
        match Members.find_variants state.lookups type_path type_arguments with
        | Some variants -> (
            match
              List.find_opt
                (fun (written : Types.variant) -> written.variant_name = variant)
                variants
            with
            | Some { fields = Some fields; _ } -> Ok fields
            | Some { fields = None; _ } ->
                Error
                  (State.make_error_type state
                     (Variant_without_fields { at = Written value.id; variant }))
            | None -> report_unknown_variant variant)
        | None -> report_unknown_variant variant)
  in
  let opaque_error = find_opaque_error state (Core.Written value.id) type_path type_ in
  let fields =
    if Hashtbl.mem state.lent_parts value.id then
      Error (State.make_error_type state (Lent_value { at = Written value.id }))
    else fields
  in
  let fields =
    match viewed_header with
    | Some _ ->
        Result.map
          (List.map (fun (field : Types.field) ->
               { field with field_type = State.normalize state (Types.make_view field.field_type) }))
          fields
    | None -> fields
  in
  let built = match viewed_header with Some _ -> Types.make_view type_ | None -> type_ in
  match fields with
  | Error error -> Unknown error
  | Ok fields ->
      let parameters = make_field_parameters ~keeps_unlisted:false fields in
      let site =
        match variant with
        | None when Members.is_tuple_type state.lookups type_path ->
            Argument_matching.Tuple_construction
              (Type_named (Types.Named { path = type_path; arguments = [] }))
        | _ ->
            Argument_matching.Construction
              (match variant with
              | Some variant -> Variant_name variant
              | None -> Type_named (Types.Named { path = type_path; arguments = [] }))
      in
      Prepared
        {
          site;
          parameters;
          declared = parameters;
          flatten = Solver.flatten state (Bound { at = Written value.id; of_type = None });
          receiver = No_receiver;
          completion =
            Construction
              {
                callee = Constructor { type_ = type_path; variant; type_arguments };
                built;
                opaque_error;
              };
        }

let prepare_method_with_receiver state env ?expected ?(type_arguments = [])
    (value : Syntax.expression) ~(receiver : Syntax.expression) ~receiver_type method_path =
  let signature = read_method_signature state method_path in
  let instance =
    Instantiation.instantiate state ~written:value.id ~declared_on:method_path signature
  in
  match
    Name_lookup.check_explicit_type_arguments
      ~head:
        (match instance.signature.receiver with
        | Some (_, Types.Named { arguments; _ }) -> List.length arguments
        | _ -> 0)
      state value instance type_arguments
  with
  | Error error -> Unknown error
  | Ok () ->
      (match instance.signature.receiver with
      | Some (mode, self_type) ->
          Conversions.coerce state env ~argument:mode receiver ~actual:receiver_type
            ~expected:self_type
      | None -> ());
      hint_result state ?expected instance;
      let receiver_argument =
        {
          Tables.expression = receiver;
          core_argument_index = 0;
          mode = (match signature.receiver with Some (mode, _) -> mode | None -> Read);
        }
      in
      prepare_instance instance (Checked_receiver receiver_argument)
        (Function_call
           {
             path = method_path;
             callee = Tables.Function { path = method_path; instantiation = instance.instantiation };
             instance;
           })

let prepare_trait_method_with_receiver state (value : Syntax.expression)
    ~(receiver : Syntax.expression) ~receiver_type (trait : Types.trait_reference)
    (method_ : Types.trait_method) ~type_arguments =
  let instance, trait_method =
    Name_lookup.instantiate_trait_method state ~written:value.id ~self_type:receiver_type trait
      method_
  in
  match Name_lookup.check_explicit_type_arguments state value instance type_arguments with
  | Error error -> Unknown error
  | Ok () ->
      let receiver_argument =
        {
          Tables.expression = receiver;
          core_argument_index = 0;
          mode = Option.value ~default:Language.Mode.Read method_.method_receiver;
        }
      in
      prepare_instance instance (Checked_receiver receiver_argument)
        (Trait_method_with_receiver
           { callee = Tables.Trait_method trait_method; instance; receiver_type; trait })

let prepare_trait_method_in_full state (value : Syntax.expression) self_type
    (trait : Types.trait_reference) (method_ : Types.trait_method) ~trait_arguments =
  let reference = { trait with trait_arguments } in
  let instance, trait_method =
    Name_lookup.instantiate_trait_method state ~written:value.id ~self_type reference method_
  in
  let receiver =
    match instance.signature.receiver with
    | None -> No_receiver
    | Some (mode, receiver_type) ->
        Written_receiver { name = "self"; mode; type_ = receiver_type; has_default = false }
  in
  prepare_instance instance receiver
    (Trait_method_in_full
       { callee = Tables.Trait_method trait_method; instance; self_type; trait = reference })

let resolve_trait_method_through_type (state : State.state) ?trait_arguments
    (value : Syntax.expression) self_type (trait : Types.trait_reference)
    (method_ : Types.trait_method) =
  let trait_generics = Members.list_trait_generics state.lookups trait.trait in
  match trait_arguments with
  | Some written when List.length written <> List.length trait_generics ->
      Unknown
        (State.make_error_type state
           (Trait_arity
              {
                at = Written value.id;
                trait;
                expected = List.length trait_generics;
                given = List.length written;
              }))
  | Some trait_arguments ->
      prepare_trait_method_in_full state value self_type trait method_ ~trait_arguments
  | None ->
      prepare_trait_method_in_full state value self_type trait method_
        ~trait_arguments:(List.map (Unify.make_fresh_argument state.unifier) trait_generics)

let report_unknown_static_method state type_ (member : Syntax.name)
    (arguments : Syntax.argument list) =
  let implements known =
    Option.is_some
      (State.find_evidence state type_
         (Types.make_trait_reference ~arguments:[] (Well_known.make_path known)))
  in
  let empty_literal =
    if member.text <> "new" || arguments <> [] then None
    else if implements From_elements then Some Catalog.Inference.Empty_list
    else if implements From_entries then Some Empty_map
    else None
  in
  let error =
    match empty_literal with
    | Some literal ->
        State.make_error_type state
          (New_on_literal_type
             { at = Written member.id; type_ = State.normalize_known state type_; literal })
    | None ->
        State.make_error_type state
          (No_method
             {
               at = Written member.id;
               owner = Name_lookup.make_method_owner state type_;
               name = member.text;
             })
  in
  ignore (State.unify state type_ error);
  error

let prepare_static_method (state : State.state) ?expected (value : Syntax.expression) type_
    method_path signature =
  let instance =
    Instantiation.instantiate state ~written:value.id ~declared_on:method_path signature
  in
  let type_arguments = match type_ with Types.Named { arguments; _ } -> arguments | _ -> [] in
  ignore
    (Unify.unify_arguments state.unifier
       (List.take (List.length type_arguments) instance.instantiation.type_arguments)
       type_arguments);
  hint_result state ?expected instance;
  prepare_instance instance No_receiver
    (Function_call
       {
         path = method_path;
         callee = Tables.Function { path = method_path; instantiation = instance.instantiation };
         instance;
       })

let resolve_static_call state ?expected (value : Syntax.expression) type_ (member : Syntax.name)
    arguments =
  match type_ with
  | Types.Named { path; arguments = type_arguments } when member.case = Upper ->
      prepare_construction state ?expected ~type_arguments value path (Some member.text)
  | Types.Named _ | Types.Parameter _ -> (
      match Name_lookup.resolve_method state type_ member.text with
      | Error (traits, used_imports) ->
          State.record_used_imports state used_imports;
          Unknown
            (State.make_error_type state
               (Ambiguous_static_method
                  {
                    at = Written member.id;
                    type_ = State.normalize_known state type_;
                    name = member.text;
                    traits;
                  }))
      | Ok (Hidden hidden) -> Unknown (Members.make_hidden_error state (Written member.id) hidden)
      | Ok Absent -> (
          match type_ with
          | Types.Parameter parameter ->
              Rejected
                (State.make_error_type state
                   (No_method
                      {
                        at = Written member.id;
                        owner = Named_owner parameter.name;
                        name = member.text;
                      }))
          | _ -> Unknown (report_unknown_static_method state type_ member arguments))
      | Ok (Visible (Trait_method (trait, method_, used_imports))) ->
          State.record_used_imports state used_imports;
          resolve_trait_method_through_type state value type_ trait method_
      | Ok (Visible (Type_method method_path | List_method method_path)) -> (
          match read_method_signature state method_path with
          | { receiver = None; _ } as signature ->
              prepare_static_method state ?expected value type_ method_path signature
          | { receiver = Some (mode, _); _ } ->
              Method_in_full { method_path; self_type = type_; mode; expected }))
  | Types.Error _ | Types.Hole -> Unknown type_
  | _ ->
      Unknown
        (State.make_error_type state
           (No_method
              {
                at = Written member.id;
                owner = Type_owner { type_ = State.normalize_known state type_; list = None };
                name = member.text;
              }))

let resolve_trait_call_in_full (state : State.state) (value : Syntax.expression) trait
    ~trait_arguments (member : Syntax.name) =
  match Interface.Definition.find_trait_method state.lookups.interface trait ~name:member.text with
  | Some method_ ->
      resolve_trait_method_through_type state ?trait_arguments value
        (Unify.make_fresh_type state.unifier)
        (Instantiation.make_fresh_trait_reference state trait)
        method_
  | None -> (
      let restated =
        match Interface.Definition.find_trait_interface state.lookups.interface trait with
        | Some interface ->
            List.find_opt
              (fun (restated : Types.restated_method) -> restated.restated_name = member.text)
              interface.restated
        | None -> None
      in
      match
        Option.bind restated (fun (restated : Types.restated_method) ->
            Option.map
              (fun method_ -> (restated.declared_by, method_))
              (Interface.Definition.find_trait_method state.lookups.interface restated.declared_by
                 ~name:member.text))
      with
      | Some (declared_by, method_) ->
          let self_type = Unify.make_fresh_type state.unifier in
          Solver.require state (Method_call (Written value.id)) self_type
            (Instantiation.make_fresh_trait_reference state trait);
          resolve_trait_method_through_type state value self_type
            (Instantiation.make_fresh_trait_reference state declared_by)
            method_
      | None ->
          Rejected
            (State.make_error_type state
               (No_method { at = Written member.id; owner = Path_owner trait; name = member.text }))
      )

let resolve_capability_call (state : State.state) (value : Syntax.expression) capability
    (member : Syntax.name) =
  match
    Interface.Definition.find_trait_method state.lookups.interface capability ~name:member.text
  with
  | Some _ ->
      let instance =
        Instantiation.instantiate state ~written:value.id
          ~declared_on:(Method { owner = capability; name = member.text })
          (Members.read_method_signature state.signatures state.lookups capability member.text)
      in
      prepare_instance instance No_receiver
        (Capability_method_call { capability; name = member.text; instance })
  | None ->
      Unknown
        (State.make_error_type state
           (No_method { at = Written member.id; owner = Path_owner capability; name = member.text }))

let resolve_method_call (state : State.state) env ?expected (value : Syntax.expression)
    ~(base : Syntax.expression) ~written_receiver_type ~receiver_type (member : Syntax.name)
    ~type_arguments =
  let is_view_receiver = Types.is_view written_receiver_type in
  let is_implemented_by_the_view (trait : Types.trait_reference) =
    match State.find_evidence state written_receiver_type trait with
    | Some (Evidence (Derived_for_view _)) -> true
    | Some (Evidence (Impl _ | Derived_for_tuple _ | Bound) | Built_in | Accepted _) | None -> false
  in
  let keyword_mode = List.assoc_opt value.id state.keyword_modes in
  let is_lent_base =
    Option.is_none keyword_mode && Places.is_lent state.resolved state.tables base
  in
  let place = Places.is_place state.resolved state.tables base || is_lent_base in
  let is_keyword_on_temporary = Option.is_some keyword_mode && not place in
  let find_method_receiver : Name_lookup.resolved_method -> Language.Mode.t option = function
    | Type_method method_path | List_method method_path ->
        Option.map fst (read_method_signature state method_path).receiver
    | Trait_method (_, method_, _) -> method_.method_receiver
  in
  let report_wrong_receiver ~wanted ~expected =
    State.make_error_type state
      (Wrong_receiver { at = Written member.id; name = member.text; wanted; expected })
  in
  let prepare resolved =
    match resolved with
    | Name_lookup.Type_method method_path | List_method method_path ->
        prepare_method_with_receiver state env ?expected ~type_arguments value ~receiver:base
          ~receiver_type:written_receiver_type method_path
    | Trait_method (trait, method_, _) ->
        prepare_trait_method_with_receiver state value ~receiver:base
          ~receiver_type:
            (if is_implemented_by_the_view trait then written_receiver_type else receiver_type)
          trait method_ ~type_arguments
  in
  match Name_lookup.resolve_method ~dot:true state receiver_type member.text with
  | Ok (Hidden hidden) -> Unknown (Members.make_hidden_error state (Written member.id) hidden)
  | Ok Absent -> (
      match Name_lookup.find_method_of_an_unmet_impl state receiver_type member.text with
      | Some (trait, method_, used_imports) ->
          State.record_used_imports state used_imports;
          prepare_trait_method_with_receiver state value ~receiver:base ~receiver_type trait method_
            ~type_arguments
      | None ->
          Unknown
            (State.make_error_type state
               (No_method
                  {
                    at = Written member.id;
                    owner = Name_lookup.make_method_owner state receiver_type;
                    name = member.text;
                  })))
  | Ok (Visible resolved) -> (
      (match resolved with
      | Trait_method (_, _, used_imports) -> State.record_used_imports state used_imports
      | Type_method _ | List_method _ -> ());
      let method_receiver = find_method_receiver resolved in
      let view_implements =
        match resolved with
        | Trait_method (trait, _, _) -> is_implemented_by_the_view trait
        | Type_method _ | List_method _ -> false
      in
      let is_view_for_receiver (receiver : Language.Mode.t) =
        match receiver with
        | Mut ->
            Types.is_view
              (State.normalize state (Modes.read_mutated_type state base written_receiver_type))
        | Read | Own -> is_view_receiver
      in
      match method_receiver with
      | None ->
          Unknown
            (report_wrong_receiver
               ~wanted:(Option.value ~default:Language.Mode.Read keyword_mode)
               ~expected:None)
      | Some ((Mut | Own) as receiver) when is_view_for_receiver receiver && not view_implements ->
          Rejected
            (State.make_error_type state
               (View_receiver { at = Written member.id; name = member.text; receiver }))
      | Some _ when is_keyword_on_temporary -> prepare resolved
      | Some Read -> (
          match keyword_mode with
          | None -> prepare resolved
          | Some mode -> Rejected (report_wrong_receiver ~wanted:mode ~expected:(Some Read)))
      | Some Mut -> (
          match (keyword_mode, is_lent_base) with
          | Some Mut, _ | None, true ->
              Modes.mutate state env ~by:Passed_mut base;
              prepare resolved
          | None, false ->
              Rejected
                (if place then
                   State.make_error_type state
                     (Missing_receiver_mode { receiver = Written base.id; name = member.text })
                 else report_wrong_receiver ~wanted:Read ~expected:(Some Mut))
          | Some mode, _ -> Rejected (report_wrong_receiver ~wanted:mode ~expected:(Some Mut)))
      | Some Own -> (
          match keyword_mode with
          | Some Own -> prepare resolved
          | None ->
              if Places.is_place state.resolved state.tables base then
                Modes.note_place_without_keyword state env base ~needs:Own;
              prepare resolved
          | Some mode -> Rejected (report_wrong_receiver ~wanted:mode ~expected:(Some Own))))
  | Error (_, used_imports) ->
      State.record_used_imports state used_imports;
      Rejected
        (State.make_error_type state
           (Ambiguous_method_call
              {
                at = Written member.id;
                type_ = State.normalize_known state receiver_type;
                name = member.text;
              }))

let reject_specification_call state (env : State.env) (value : Syntax.expression) (path : Path.t)
    (signature : Types.signature) =
  if (not signature.is_proof_only) || env.specification then None
  else
    Some
      (Types.Error
         (State.report_proof_only state
            (Proof_only_call_in_code
               {
                 at = Written value.id;
                 callee = path;
                 call =
                   (match Interface.Definition.find_interface state.lookups.interface path with
                   | Some (Theorem_interface _) -> Theorem_call
                   | _ -> Proof_function_call);
               })))

let finish_call state env (value : Syntax.expression) completion arguments left_out =
  let elaborate callee ~result ~is_lending =
    State.elaborate state value.id
      (Call { callee; arguments; omitted_defaults = left_out; callee_result = result; is_lending })
  in
  match completion with
  | Function_call { path; callee; instance } ->
      let result = Types.extract_result_type instance.signature.output in
      elaborate callee ~result ~is_lending:(Types.is_lending instance.signature.output);
      Option.value
        (reject_specification_call state env value path instance.signature)
        ~default:result
  | Trait_method_in_full { callee; instance; self_type; trait } ->
      let result = Types.extract_result_type instance.signature.output in
      elaborate callee ~result ~is_lending:(Types.is_lending instance.signature.output);
      Solver.require state (Method_call (Written value.id)) self_type trait;
      State.normalize state result
  | Trait_method_with_receiver { callee; instance; receiver_type; trait } ->
      let result =
        if Well_known.is Copyable trait.trait then State.find_owned_of_view state receiver_type
        else Types.extract_result_type instance.signature.output
      in
      elaborate callee ~result ~is_lending:(Types.is_lending instance.signature.output);
      List.iter
        (Solver.require state (Method_call (Written value.id)) receiver_type)
        (Option.to_list (Name_lookup.find_sealed_provider state receiver_type trait) @ [ trait ]);
      State.normalize state result
  | Capability_method_call { capability; name; instance } ->
      let result = Types.extract_result_type instance.signature.output in
      elaborate (Tables.Capability_method { capability; name }) ~result ~is_lending:false;
      result
  | Construction { opaque_error = Some error; _ } -> error
  | Construction { callee; built; opaque_error = None } ->
      elaborate callee ~result:built ~is_lending:false;
      built
