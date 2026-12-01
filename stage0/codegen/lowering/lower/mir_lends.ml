let lend_record (state : Lowering.state) : Lowered.operand =
  match state.lend_record with
  | Some record -> record
  | None ->
      let record : Lowered.operand =
        Address
          {
            place = Lowered.make_local_place (Emit_c.Ir_builder.allocate_local state.builder Lend);
            writable = true;
          }
      in
      state.lend_record <- Some record;
      record

let obtain_lent_call state part : Lowering.lent_call =
  let frame = Mir_places.require_mir_frame state in
  match Hashtbl.find_opt frame.lent_calls part with
  | Some call -> call
  | None ->
      let call =
        {
          Lowering.mark =
            Lowered.make_local_place (Emit_c.Ir_builder.allocate_local state.builder Lend_mark);
          record = lend_record state;
        }
      in
      Hashtbl.replace frame.lent_calls part call;
      call

let emit_mark (state : Lowering.state) (intrinsic : Lowered.intrinsic) (call : Lowering.lent_call) =
  Emit_c.Ir_builder.emit state.builder
    (Call
       {
         target = Intrinsic intrinsic;
         arguments = [ call.record; Address { place = call.mark; writable = true } ];
         result = Discarded;
       })

let find_forwarded_call state (call : Mir.call) : Forwarded.t option =
  match call.callee.target with
  | Capability_method _ | Intrinsic _ | Indirect _ -> None
  | Function _ | Trait_method _ -> (
      match Mir_calls.resolve_item state call.callee with
      | path, instantiation when Path.locate_package path = Path.standard_package ->
          let frame = Mir_places.require_mir_frame state in
          let take_fresh_number () =
            frame.forwarded_locals <- frame.forwarded_locals + 1;
            -frame.forwarded_locals
          in
          let code = Definitions.make_code state.context path instantiation in
          let passes_no_evidence (forwarded_call : Mir.call) =
            Definitions.list_evidence state.context code.substitution forwarded_call.callee.uses
            = []
          in
          Option.bind
            (Forwarded.forward_call ~substitution:code.substitution
               ~make_fresh_local:take_fresh_number
               (Mir_places.read_mir_graph state.context path)
               call)
            (fun (forwarded : Forwarded.t) ->
              if
                (match forwarded.lent with Call call -> passes_no_evidence call | Place _ -> true)
                && List.for_all
                     (fun (_, type_, setup_call) ->
                       Lowering.is_trivial state (Lowering.ground state type_)
                       && passes_no_evidence setup_call)
                     forwarded.setup
              then Some forwarded
              else None)
      | _ -> None)

let is_forwarded_whole (frame : Lowering.mir_frame) part =
  match frame.body.blocks.(frame.block).terminator with
  | Yield { part = Part (Borrow { place = { root = Local lent; projections = [] }; _ }); _ } ->
      lent = part
  | _ -> false

let make_owned_locals state =
  let frame = Mir_places.require_mir_frame state in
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
      then ignore (Mir_places.lookup_local_place state local))
    frame.body.locals
