let provide (state : Lowering.state) (provided : Mir.provided list) ~can_use_tasks ~site =
  let enclosing = state.evidence in
  let implementations =
    List.map
      (fun (implementation : Mir.provided) ->
        let place =
          match implementation.value with
          | Use { place = written; _ } | Borrow { place = written; _ } ->
              Mir_places.lower_place state written
          | value -> Mir_places.lower_operand_place state value
        in
        let pointer =
          if Lowering.is_zero_size state (Lowering.ground state implementation.type_) then
            Lowered.Constant Null
          else Address { place; writable = true }
        in
        ( implementation.mode,
          Targets.lower_provided_evidence state ~implementation:pointer ~site
            (List.map
               (fun (provided : Mir.provided_capability) ->
                 (provided.capability, provided.impl, provided.arguments))
               implementation.provides) ))
      provided
  in
  let is_tasks (capability, _) = Path.equal capability (Well_known.make_path Tasks) in
  let tasks =
    if can_use_tasks then
      Option.map snd (List.find_opt is_tasks (List.concat_map snd implementations @ enclosing))
    else None
  in
  let added =
    List.concat_map
      (fun ((mode : Language.Mode.t), evidence) ->
        match tasks with
        | Some tasks when mode = Mut && not (List.exists is_tasks evidence) ->
            Mir_tasks.lock_evidence state ~tasks evidence
        | _ -> evidence)
      implementations
  in
  let frame = Mir_places.require_mir_frame state in
  frame.provides <- enclosing :: frame.provides;
  state.evidence <- added @ enclosing

let rec lower_body (state : Lowering.state) (frame : Lowering.mir_frame) =
  state.frame <- { state.frame with mir = Some frame };
  List.iter
    (fun path ->
      Emit_c.Ir_builder.emit state.builder
        (Assign (List.assoc path frame.flags, Use (Constant (Bool true)))))
    (Moves.list_held_at_entry frame.moves);
  run_region state (Mir_drops.make_region state) ~entry:(0, 0)

and run_region state (region : Mir_drops.region) ~entry:(block, index) =
  let caller = state.frame in
  state.frame <- region.region_frame;
  lower_from state region block index;
  let rec drain () =
    match
      List.fold_left
        (fun first ((block, _, _) as next) ->
          match first with Some (earliest, _, _) when earliest <= block -> first | _ -> Some next)
        None region.pending
    with
    | None -> ()
    | Some (next, lowered, entry) ->
        region.pending <- List.filter (fun (block, _, _) -> block <> next) region.pending;
        Mir_drops.restore state entry;
        Emit_c.Ir_builder.run_in_block state.builder lowered (fun () ->
            lower_from state region next 0;
            Emit_c.Ir_builder.finish state.builder Unreachable);
        drain ()
  in
  drain ();
  state.frame <- caller

and lower_from state (region : Mir_drops.region) block index =
  let basic = (Mir_places.require_mir_frame state).body.blocks.(block) in
  state.frame <- region.region_frame;
  let frame = Mir_places.require_mir_frame state in
  frame.block <- block;
  frame.move_state <- Moves.copy_entry_state frame.moves block;
  if index = 0 then
    List.iter
      (fun path ->
        Emit_c.Ir_builder.emit state.builder
          (Assign (List.assoc path frame.flags, Use (Constant (Bool true)))))
      (Moves.list_given_on_entry frame.moves block);
  List.iteri
    (fun position (statement : Mir.Graph.statement) ->
      if position >= index then
        Emit_c.Ir_builder.with_site state.builder (Mir_places.locate_site state statement.origin)
          (fun () ->
            let before = Moves.copy frame.move_state in
            Moves.apply_moves frame.moves frame.move_state statement;
            Lowering.run_in_statement state (fun () -> lower_statement state statement);
            Moves.apply frame.moves frame.move_state statement;
            Mir_drops.update_flags state ~before)
      else Moves.apply frame.moves frame.move_state statement)
    basic.statements;
  Emit_c.Ir_builder.with_site state.builder (Mir_places.locate_site state basic.terminator_origin)
    (fun () ->
      let before = Moves.copy frame.move_state in
      Moves.apply_terminator_moves frame.moves frame.move_state basic;
      Mir_drops.update_flags state ~before;
      lower_terminator state region basic.terminator ~origin:basic.terminator_origin)

