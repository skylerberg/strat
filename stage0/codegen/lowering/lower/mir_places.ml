let require_mir_frame (state : Lowering.state) =
  match state.frame.mir with
  | Some mir -> mir
  | None -> Definitions.raise_bug "MIR lowering outside a MIR frame"

let read_mir_graph (context : Definitions.context) path : Mir.Graph.t =
  match Mir.read_graph context.lookups.mir path with
  | Some { form; _ } -> form
  | None -> Definitions.raise_bug "%s has no MIR" (Path.show path)

let extract_parameter (body : Mir.Graph.body) local =
  match body.locals.(local) with
  | { kind = Source { local = core; mode; _ }; type_; _ } -> (mode, Mir.find_local_name core, type_)
  | _ -> Definitions.raise_bug "a parameter that is no source local"

let read_spans state = (Lowering.require_written state).spans

let locate_site state (origin : Source.origin) =
  Lowering.make_site state
    (Source.Definition_span.locate (read_spans state) (Source.locate_origin origin))

let lookup_local_info state local = (require_mir_frame state).body.locals.(local)

let find_core_local state local =
  match (lookup_local_info state local).kind with
  | Source { local; _ } -> Some local
  | Temporary | Alias -> None

let find_local_name state local = Option.bind (find_core_local state local) Mir.find_local_name

let bind_local state local place =
  Hashtbl.replace (require_mir_frame state).places local place;
  if find_core_local state local = Some Self then state.frame.self_place <- Some place

let find_result_slot state =
  match (require_mir_frame state).returns_into with
  | Some destination -> Some destination
  | None -> Lowering.find_result_place state

let rec locate_local state local : Lowered.place =
  match find_result_slot state with
  | Some slot when List.mem local (require_mir_frame state).returned ->
      bind_local state local slot;
      slot
  | _ -> allocate_place state local

and allocate_place state local : Lowered.place =
  let ty = Lowering.ground state (lookup_local_info state local).type_ in
  let place = Lowering.allocate_local state ?name:(find_local_name state local) (Value ty) in
  bind_local state local place;
  place

let lookup_local_place state local : Lowered.place =
  match Hashtbl.find_opt (require_mir_frame state).places local with
  | Some place -> place
  | None -> locate_local state local

let convert_comparison : Language.Comparison.t -> Lowered.comparison = function
  | Equal -> Equal
  | Not_equal -> Not_equal
  | Less -> Less
  | Less_equal -> Less_equal
  | Greater -> Greater
  | Greater_equal -> Greater_equal

let ground_argument (state : Lowering.state) argument =
  Monomorphic.ground_argument state.context.monomorphic state.frame.code.substitution argument

let split_arguments state type_arguments =
  let ground_arguments = List.map (ground_argument state) type_arguments in
  ( List.filter_map (function Ground.Type ty -> Some ty | _ -> None) ground_arguments,
    List.filter_map (function Ground.Value value -> Some value | _ -> None) ground_arguments )

let check_bounds state ~origin ~violation message =
  Emit_c.Ir_builder.emit state.Lowering.builder
    (Check_obligation
       {
         violation = Emit_c.Ir_builder.evaluate_test state.builder violation;
         message;
         site = locate_site state origin;
         trace = None;
       })

type sequence =
  | Buffer of { buffer : Lowered.place; element : Ground.ty }
  | Inline_array of { array : Lowered.place; element : Ground.ty; count : Z.t }

let ground_sequence state (sequence : Types.ty) =
  let ty = Lowering.ground state sequence in
  Option.value ~default:ty (Ground.find_viewed ty)

let find_sequence state (place : Lowered.place) (sequence : Types.ty) =
  match ground_sequence state sequence with
  | Named { path; arguments = [ Type element; Value count ] }
    when Well_known.find_builtin_type path = Some Array ->
      Inline_array { array = place; element; count }
  | ty ->
      let field, _, element = Targets.read_list_parts state.context.env ty in
      Buffer { buffer = Lowered.project place (Field field); element }

let lower_element state place index ~sequence ~origin =
  match find_sequence state place sequence with
  | Buffer { buffer; _ } ->
      check_bounds state ~origin
        ~violation:(Test (Greater_equal, index, Copy (Storage.project_length buffer)))
        "index out of bounds";
      Storage.index_element buffer index
  | Inline_array { array; count; _ } ->
      check_bounds state ~origin
        ~violation:(Test (Greater_equal, index, Lowered.make_uint64_constant (Z.to_int count)))
        "index out of bounds";
      Lowered.project array (Index index)

