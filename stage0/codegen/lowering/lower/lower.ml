type context = Definitions.context

let env (context : context) = context.env
let drop_and_copy (context : context) = context.drop_and_copy
let make_monomorphic_context = Definitions.make_monomorphic_context
let make_context = Definitions.make_context

type evaluated = Constants.evaluated = Folded of Lowered.data | Run of Ground.ty

let lower_evaluated = Constants.compile
let write_fully = Well_known.make_path Write_fully

let write_output (state : Lowering.state) output =
  let builder = state.builder in
  let int32 = Ground.make_builtin Int32 in
  let bytes_ty = Storage.make_storage_type (Ground.make_builtin UInt8) in
  let descriptor = Lowering.allocate_temporary state int32 in
  Emit_c.Ir_builder.emit builder (Assign (descriptor, Use (Constant (Integer (Int32, Z.one)))));
  let signature = Definitions.read_signature state.context write_fully in
  let result =
    Monomorphic.ground state.context.monomorphic Types.no_substitution signature.output
  in
  Targets.lower_item_call state
    (Lowered.Item.make_code write_fully Ground.no_instantiation)
    ~signature ~substitution:Types.no_substitution
    ~arguments:[ (Read, int32, descriptor); (Read, bytes_ty, output) ]
    ~destination:(Lowering.allocate_temporary state result)
    ~site:None ()

let lower_initializer (context : Definitions.context) evaluated : Emit_c.fragment =
  let (state : Lowering.state), mir, ty =
    Constants.make_evaluated_state ~item:(fun evaluated -> Initializer evaluated) context evaluated
  in
  Emit_c.Ir_builder.start state.builder (Emit_c.Ir_builder.allocate_block state.builder);
  Lowering.run_in_scope state (fun () ->
      Mir_form.lower_mir_into state mir
        { root = Static { item = evaluated; ty; is_read_only = false }; projections = [] });
  Lowering.finish_item state ~rest:[] ()

let lower_evaluator (context : Definitions.context) evaluated : Emit_c.fragment =
  let (state : Lowering.state), mir, ty = Constants.make_evaluated_state context evaluated in
  Emit_c.Ir_builder.start state.builder (Emit_c.Ir_builder.allocate_block state.builder);
  Lowering.run_in_scope state (fun () ->
      let place = Lowering.allocate_temporary state ty in
      Mir_form.lower_mir_into state mir place;
      let output = Targets.begin_output state in
      Encoding.encode_call context.env state.builder
        ~output:(Address { place = output; writable = true })
        ty place;
      write_output state output);
  Lowering.finish_item state ~rest:[] ()

let lower_generated = Generated.lower
let lower_table = Generated.lower_table

let begin_body (state : Lowering.state) ~(body : Mir.Graph.body) =
  let code = state.frame.code in
  let bound =
    List.map
      (fun local ->
        let mode, name, type_ = Mir_places.extract_parameter body local in
        Lowering.allocate_parameter state ~in_scope:false ?name ~owned:(mode = Own) mode
          (Lowering.ground state type_))
      body.parameters
  in
  let evidence =
    Lowering.list_evidence_parameters state
      (Definitions.list_evidence state.context code.substitution code.uses)
  in
  Emit_c.Ir_builder.start state.builder (Emit_c.Ir_builder.allocate_block state.builder);
  (List.filter_map fst bound @ evidence, List.map snd bound)

let find_synthesized_tuple_method (context : Definitions.context) (path : Path.t)
    (instantiation : Ground.instantiation) =
  match (path, instantiation.type_arguments) with
  | Method { owner = trait; name }, [ Ground.Type (Ground.Tuple elements) ]
    when Well_known.is Equal trait || Well_known.is Ordered trait || Well_known.is Hash trait -> (
      match Interface.Definition.find_trait_method context.lookups.interface trait ~name with
      | Some declared when not declared.provided -> Some (trait, name, elements)
      | _ -> None)
  | _ -> None

let emit_tuple_return (state : Lowering.state) rvalue =
  Option.iter
    (fun target -> Emit_c.Ir_builder.emit state.builder (Assign (target, rvalue)))
    (Lowering.find_result_place state);
  Emit_c.Ir_builder.finish state.builder (Lowering.return_result state)