and lower_concurrent_block state (region : Mir_drops.region) ~fork
    ~(branches : Mir.Graph.branch list) ~join =
  let function_type = Mir_tasks.compute_task_function_type state in
  let item = Emit_c.Ir_builder.allocate_local state.builder (Value (Ground.make_builtin UInt64)) in
  Emit_c.Ir_builder.emit state.builder
    (Assign (Lowered.make_local_place item, Use (Lowering.make_int_constant UInt64 Z.zero)));
  Mir_tasks.with_group state (fun group ->
      let functions =
        List.mapi
          (fun index (branch : Mir.Graph.branch) ->
            Mir_tasks.lower_task_body state
              ~id:(Branch { fork; index })
              ~group ~parts:[ item ]
              (fun task ->
                let inner =
                  Mir_drops.make_region state ~enclosing:region ~ending:(fork, task.end_block)
                in
                run_region state inner ~entry:(branch.entry, 0)))
          branches
      in
      List.iter
        (fun code ->
          let function_value =
            Lowered.make_local_place (Emit_c.Ir_builder.allocate_local state.builder function_type)
          in
          Emit_c.Ir_builder.emit state.builder (Assign (function_value, code));
          ignore
            (Mir_tasks.call_tasks_bool state Tasks_spawn
               [ group; function_value; Lowered.make_local_place item ]))
        functions);
  match join with
  | Some join -> Mir_drops.goto state region join
  | None -> Lowering.emit_unreachable_block state

and lower_statement state (statement : Mir.Graph.statement) =
  let origin = statement.origin in
  match statement.kind with
  | Provide_start { provided; can_use_tasks } ->
      provide state provided ~can_use_tasks ~site:(Some (Mir_places.locate_site state origin))
  | Provide_end -> (
      let frame = Mir_places.require_mir_frame state in
      match frame.provides with
      | enclosing :: rest ->
          state.evidence <- enclosing;
          frame.provides <- rest
      | [] -> Definitions.raise_bug "the end of a provide that did not start")
  | Basic basic -> lower_basic state basic ~origin

and lower_basic state (basic : Mir.basic) ~origin =
  match basic with
  | Assign { target; value; _ } -> assign state target value ~origin
  | Call { destination; call } ->
      let destination =
        match destination with
        | Some written ->
            let destination = Mir_places.lower_place state written in
            (match Lowering.find_place_type state destination with
            | Some (Value ty) -> Mir_drops.drop_overwritten state written destination ty
            | _ -> ());
            destination
        | None -> Mir_places.make_discard_place state
      in
      lower_call_into state call destination ~origin
  | Lend { part; call } -> lend state part call ~origin
  | Live _ | Loan_start _ | Loan_end _ | Ghost_assert _ | Proof _ | Evaluated_assert _ -> ()
  | Dead locals -> List.iter (Mir_drops.end_local state) locals
  | Assert condition ->
      let holds = Mir_places.lower_operand state condition in
      let failed = Emit_c.Ir_builder.allocate_block state.builder
      and after = Emit_c.Ir_builder.allocate_block state.builder in
      Emit_c.Ir_builder.branch state.builder (Holds holds) ~yes:after ~no:failed;
      Emit_c.Ir_builder.start state.builder failed;
      let message =
        "assert "
        ^ Lowering.quote_span state (Mir_places.read_spans state).(Source.locate_origin origin)
      in
      Emit_c.Ir_builder.finish state.builder
        (Fail
           {
             failure = Assertion;
             message = Constant (Bytes message);
             length = Lowered.make_uint64_constant (String.length message);
             site = Mir_places.locate_site state origin;
             reported = None;
             trace = None;
           });
      Emit_c.Ir_builder.start state.builder after
  | Echo echoed ->
      Targets.echo state
        (Mir_places.lower_operand_place state echoed)
        (Mir_places.compute_operand_type state echoed)
        ~site:(Mir_places.locate_site state origin)