let lower_range state place start stop ~sequence ~origin =
  let first, length, element =
    match find_sequence state place sequence with
    | Buffer { buffer; element } ->
        (Storage.index_element buffer start, Lowered.Copy (Storage.project_length buffer), element)
    | Inline_array { array; element; count } ->
        (Lowered.project array (Index start), Lowered.make_uint64_constant (Z.to_int count), element)
  in
  Option.iter
    (fun stop ->
      check_bounds state ~origin ~violation:(Test (Greater, stop, length)) "range out of bounds")
    stop;
  let stop = Option.value stop ~default:length in
  check_bounds state ~origin ~violation:(Test (Greater, start, stop)) "range out of bounds";
  let count = Lowering.allocate_temporary state (Ground.make_builtin UInt64) in
  Emit_c.Ir_builder.emit state.builder (Assign (count, Binary (Subtract, stop, start)));
  let range_type : Ground.ty =
    match ground_sequence state sequence with
    | Named { path; _ } as text when Well_known.is String path -> text
    | Named _ | Function _ | Tuple _ | Never ->
        Named { path = Well_known.make_path List; arguments = [ Type element ] }
  in
  Targets.lower_borrowed_sequence state range_type
    ~buffer:(Address { place = first; writable = false })
    ~length:(Copy count)

let rec lower_place state (written : Mir.place) : Lowered.place =
  let root =
    match written.root with
    | Local local -> lookup_local_place state local
    | Constant { path; substitution } -> Targets.lower_static_constant state path substitution
    | Literal { value; type_ } ->
        Targets.lower_literal_place state (Lowering.ground state type_) value
  in
  List.fold_left
    (fun place (projection : Mir.projection) ->
      let place = Lowering.read_through_view state place in
      match projection with
      | Field field -> Lowered.project place (Field field)
      | Tuple_element index -> Lowered.project place (Field (string_of_int index))
      | Variant_field { variant; field } -> Lowered.project place (Variant_field { variant; field })
      | Deref -> Lowered.project place Deref
      | Element { index; sequence; origin; _ } ->
          lower_element state place (lower_index state index) ~sequence ~origin
      | Range { start; stop; sequence; origin; _ } ->
          lower_range state place (lower_index state start)
            (Option.map (lower_index state) stop)
            ~sequence ~origin)
    root written.projections

and lower_index state (index : Mir.operand) : Lowered.operand =
  match index with
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> Copy (lower_place state place)
  | Immediate { value = Integer number; _ } -> Lowered.make_uint64_constant (Z.to_int number)
  | Immediate { value = Unit | Float _ | Boolean _; _ } ->
      Definitions.raise_bug "an index that is not an integer"

let list_variants (state : Lowering.state) (ty : Ground.ty) :
    (string option * (string * Ground.ty) list) list =
  let ground_fields fields =
    List.map
      (fun (name, (member : Memory_layout.member)) ->
        match member with
        | Typed field_ty -> (name, field_ty)
        | Raw _ ->
            Definitions.raise_bug "a field %s of %s that no Truss type names" name
              (Ground.to_string ty))
      fields
  in
  match Memory_layout.compute_shape state.context.env ty with
  | Record fields -> [ (None, ground_fields fields) ]
  | Sum variants ->
      List.map
        (fun (variant_shape : Memory_layout.variant_shape) ->
          (Some variant_shape.name, ground_fields variant_shape.fields))
        variants
  | Scalar _ | Array _ | View_pointer _ ->
      Definitions.raise_bug "the fields of %s, which has none" (Ground.to_string ty)

