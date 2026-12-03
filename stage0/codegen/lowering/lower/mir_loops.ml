let lower_range_loop state ~(schedule : Lowering.schedule) ~(low : Mir.operand)
    ~(high : Mir.operand) ~inclusive ~each =
  let element = Mir_places.compute_operand_type state low in
  let scalar = Lowering.classify_scalar state element in
  let make_constant value : Lowered.operand =
    match scalar with
    | Integer integer -> Lowering.make_int_constant integer (Z.of_int value)
    | Character -> Constant (Character value)
    | _ -> Definitions.raise_bug "a range of %s" (Ground.to_string element)
  in
  let gap =
    match (scalar, Types.list_value_ranges (Types.make_builtin Character)) with
    | Character, [ (_, before); (after, _) ] ->
        Some (Z.to_int (Z.succ before), Z.to_int (Z.pred after))
    | _ -> None
  in
  let allocate_loop_value () = Lowering.allocate_binding state element in
  let index = allocate_loop_value () in
  let stop = allocate_loop_value () in
  Emit_c.Ir_builder.emit state.builder (Assign (index, Use (Mir_places.lower_operand state low)));
  Emit_c.Ir_builder.emit state.builder (Assign (stop, Use (Mir_places.lower_operand state high)));
  let test = Emit_c.Ir_builder.allocate_block state.builder
  and inside = Emit_c.Ir_builder.allocate_block state.builder
  and step = Emit_c.Ir_builder.allocate_block state.builder
  and after = Emit_c.Ir_builder.allocate_block state.builder in
  let depth = List.length state.scopes in
  Emit_c.Ir_builder.finish state.builder (Goto test);
  Emit_c.Ir_builder.start state.builder test;
  Emit_c.Ir_builder.branch state.builder
    (Test ((if inclusive then Less_equal else Less), Copy index, Copy stop))
    ~yes:inside ~no:after;
  Emit_c.Ir_builder.start state.builder inside;
  Lowering.run_in_loop state ~continue_:step ~break_:after ~depth (fun () ->
      let run value =
        Lowering.run_in_scope state (fun () ->
            let bound = allocate_loop_value () in
            Emit_c.Ir_builder.emit state.builder (Assign (bound, value));
            each bound)
      in
      match schedule with
      | Spawned loop ->
          let item = Lowered.make_local_place loop.item in
          Emit_c.Ir_builder.emit state.builder (Assign (item, Convert (Copy index, Integer UInt64)));
          Mir_tasks.spawn_iteration state loop ~on_not_spawned:ignore (fun () ->
              run (Convert (Copy item, scalar)))
      | Sequential -> run (Use (Copy index)));
  Emit_c.Ir_builder.finish state.builder (Goto step);
  Emit_c.Ir_builder.start state.builder step;
  if inclusive then begin
    let next = Emit_c.Ir_builder.allocate_block state.builder in
    Emit_c.Ir_builder.branch state.builder (Test (Equal, Copy index, Copy stop)) ~yes:after ~no:next;
    Emit_c.Ir_builder.start state.builder next
  end;
  Emit_c.Ir_builder.emit state.builder (Assign (index, Binary (Add, Copy index, make_constant 1)));
  Option.iter
    (fun (gap_low, gap_high) ->
      Emit_c.Ir_builder.emit_when state.builder
        (Test (Equal, Copy index, make_constant gap_low))
        (fun () ->
          Emit_c.Ir_builder.emit state.builder (Assign (index, Use (make_constant (gap_high + 1))))))
    gap;
  Emit_c.Ir_builder.finish state.builder (Goto test);
  Emit_c.Ir_builder.start state.builder after

let lower_for_each state ~(schedule : Lowering.schedule) ~(iteration : Mir.iteration)
    ~(each : Lowered.place -> unit) ~origin =
  let owned_each =
    match schedule with
    | Spawned loop -> fun value -> Mir_tasks.spawn_with_item state loop value ~owned:true ~each
    | Sequential -> each
  in
  match iteration with
  | Range { start = low; stop = high; inclusive } ->
      lower_range_loop state ~schedule ~low ~high ~inclusive ~each
  | Pull { cursor; next; _ } ->
      let cursor = Mir_places.lower_place state cursor in
      Targets.pull_loop state
        ~option:(Mir_calls.compute_result_type state next)
        ~call_next:(fun destination ->
          Mir_calls.lower_call_with_places state next [ cursor ] ~destination
            ~site:(Some (Mir_places.locate_site state origin)))
        ~body:owned_each