and assign state (target : Mir.place) (value : Mir.rvalue) ~origin =
  match (target, value) with
  | { root = Local local; projections = [] }, Operand (Borrow { place = source; mode; _ }) ->
      Mir_places.alias state local (Mir_places.lower_place state source) ~writable:(mode = Mut)
  | _ -> (
      let ty = Mir_places.compute_target_type state target value in
      let types_ty =
        match target with
        | { root = Local local; projections = [] } ->
            Some (Mir_places.lookup_local_info state local).type_
        | _ -> None
      in
      let reads_target =
        match target.root with
        | Local local -> Mir_places.reads value local
        | Constant _ | Literal _ -> false
      in
      let evaluated =
        if reads_target then begin
          let fresh = Lowering.allocate_temporary state ty in
          lower_rvalue_into ?types_ty state value fresh ty ~origin;
          Some fresh
        end
        else None
      in
      let destination = Mir_places.lower_place state target in
      let frame = Mir_places.require_mir_frame state in
      if List.mem target frame.taken then
        frame.taken <- List.filter (fun taken -> taken <> target) frame.taken
      else Mir_drops.drop_overwritten state target destination ty;
      match evaluated with
      | Some fresh ->
          Emit_c.Ir_builder.emit state.builder
            (Assign (destination, Use (Lowering.make_owned_operand state fresh ty)))
      | None -> lower_rvalue_into ?types_ty state value destination ty ~origin)