let make_body_frame (state : Lowering.state) ?owner ?returns_into
    ?(passed : Language.Mode.t list option) ~lambdas (body : Mir.Graph.body) : Lowering.mir_frame =
  let find_passed_mode local : Language.Mode.t option =
    Option.bind passed (fun modes ->
        Option.map (List.nth modes) (List.find_index (Int.equal local) body.parameters))
  in
  let needs_drop (path : Moves.path) =
    let rec find_path_type ty = function
      | [] -> Some ty
      | projection :: rest -> (
          match (Ground.find_mut ty, (projection : Mir.projection)) with
          | Some inner, Deref -> find_path_type inner rest
          | _ -> (
              let member =
                match
                  (Memory_layout.compute_shape state.context.env ty, (projection : Mir.projection))
                with
                | Record fields, Field name -> List.assoc_opt name fields
                | Record fields, Tuple_element index -> List.assoc_opt (string_of_int index) fields
                | Sum variants, Variant_field { variant; field } ->
                    Option.bind
                      (List.find_opt
                         (fun (shape : Memory_layout.variant_shape) -> shape.name = variant)
                         variants)
                      (fun (shape : Memory_layout.variant_shape) ->
                        List.assoc_opt field shape.fields)
                | _ -> None
              in
              match member with Some (Typed field_ty) -> find_path_type field_ty rest | _ -> None))
    in
    match
      find_path_type (Lowering.ground state body.locals.(path.local).type_) path.projections
    with
    | Some ty -> not (Lowering.is_trivial state ty)
    | None -> false
  in
  let moves = Moves.analyse ~find_passed:find_passed_mode ~tracks:needs_drop body in
  {
    body;
    lambdas;
    places = Hashtbl.create 32;
    owner;
    returns_into;
    provides = [];
    returned =
      Array.fold_left
        (fun returned (block : Mir.Graph.basic_block) ->
          match block.terminator with
          | Return (Some (Use { place = { root = Local local; projections = [] }; _ }))
            when body.locals.(local).kind = Temporary ->
              local :: returned
          | _ -> returned)
        [] body.blocks;
    taken = [];
    moves;
    flags =
      List.map
        (fun (path : Moves.path) ->
          ( path,
            Lowered.make_local_place
              (Emit_c.Ir_builder.allocate_local state.builder ~is_zeroed:true (Raw Bool)) ))
        (Moves.list_flagged moves);
    move_state = Moves.copy_entry_state moves 0;
    move_state_at_return = None;
    block = 0;
  }

let make_owned_locals state =
  let frame = require_mir_frame state in
  let parts =
    Array.fold_left
      (fun parts (block : Mir.Graph.basic_block) ->
        match block.terminator with For { part; _ } -> part :: parts | _ -> parts)
      [] frame.body.blocks
  in
  Array.iteri
    (fun local _ ->
      if
        Moves.owns frame.moves local
        && (not (List.mem local frame.body.parameters))
        && not (List.mem local parts)
      then ignore (lookup_local_place state local))
    frame.body.locals

let make_field_projection variant field : Lowered.projection =
  match variant with Some variant -> Variant_field { variant; field } | None -> Field field

let lower_owned_place state (written : Mir.place) =
  match written.root with
  | Literal _ -> Definitions.raise_bug "a literal used as an owned value"
  | Local _ | Constant _ -> lower_place state written

let take_place state (written : Mir.place) =
  let frame = require_mir_frame state in
  frame.taken <- written :: frame.taken;
  lower_owned_place state written

let compute_operand_type state operand = Lowering.ground state (Mir.extract_operand_type operand)

let lower_constant state ty (value : Mir.constant) : Lowered.operand =
  match value with
  | Unit -> Definitions.raise_bug "a unit constant as a value"
  | Integer number -> Targets.lower_literal state ty (Integer_value number)
  | Float number -> Targets.lower_literal state ty (Float_value number)
  | Boolean truth -> Constant (Bool truth)

let make_mut_borrow_operand state (written : Mir.place) inner : Lowered.operand =
  let source = lower_place state written in
  let pointer = Lowering.allocate_local state (Raw (Pointer (Data inner))) in
  Emit_c.Ir_builder.emit state.builder
    (Assign (pointer, Convert (Address { place = source; writable = true }, Pointer (Data inner))));
  Copy pointer

let lower_operand state (operand : Mir.operand) : Lowered.operand =
  let ty = compute_operand_type state operand in
  match operand with
  | Immediate { value; _ } -> lower_constant state ty value
  | Use { place = written; _ } ->
      Lowering.make_owned_operand state (lower_owned_place state written) ty
  | Take { place = written; _ } -> Lowering.make_owned_operand state (take_place state written) ty
  | Borrow { place = written; mode = Mut; _ } when Option.is_some (Ground.find_mut ty) ->
      make_mut_borrow_operand state written (Option.get (Ground.find_mut ty))
  | Borrow { place = written; _ } -> Copy (lower_place state written)