let lower_tuple_method context ~item ~code ~trait ~name ~elements =
  let state = Lowering.enter_item context ~item code in
  let convention, returns = Definitions.classify_result context code.substitution code.result in
  Lowering.set_result_slot state convention;
  let signature = Definitions.read_signature context (Method { owner = trait; name }) in
  let bound =
    List.map
      (fun (mode, parameter_type) ->
        let ground_ty = Lowering.ground state parameter_type in
        ( ground_ty,
          Lowering.allocate_parameter state ~in_scope:false ~owned:(mode = Language.Mode.Own) mode
            ground_ty ))
      (Definitions.list_interface_parameters signature)
  in
  let parameter_locals = List.filter_map (fun (_, (local, _)) -> local) bound in
  let self_place, second_ty, second_place =
    match bound with
    | [ (_, (_, self_place)); (second_ty, (_, second_place)) ] ->
        (self_place, second_ty, second_place)
    | _ -> Definitions.raise_bug "synthesized tuple method `%s` has unexpected arity" name
  in
  let self_place = Lowering.read_through_view state self_place in
  Emit_c.Ir_builder.start state.builder (Emit_c.Ir_builder.allocate_block state.builder);
  let call_element element_ty places ~destination =
    let trait_reference = Types.make_trait_reference ~arguments:[] trait in
    let callee : Mir.callee =
      {
        target =
          Trait_method
            {
              trait = trait_reference;
              name;
              self_type = Monomorphic.convert_ty element_ty;
              instantiation = Types.no_instantiation;
              evidence = Types.Bound;
            };
        uses = Types.no_capabilities;
      }
    in
    Mir_calls.lower_call_with_places state callee places ~destination ~site:None
  in
  if Well_known.is Equal trait && name = "equal" then (
    let other_place = Lowering.read_through_view state second_place in
    let bool_ty = Ground.make_builtin Bool in
    List.iteri
      (fun index element_ty ->
        let field = string_of_int index in
        let is_equal = Lowering.allocate_binding state bool_ty in
        call_element element_ty
          [ Lowered.project self_place (Field field); Lowered.project other_place (Field field) ]
          ~destination:is_equal;
        let next_block = Emit_c.Ir_builder.allocate_block state.builder
        and mismatch_block = Emit_c.Ir_builder.allocate_block state.builder in
        Emit_c.Ir_builder.branch state.builder (Holds (Copy is_equal)) ~yes:next_block
          ~no:mismatch_block;
        Emit_c.Ir_builder.run_in_block state.builder mismatch_block (fun () ->
            emit_tuple_return state (Use (Constant (Bool false))));
        Emit_c.Ir_builder.start state.builder next_block)
      elements;
    emit_tuple_return state (Use (Constant (Bool true))))
  else if
    (Well_known.is Ordered trait && name = "compare")
    || (Well_known.is Hash trait && name = "tiebreak")
  then
    let other_place = Lowering.read_through_view state second_place in
    let ordering_ty = Ground.Named { path = Well_known.make_path Ordering; arguments = [] } in
    let last_index = List.length elements - 1 in
    List.iteri
      (fun index element_ty ->
        let field = string_of_int index in
        let ordering = Lowering.allocate_binding state ordering_ty in
        call_element element_ty
          [ Lowered.project self_place (Field field); Lowered.project other_place (Field field) ]
          ~destination:ordering;
        if index = last_index then emit_tuple_return state (Use (Copy ordering))
        else
          let is_equal =
            Emit_c.Ir_builder.emit_value state.builder
              (Value (Ground.make_builtin Bool))
              (Is_variant (ordering, "Equal"))
          in
          let next_block = Emit_c.Ir_builder.allocate_block state.builder
          and done_block = Emit_c.Ir_builder.allocate_block state.builder in
          Emit_c.Ir_builder.branch state.builder (Holds is_equal) ~yes:next_block ~no:done_block;
          Emit_c.Ir_builder.run_in_block state.builder done_block (fun () ->
              emit_tuple_return state (Use (Copy ordering)));
          Emit_c.Ir_builder.start state.builder next_block)
      elements
  else if Well_known.is Hash trait && name = "hash" then (
    let current = ref second_place in
    List.iteri
      (fun index element_ty ->
        let field = string_of_int index in
        let next_hasher = Lowering.allocate_binding state second_ty in
        call_element element_ty
          [ Lowered.project self_place (Field field); !current ]
          ~destination:next_hasher;
        current := next_hasher)
      elements;
    emit_tuple_return state (Use (Copy !current)))
  else Definitions.raise_bug "unsupported synthesized tuple method `%s.%s`" (Path.show trait) name;
  Lowering.finish_item state ~returns ~rest:parameter_locals ()

let lower_source_code context ~path ~instantiation ~assumed : Emit_c.fragment =
  let item = Lowered.Item.Code { path; instantiation; assumed } in
  let code = Definitions.make_code context path instantiation in
  let code =
    {
      code with
      uses = Definitions.remove_assumed context code.substitution ~assumed code.uses;
      assumed;
    }
  in
  match find_synthesized_tuple_method context path instantiation with
  | Some (trait, name, elements) -> lower_tuple_method context ~item ~code ~trait ~name ~elements
  | None ->
      let body = (Mir_places.read_mir_graph context path).body in
      let state = Lowering.enter_item context ~item code in
      let convention, returns = Definitions.classify_result context code.substitution code.result in
      Lowering.set_result_slot state convention;
      let parameter_locals, places = begin_body state ~body in
      Mir_form.lower_code state path ~parameters:places ();
      Lowering.finish_item state ~returns ~rest:parameter_locals ()