and lower_rvalue_into ?types_ty state (rvalue : Mir.rvalue) (destination : Lowered.place) ty ~origin
    =
  let assign built = Emit_c.Ir_builder.emit state.builder (Assign (destination, built)) in
  match rvalue with
  | Operand operand -> Mir_places.write_operand state operand destination
  | Operation { operation; type_arguments; operands } ->
      let type_arguments, value_arguments = Mir_places.split_arguments state type_arguments in
      ignore
        (Intrinsics.lower ~value_arguments
           ?reported:(Mir_places.find_reported_site state)
           ~trace:(Lowering.find_panic_trace state) state.context.env state.builder
           state.context.types (Scalar operation) ~type_arguments
           (List.map
              (fun operand ->
                let operand_ty = Mir_places.compute_operand_type state operand in
                if Storage.find_storage_element operand_ty <> None then
                  Intrinsics.Place (Mir_places.lower_operand_place state operand)
                else Intrinsics.Value (Mir_places.lower_operand state operand))
              operands)
           ~destination:(Some destination)
           ~site:(Mir_places.locate_site state origin))
  | Compare { comparison; left; right } ->
      assign
        (Compare
           ( Mir_places.convert_comparison comparison,
             Mir_places.lower_operand state left,
             Mir_places.lower_operand state right ))
  | Not inner -> assign (Unary (Not, Mir_places.lower_operand state inner))
  | Construct { variant; fields; type_ } ->
      let built = Lowering.ground state type_ in
      let fields =
        List.map (fun (name, field) -> (name, Mir_places.lower_operand state field)) fields
      in
      assign (Build { ty = built; variant; fields })
  | Array elements ->
      List.iteri
        (fun index element ->
          Mir_places.write_operand state element
            (Lowered.project destination (Index (Lowered.make_uint64_constant index))))
        elements
  | Is_variant { place = tested; variant } ->
      assign
        (Is_variant (Lowering.read_through_view state (Mir_places.lower_place state tested), variant))
  | Convert { conversion = Widen; value = inner; _ } -> (
      match (Mir_places.compute_operand_type state inner, ty) with
      | Function source, Function target when source <> target ->
          let source_place = Mir_places.lower_operand_place state inner in
          List.iter
            (fun project ->
              Emit_c.Ir_builder.emit state.builder
                (Assign (project destination, Use (Copy (project source_place)))))
            [
              Builtin_records.Function_value.project_code;
              Builtin_records.Function_value.project_environment;
            ]
      | _ -> Mir_places.write_operand state inner destination)
  | Convert { conversion = To_integer | From_integer; _ } ->
      Definitions.raise_bug "a conversion that exists only in specifications"
  | Convert { conversion = To_view; value; _ } ->
      Mir_places.write_view state
        ~source:(Mir_places.lower_operand_place state value)
        ~source_ty:(Mir_places.compute_operand_type state value)
        ~destination ty
  | Copy source ->
      let place = Mir_places.lower_operand_place state source in
      let source_ty =
        match Lowering.find_place_type state place with
        | Some (Value ty) -> ty
        | _ -> Mir_places.compute_operand_type state source
      in
      Mir_places.copy_from_view state ~source:place ~source_ty ~destination ty
  | Function_value { path; instantiation; _ } -> (
      match ty with
      | Function function_type ->
          let adapter : Lowered.Item.generated =
            Adapter
              {
                function_ = path;
                instantiation = Mir_calls.ground_instantiation state instantiation;
                ty = function_type;
              }
          in
          assign (Function_value { code = Item (Generated adapter); environment = None })
      | _ -> Definitions.raise_bug "a function value of type %s" (Ground.to_string ty))
  | Value_parameter parameter -> (
      match Mir_places.ground_argument state (Value (Value_parameter parameter)) with
      | Value number -> assign (Use (Targets.lower_literal state ty (Integer_value number)))
      | _ -> Definitions.raise_bug "the value parameter %s is not a number" parameter.name)
  | Lambda { body = index; captures; _ } ->
      let function_type =
        match ty with
        | Function function_type -> function_type
        | _ -> Definitions.raise_bug "a lambda of %s" (Ground.to_string ty)
      in
      let lambdas = (Mir_places.require_mir_frame state).lambdas in
      let lambda = lambdas.(index) in
      Targets.lower_nested_function state ~function_type
        ~output:
          (match types_ty with
          | Some (Types.Function function_type) -> Some (Types.Returns function_type.output)
          | _ -> None)
        ~captures:
          (List.map
             (fun (capture : Mir.capture) : Targets.capture ->
               {
                 place = Mir_places.lower_place state capture.place;
                 type_ = Lowering.ground state capture.type_;
                 is_writable = capture.is_modified;
               })
             captures)
        ~body:(fun inner ~captures:capture_places parameter_places ->
          inner.frame <-
            {
              inner.frame with
              mir =
                Some
                  (Mir_places.make_body_frame inner
                     ~owner:(Lowering.lookup_innermost_scope inner)
                     ~passed:(List.map (fun (_, mode, _) -> mode) parameter_places)
                     ~lambdas lambda);
            };
          List.iter2 (Mir_places.bind_local inner) lambda.captures capture_places;
          Mir_places.make_owned_locals inner;
          List.iter2
            (fun local (place, _, _) -> Mir_places.bind_local inner local place)
            lambda.parameters parameter_places;
          lower_body inner (Option.get inner.frame.mir))
        destination
  | Specification _ -> Definitions.raise_bug "a specification's expression in code that runs"

and lower_mir_into ?(arguments = []) (state : Lowering.state) (expression_mir : Mir.Graph.t)
    (destination : Lowered.place) =
  let expression_mir = Loop_parts.end_parts expression_mir in
  let caller = state.frame in
  let exit = Emit_c.Ir_builder.allocate_block state.builder in
  let frame =
    Mir_places.make_body_frame state ~returns_into:destination ~lambdas:expression_mir.lambdas
      expression_mir.body
  in
  let inlined = { caller with exit = Some (exit, List.length state.scopes); mir = Some frame } in
  state.frame <- inlined;
  List.iter2 (Mir_places.bind_local state) expression_mir.body.parameters arguments;
  lower_body state frame;
  Emit_c.Ir_builder.finish state.builder Unreachable;
  Emit_c.Ir_builder.start state.builder exit;
  state.frame <- caller