let lower_operand_place state (operand : Mir.operand) : Lowered.place =
  let ty = compute_operand_type state operand in
  match operand with
  | Borrow { place = written; mode = Mut; _ } when Option.is_some (Ground.find_mut ty) ->
      let held = Lowering.allocate_temporary state ty in
      Emit_c.Ir_builder.emit state.builder
        (Assign
           ( held,
             Convert
               ( Address { place = lower_place state written; writable = true },
                 Pointer (Data (Option.get (Ground.find_mut ty))) ) ));
      held
  | Borrow { place = written; _ } -> lower_place state written
  | Use { place = { root = Local local; projections = [] } as written; _ }
    when (lookup_local_info state local).kind = Temporary ->
      lower_place state written
  | Use { place = written; _ } ->
      let held = Lowering.allocate_temporary state ty in
      Lowering.take state (lower_owned_place state written) ty ~destination:held;
      held
  | Take { place = written; _ } ->
      let held = Lowering.allocate_temporary state ty in
      Lowering.take state (take_place state written) ty ~destination:held;
      held
  | Immediate { value = Unit; _ } -> Lowering.allocate_temporary state ty
  | Immediate { value; _ } ->
      let held = Lowering.allocate_temporary state ty in
      Emit_c.Ir_builder.emit state.builder (Assign (held, Use (lower_constant state ty value)));
      held

let write_operand state (operand : Mir.operand) (destination : Lowered.place) =
  let ty = compute_operand_type state operand in
  match operand with
  | Immediate { value = Unit; _ } -> ()
  | Immediate { value; _ } ->
      Emit_c.Ir_builder.emit state.builder
        (Assign (destination, Use (lower_constant state ty value)))
  | Use { place = written; _ } ->
      Lowering.take state (lower_owned_place state written) ty ~destination
  | Take { place = written; _ } -> Lowering.take state (take_place state written) ty ~destination
  | Borrow { place = written; mode = Mut; _ } when Option.is_some (Ground.find_mut ty) ->
      Emit_c.Ir_builder.emit state.builder
        (Assign
           ( destination,
             Convert
               ( Address { place = lower_place state written; writable = true },
                 Pointer (Data (Option.get (Ground.find_mut ty))) ) ))
  | Borrow { place = written; _ } ->
      Emit_c.Ir_builder.emit state.builder
        (Assign (destination, Use (Copy (lower_place state written))))

let rec make_view_operand state ~(source : Lowered.place) ~source_ty destination_ty :
    Lowered.operand =
  let env = state.Lowering.context.env in
  let source =
    match Memory_layout.find_view_target env source_ty with
    | Some _ -> source
    | None -> Lowering.read_through_view state source
  in
  if
    Ground.compare
      (Memory_layout.erase_copied_views env destination_ty)
      (Memory_layout.erase_copied_views env source_ty)
    = 0
  then Copy source
  else
    match Memory_layout.find_view_target env destination_ty with
    | Some viewed ->
        let pointer = Lowering.allocate_local state (Raw (Pointer (Data viewed))) in
        Emit_c.Ir_builder.emit state.builder
          (Assign
             (pointer, Convert (Address { place = source; writable = false }, Pointer (Data viewed))));
        Copy pointer
    | None ->
        let built = Lowering.allocate_temporary state destination_ty in
        write_view state ~source ~source_ty ~destination:built destination_ty;
        Copy built

and write_view state ~(source : Lowered.place) ~source_ty ~(destination : Lowered.place)
    destination_ty =
  let env = state.Lowering.context.env in
  let emit statement = Emit_c.Ir_builder.emit state.builder statement in
  let list_typed_fields fields =
    List.filter_map
      (fun (name, (member : Memory_layout.member)) ->
        match member with Typed field_ty -> Some (name, field_ty) | Raw _ -> None)
      fields
  in
  let build_fields variant source_fields destination_fields =
    List.map
      (fun (name, destination_field_ty) ->
        let project : Lowered.projection =
          match variant with
          | Some variant -> Variant_field { variant; field = name }
          | None -> Field name
        in
        match List.assoc_opt name source_fields with
        | Some source_field_ty ->
            ( name,
              make_view_operand state ~source:(Lowered.project source project)
                ~source_ty:source_field_ty destination_field_ty )
        | None -> Definitions.raise_bug "a view with a field %s that its value lacks" name)
      destination_fields
  in
  match
    (Memory_layout.compute_shape env source_ty, Memory_layout.compute_shape env destination_ty)
  with
  | _
    when Ground.compare
           (Memory_layout.erase_copied_views env destination_ty)
           (Memory_layout.erase_copied_views env source_ty)
         = 0
         || Option.is_some (Memory_layout.find_view_target env destination_ty) ->
      emit (Assign (destination, Use (make_view_operand state ~source ~source_ty destination_ty)))
  | Record source_fields, Record destination_fields ->
      emit
        (Assign
           ( destination,
             Build
               {
                 ty = destination_ty;
                 variant = None;
                 fields =
                   build_fields None (list_typed_fields source_fields)
                     (list_typed_fields destination_fields);
               } ))
  | Sum source_variants, Sum destination_variants ->
      let after = Emit_c.Ir_builder.allocate_block state.builder in
      let cases =
        List.map
          (fun (destination_variant : Memory_layout.variant_shape) ->
            let case = Emit_c.Ir_builder.allocate_block state.builder in
            let source_variant =
              match
                List.find_opt
                  (fun (variant : Memory_layout.variant_shape) ->
                    variant.name = destination_variant.name)
                  source_variants
              with
              | Some variant -> variant
              | None ->
                  Definitions.raise_bug "a view with a variant %s that its value lacks"
                    destination_variant.name
            in
            Emit_c.Ir_builder.run_in_block state.builder case (fun () ->
                emit
                  (Assign
                     ( destination,
                       Build
                         {
                           ty = destination_ty;
                           variant = Some destination_variant.name;
                           fields =
                             build_fields (Some destination_variant.name)
                               (list_typed_fields source_variant.fields)
                               (list_typed_fields destination_variant.fields);
                         } ));
                Emit_c.Ir_builder.finish state.builder (Goto after));
            (destination_variant.name, case))
          destination_variants
      in
      Emit_c.Ir_builder.finish state.builder
        (Switch_variant { place = source; cases; default = None });
      Emit_c.Ir_builder.start state.builder after
  | _ ->
      Definitions.raise_bug "a view of %s as %s" (Ground.to_string source_ty)
        (Ground.to_string destination_ty)

let rec rebuild_from_view state ~write_equal ~(source : Lowered.place) ~source_ty
    ~(destination : Lowered.place) destination_ty =
  let env = state.Lowering.context.env in
  let rebuild_from_view = rebuild_from_view ~write_equal in
  let copy_field ~variant (name, (member : Memory_layout.member)) source_fields =
    let project : Lowered.projection =
      match variant with
      | Some variant -> Variant_field { variant; field = name }
      | None -> Field name
    in
    match (member, List.assoc_opt name source_fields) with
    | Typed field_ty, Some (Memory_layout.Typed source_field_ty) ->
        let built = Lowering.allocate_local state (Value field_ty) in
        rebuild_from_view state ~source:(Lowered.project source project) ~source_ty:source_field_ty
          ~destination:built field_ty;
        (name, Lowered.Move built)
    | _ -> Definitions.raise_bug "a copy of a view with a field %s that its value lacks" name
  in
  if
    Ground.compare
      (Memory_layout.erase_copied_views env source_ty)
      (Memory_layout.erase_copied_views env destination_ty)
    = 0
  then write_equal state ~source ~destination destination_ty
  else
    match
      ( Memory_layout.find_view_target env source_ty,
        Memory_layout.compute_shape env source_ty,
        Memory_layout.compute_shape env destination_ty )
    with
    | Some viewed, _, _ ->
        rebuild_from_view state ~source:(Lowered.project source Deref) ~source_ty:viewed
          ~destination destination_ty
    | None, Record source_fields, Record destination_fields ->
        Emit_c.Ir_builder.emit state.builder
          (Assign
             ( destination,
               Build
                 {
                   ty = destination_ty;
                   variant = None;
                   fields =
                     List.map
                       (fun field -> copy_field ~variant:None field source_fields)
                       destination_fields;
                 } ))
    | None, Sum source_variants, Sum destination_variants ->
        let after = Emit_c.Ir_builder.allocate_block state.builder in
        let cases =
          List.map
            (fun (destination_variant : Memory_layout.variant_shape) ->
              let case = Emit_c.Ir_builder.allocate_block state.builder in
              let source_fields =
                match
                  List.find_opt
                    (fun (variant : Memory_layout.variant_shape) ->
                      variant.name = destination_variant.name)
                    source_variants
                with
                | Some variant -> variant.fields
                | None ->
                    Definitions.raise_bug "a copy of a view with a variant %s that its value lacks"
                      destination_variant.name
              in
              Emit_c.Ir_builder.run_in_block state.builder case (fun () ->
                  Emit_c.Ir_builder.emit state.builder
                    (Assign
                       ( destination,
                         Build
                           {
                             ty = destination_ty;
                             variant = Some destination_variant.name;
                             fields =
                               List.map
                                 (fun field ->
                                   copy_field ~variant:(Some destination_variant.name) field
                                     source_fields)
                                 destination_variant.fields;
                           } ));
                  Emit_c.Ir_builder.finish state.builder (Goto after));
              (destination_variant.name, case))
            destination_variants
        in
        Emit_c.Ir_builder.finish state.builder
          (Switch_variant { place = source; cases; default = None });
        Emit_c.Ir_builder.start state.builder after
    | None, _, _ ->
        Definitions.raise_bug "a copy of %s as %s" (Ground.to_string source_ty)
          (Ground.to_string destination_ty)