and lower_call_into state (call : Mir.call) destination ~origin =
  match call.callee.target with
  | Function _ | Trait_method _ -> (
      let path, instantiation = Mir_calls.resolve_item state call.callee in
      let signature, substitution = Mir_calls.read_callee_signature state path instantiation in
      let arguments = Mir_calls.evaluate_arguments state signature substitution call in
      match signature.output with
      | Returns _ ->
          Targets.lower_item_call state
            (Lowered.Item.make_code path instantiation)
            ~signature ~substitution ~arguments ~destination
            ~site:(Some (Mir_places.locate_site state origin))
            ()
      | Lends _ -> Definitions.raise_bug "a lending call that lends no part")
  | Intrinsic { operation; type_arguments } ->
      Mir_calls.lower_intrinsic state operation ~type_arguments call.arguments
        ~destination:(Some destination)
        ~site:(Mir_places.locate_site state origin)
  | Capability_method { capability; name } ->
      let slot, signature = Targets.lookup_capability_method state.context capability name in
      let arguments =
        Mir_calls.evaluate_arguments state
          { signature with receiver = None }
          Types.no_substitution call
      in
      if Targets.lacks_assumed_evidence state capability then Lowering.emit_unreachable_block state
      else if Path.equal capability Definitions.panic_path then
        match (arguments, Lowering.find_panic_trace state) with
        | [ (_, _, message) ], Some trace ->
            ignore
              (Intrinsics.lower state.context.env state.builder state.context.types (Runtime Crash)
                 ~type_arguments:[] [ Intrinsics.Place message ] ~destination:None
                 ~site:(Mir_places.locate_site state origin)
                 ~trace:(Some trace))
        | [ _ ], None -> Definitions.raise_bug "Panic.crash where Panic has no evidence"
        | _ -> Definitions.raise_bug "Panic.crash takes one message"
      else begin
        let c_signature, result = Targets.make_entry_signature state.context signature in
        let target =
          Lowered.Evidence_call
            {
              evidence = Targets.lookup_evidence state capability;
              capability;
              slot;
              signature = c_signature;
            }
        in
        Emit_c.Ir_builder.emit state.builder
          (Call
             {
               target;
               arguments =
                 List.filter_map
                   (fun (mode, ty, place) -> Targets.pass state mode ty place)
                   arguments;
               result = Convention.make_destination result destination;
             });
        if not c_signature.returns then Lowering.emit_unreachable_block state
      end
  | Indirect function_value ->
      let function_type =
        match Mir_places.compute_operand_type state function_value with
        | Function function_type -> function_type
        | callee_ty -> Definitions.raise_bug "a call of %s" (Ground.to_string callee_ty)
      in
      let value = Mir_places.lower_operand_place state function_value in
      Targets.lower_indirect_call state ~function_type ~value
        ~site:(Some (Mir_places.locate_site state origin))
        (List.map
           (fun argument ->
             let _, _, place = Mir_calls.lower_argument_place state argument in
             place)
           (Mir.list_parameter_arguments call))
        destination

and lend state part (call : Mir.call) ~origin =
  let place =
    match call.callee.target with
    | Function _ | Trait_method _ ->
        let path, instantiation = Mir_calls.resolve_item state call.callee in
        let signature, substitution = Mir_calls.read_callee_signature state path instantiation in
        let arguments = Mir_calls.evaluate_arguments state signature substitution call in
        let part_ty =
          match signature.output with
          | Lends ty -> Monomorphic.ground state.context.monomorphic substitution ty
          | Returns _ -> Definitions.raise_bug "a lending call of a method that does not lend"
        in
        let site =
          Option.value
            (Mir_places.find_reported_site state)
            ~default:(Constant (Site (Mir_places.locate_site state origin)))
        in
        let call destination =
          Targets.lower_item_call state
            (Lowered.Item.make_code path instantiation)
            ~signature ~substitution ~arguments ~lending:[ site ] ~destination
            ~site:(Some (Mir_places.locate_site state origin))
            ()
        in
        if Lowering.is_zero_size state part_ty then begin
          call (Mir_places.make_discard_place state);
          Lowering.allocate_local state (Value part_ty)
        end
        else begin
          let pointer =
            Lowering.allocate_local state (Pointer { target = Value part_ty; writable = true })
          in
          call pointer;
          Lowered.project pointer Deref
        end
    | Capability_method { capability; name } ->
        Targets.raise_lending_capability_method capability name
    | Indirect _ ->
        Definitions.raise_bug "a lending call of a function value, whose type cannot lend"
    | Intrinsic _ -> Definitions.raise_bug "a lending call of an intrinsic, which no intrinsic is"
  in
  Mir_places.bind_local state part place

and lend_part state (part : Mir.operand) =
  match part with
  | Borrow { place = written; _ } -> (
      let lent = Mir_places.lower_place state written in
      if not (Lowering.is_reached_through_pointer state lent) then
        Definitions.raise_bug "a lent place that is not reached through a pointer";
      match Lowering.find_result_place state with
      | Some result ->
          Emit_c.Ir_builder.emit state.builder
            (Assign (result, Use (Address { place = lent; writable = true })))
      | None -> ())
  | Use _ | Take _ | Immediate _ -> Definitions.raise_bug "a lent part that is not a place"

and lower_terminator state (region : Mir_drops.region) (ending : Mir.Graph.terminator) ~origin =
  match ending with
  | Goto target -> Mir_drops.goto state region target
  | Branch { condition; yes; no; _ } ->
      let condition =
        Lowering.run_in_statement state (fun () -> Mir_places.lower_operand state condition)
      in
      let yes = Mir_drops.resolve_jump state region yes
      and no = Mir_drops.resolve_jump state region no in
      Emit_c.Ir_builder.branch state.builder (Holds condition) ~yes ~no;
      Emit_c.Ir_builder.start state.builder (Emit_c.Ir_builder.allocate_block state.builder)
  | Unreachable | Written_unreachable -> Lowering.emit_unreachable_block state
  | Todo ->
      let message = "todo reached" in
      Emit_c.Ir_builder.finish state.builder
        (Fail
           {
             failure = Todo;
             message = Constant (Bytes message);
             length = Lowered.make_uint64_constant (String.length message);
             site = Mir_places.locate_site state origin;
             reported = None;
             trace = None;
           });
      Emit_c.Ir_builder.start state.builder (Emit_c.Ir_builder.allocate_block state.builder)
  | Return returned ->
      (let frame = Mir_places.require_mir_frame state in
       frame.move_state_at_return <- Some (Moves.copy frame.move_state));
      (match (Mir_places.find_result_slot state, returned) with
      | Some _, Some (Use { place = { root = Local local; projections = [] }; _ })
        when List.mem local (Mir_places.require_mir_frame state).returned ->
          ()
      | Some slot, Some returned ->
          Lowering.run_in_statement state (fun () -> Mir_places.write_operand state returned slot)
      | _ -> ());
      Mir_drops.return_from_frame state
  | Iteration_end _ -> Mir_drops.continue_loop state
  | Cancel { task; task_end; winner; number; returned } ->
      Option.iter
        (fun target ->
          let rec locate_branch_region (around : Mir_drops.region) =
            match (around.ending, task, around.enclosing) with
            | Some (ending, _), Branch { fork; _ }, _ when ending = fork -> around
            | _, _, Some enclosing -> locate_branch_region enclosing
            | _, _, None -> Definitions.raise_bug "an early exit from a branch outside its block"
          in
          let branch = locate_branch_region region in
          ignore (Mir_drops.resolve_jump ~entry:branch.start state branch target))
        task_end;
      let value =
        Option.map
          (fun (returned, slot) ->
            let ty = Lowering.ground state (Mir_places.lookup_local_info state slot).type_ in
            let value =
              Lowered.make_local_place (Emit_c.Ir_builder.allocate_local state.builder (Value ty))
            in
            Mir_places.write_operand state returned value;
            (value, ty, slot))
          returned
      in
      Mir_tasks.cancel state ~task ~winner ~number ~value
  | Resume { winner; exits; next } ->
      let cases =
        List.mapi
          (fun index (exit : Mir.Graph.early_exit) ->
            (Z.of_int (index + 1), Mir_drops.resolve_jump state region exit.resume))
          exits
      in
      Emit_c.Ir_builder.finish state.builder
        (Switch
           {
             value = Copy (Mir_places.lookup_local_place state winner);
             cases;
             default = Mir_drops.resolve_jump state region next;
           });
      Emit_c.Ir_builder.start state.builder (Emit_c.Ir_builder.allocate_block state.builder)
  | Yield { part; resume; _ } ->
      Lowering.run_in_statement state (fun () -> lend_part state part);
      Mir_drops.goto state region resume
  | For { iteration; part; body; after; loop; _ } ->
      Mir_drops.claim state region after;
      lower_for_loop state region ~iteration ~part ~body ~loop;
      Mir_drops.goto state region after
  | Fork { fork; concurrent = true; branches; join } ->
      lower_concurrent_block state region ~fork ~branches ~join
  | Fork { fork; concurrent = false; branches; join } -> (
      match branches with
      | [] -> Lowering.emit_unreachable_block state
      | first :: _ when not (Lowering.may_fork state) -> Mir_drops.goto state region first.entry
      | _ -> (
          let forked =
            List.map
              (fun (branch : Mir.Graph.branch) ->
                Lowering.outline state ~parts:[] (fun () ->
                    let end_block = Emit_c.Ir_builder.allocate_block state.builder in
                    run_region state
                      (Mir_drops.make_region state ~enclosing:region ~ending:(fork, end_block))
                      ~entry:(branch.entry, 0);
                    Emit_c.Ir_builder.finish state.builder (Goto end_block);
                    Emit_c.Ir_builder.start state.builder end_block;
                    Emit_c.Ir_builder.finish state.builder (Return None)))
              branches
          in
          Emit_c.Ir_builder.emit state.builder (Fork { branches = forked });
          match join with
          | Some join -> Mir_drops.goto state region join
          | None -> Lowering.emit_unreachable_block state))
  | Join { fork; next } -> (
      match region.ending with
      | Some (ending, end_block) when ending = fork ->
          Emit_c.Ir_builder.finish state.builder (Goto end_block);
          Emit_c.Ir_builder.start state.builder (Emit_c.Ir_builder.allocate_block state.builder)
      | _ -> Mir_drops.goto state region next)