let copy_from_view =
  rebuild_from_view ~write_equal:(fun (state : Lowering.state) ~source ~destination ty ->
      Drop_and_copy.copy_into state.context.drop_and_copy state.builder ~destination ~source ty)

let borrow_as_read state ~(source : Lowered.place) ~source_ty parameter_ty =
  let env = state.Lowering.context.env in
  let erase_held_views ty =
    Memory_layout.erase_copied_views env
      (Option.value (Memory_layout.find_view_target env ty) ~default:ty)
  in
  let differs_in_held_views =
    Option.is_none (Memory_layout.find_view_target env parameter_ty)
    && Ground.compare (Ground.erase_views source_ty) (Ground.erase_views parameter_ty) = 0
    && Ground.compare (erase_held_views source_ty) (erase_held_views parameter_ty) <> 0
  in
  if not differs_in_held_views then source
  else
    let stand_in = Lowering.allocate_local state (Value parameter_ty) in
    rebuild_from_view state
      ~write_equal:(fun (state : Lowering.state) ~source ~destination _ ->
        Emit_c.Ir_builder.emit state.builder (Assign (destination, Use (Copy source))))
      ~source ~source_ty ~destination:stand_in parameter_ty;
    stand_in

let make_discard_place state = Lowering.allocate_temporary state (Ground.make_builtin Unit)

let compute_mir_place_type state (written : Mir.place) =
  match written with
  | { root = Local local; projections = [] } ->
      Lowering.ground state (lookup_local_info state local).type_
  | _ -> (
      match Lowering.find_place_type state (lower_place state written) with
      | Some (Value ty) -> ty
      | _ -> Definitions.raise_bug "a place of no known type")

let compute_target_type state (target : Mir.place) (value : Mir.rvalue) =
  match (target, value) with
  | _, Operand operand -> compute_operand_type state operand
  | _ -> compute_mir_place_type state target

let reads (value : Mir.rvalue) local =
  let is_in_place (written : Mir.place) = written.root = Local local in
  let is_in_operand (operand : Mir.operand) =
    match operand with
    | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> is_in_place place
    | Immediate _ -> false
  in
  match value with
  | Operand operand | Not operand | Copy operand -> is_in_operand operand
  | Convert { value; _ } -> is_in_operand value
  | Operation { operands; _ } | Tuple operands | Array operands ->
      List.exists is_in_operand operands
  | Compare { left; right; _ } -> is_in_operand left || is_in_operand right
  | Construct { fields; _ } -> List.exists (fun (_, field) -> is_in_operand field) fields
  | Is_variant { place; _ } -> is_in_place place
  | Function_value _ | Lambda _ | Value_parameter _ -> false

let alias state local (source : Lowered.place) ~writable =
  let info = lookup_local_info state local in
  if info.has_several_bindings then begin
    let frame = require_mir_frame state in
    let pointer =
      match Hashtbl.find_opt frame.places local with
      | Some { root = Local pointer; projections = [ Deref ] } -> Lowered.make_local_place pointer
      | Some { root = Local pointer; projections = [ Deref; Field field; Deref ] } ->
          { root = Local pointer; projections = [ Deref; Field field ] }
      | _ ->
          let pointer =
            Lowering.allocate_local state ?name:(find_local_name state local)
              (Pointer { target = Value (Lowering.ground state info.type_); writable })
          in
          bind_local state local (Lowered.project pointer Deref);
          pointer
    in
    Emit_c.Ir_builder.emit state.builder
      (Assign (pointer, Use (Address { place = source; writable })))
  end
  else bind_local state local (Lowering.snapshot state source)