and lower_loop_body (state : Lowering.state) (region : Mir_drops.region) ~part ~body
    (value : Lowered.place) =
  let caller = state.frame in
  state.frame <- region.region_frame;
  Mir_places.bind_local state part value;
  let inner = Mir_drops.make_region ~enclosing:region state in
  state.frame <- caller;
  run_region state inner ~entry:(body, 0)

and lower_for_loop state (region : Mir_drops.region) ~(iteration : Mir.iteration) ~part ~body
    ~(loop : Mir.loop) =
  let origin = loop.origin in
  let task : Mir.task = Iteration { loop = loop.node } in
  let each = lower_loop_body state region ~part ~body in
  match loop.schedule with
  | Concurrent ->
      Mir_tasks.with_group state (fun group ->
          let spawning =
            {
              Lowering.task;
              group;
              item =
                Emit_c.Ir_builder.allocate_local state.builder (Value (Ground.make_builtin UInt64));
              element = Lowering.ground state (Mir_places.lookup_local_info state part).type_;
            }
          in
          Mir_loops.lower_for_each state ~schedule:(Spawned spawning) ~iteration ~each ~origin)
  | Parallel -> Mir_loops.lower_for_each state ~schedule:Chunked ~iteration ~each ~origin
  | Language.Loop_mode.Sequential ->
      Mir_loops.lower_for_each state ~schedule:Sequential ~iteration ~each ~origin

let lower_code (state : Lowering.state) path ~parameters ?lending () =
  let code_mir = Loop_parts.end_parts (Mir_places.read_mir_graph state.context path) in
  let frame =
    Mir_places.make_body_frame state
      ~owner:(Lowering.lookup_innermost_scope state)
      ?lending ~lambdas:code_mir.lambdas code_mir.body
  in
  state.frame <- { state.frame with mir = Some frame };
  List.iter2 (Mir_places.bind_local state) code_mir.body.parameters parameters;
  Mir_places.make_owned_locals state;
  lower_body state frame
