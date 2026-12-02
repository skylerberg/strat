module Locals = Set.Make (Int)

type step = { mentioned : Lowered.local list; written : Lowered.local option }

let has_deref (place : Lowered.place) = List.mem Lowered.Deref place.projections

let rec collect_place ~is_addressed (place : Lowered.place) ~reads ~addresses =
  (match place.root with
  | Local local when is_addressed && not (has_deref place) -> addresses := local :: !addresses
  | Local local -> reads := local :: !reads
  | Static _ -> ());
  List.iter
    (function
      | Lowered.Index operand -> collect_operand operand ~reads ~addresses
      | Field _ | Variant_field _ | Deref -> ())
    place.projections

and collect_operand (operand : Lowered.operand) ~reads ~addresses =
  match operand with
  | Copy place | Move place -> collect_place ~is_addressed:false place ~reads ~addresses
  | Address { place; _ } | Moved_address place ->
      collect_place ~is_addressed:true place ~reads ~addresses
  | Constant _ -> ()

let collect_operands operands ~reads ~addresses =
  List.iter (fun operand -> collect_operand operand ~reads ~addresses) operands

let collect_rvalue (rvalue : Lowered.rvalue) ~reads ~addresses =
  match rvalue with
  | Use operand | Unary (_, operand) | Convert (operand, _) ->
      collect_operand operand ~reads ~addresses
  | Binary (_, left, right) | Compare (_, left, right) ->
      collect_operands [ left; right ] ~reads ~addresses
  | Build { fields; _ } -> collect_operands (List.map snd fields) ~reads ~addresses
  | Is_variant (place, _) -> collect_place ~is_addressed:false place ~reads ~addresses
  | Function_value { environment; _ } ->
      collect_operands (Option.to_list environment) ~reads ~addresses
  | Data _ -> ()

let list_target_operands : Lowered.target -> Lowered.operand list = function
  | Direct _ | Intrinsic _ | Foreign _ -> []
  | Indirect { code; environment; _ } -> [ code; environment ]
  | Evidence_call { evidence; _ } -> [ evidence ]

let list_failure_operands ~message ~length ~reported ~trace =
  message :: length :: (Option.to_list reported @ Option.to_list trace)

let list_roots (place : Lowered.place) =
  match place.root with Local local -> [ local ] | Static _ -> []

let collect_destination (place : Lowered.place) ~reads ~addresses =
  match place with
  | { root = Local local; projections = [] } -> Some local
  | _ ->
      collect_place ~is_addressed:false place ~reads ~addresses;
      None

type flow = {
  addressed : Lowered.local list;
  reads : Lowered.local list;
  receivers : Lowered.local list;
  written_through : Lowered.local list;
}

type reach = Unreached | Into | Through

let rec find_reach env ~is_writable : Lowered.ty -> reach = function
  | Value ty -> if is_writable && Memory_layout.is_view env ty then Into else Unreached
  | Pointer { target; writable } -> (
      if is_writable then Into
      else
        match find_reach env ~is_writable:writable target with
        | Unreached -> Unreached
        | Into | Through -> Through)
  | Raw _ | Environment _ | Evidence _ | Capabilities _ | Trace -> Unreached

let may_hold_pointer env : Lowered.ty -> bool = function
  | Value ty -> Memory_layout.is_view env ty
  | Pointer _ | Raw _ | Environment _ | Evidence _ | Capabilities _ | Trace -> true

let find_place_type ~local_type (place : Lowered.place) =
  match place.root with
  | Static _ -> None
  | Local local ->
      Some
        (List.fold_left
           (fun (ty : Lowered.ty) (projection : Lowered.projection) ->
             match (projection, ty) with
             | Deref, Pointer { target; _ } -> target
             | (Field _ | Variant_field _ | Index _ | Deref), _ -> ty)
           (local_type local) place.projections)

let find_place_reach env ~local_type ~is_writable place =
  match Option.map (find_reach env ~is_writable) (find_place_type ~local_type place) with
  | Some Into when has_deref place -> Through
  | Some reach -> reach
  | None -> Unreached

let find_passed_reach env ~local_type (operand : Lowered.operand) =
  match operand with
  | Address { place; writable } -> find_place_reach env ~local_type ~is_writable:writable place
  | Copy place | Move place | Moved_address place ->
      find_place_reach env ~local_type ~is_writable:false place
  | Constant _ -> Unreached

let find_result_reach env ~local_type place =
  match find_place_type ~local_type place with
  | Some ty when may_hold_pointer env ty -> if has_deref place then Through else Into
  | Some _ | None -> Unreached

let list_operand_roots : Lowered.operand -> Lowered.local list = function
  | Address { place; _ } | Copy place | Move place | Moved_address place -> list_roots place
  | Constant _ -> []

let sort_by_reach reached =
  List.fold_right
    (fun (reach, roots) (receivers, written_through) ->
      match reach with
      | Unreached -> (receivers, written_through)
      | Into -> (roots @ receivers, written_through)
      | Through -> (receivers, roots @ written_through))
    reached ([], [])

let list_call_stores env ~local_type operands (result : Lowered.destination) =
  sort_by_reach
    ((match result with
       | Discarded -> []
       | Returned place | Written place ->
           [ (find_result_reach env ~local_type place, list_roots place) ])
    @ List.map
        (fun operand -> (find_passed_reach env ~local_type operand, list_operand_roots operand))
        operands)

let describe_statement env ~local_type (statement : Lowered.statement) =
  let reads = ref [] and addresses = ref [] in
  let written, (receivers, written_through) =
    match statement with
    | Assign (place, rvalue) ->
        collect_rvalue rvalue ~reads ~addresses;
        (collect_destination place ~reads ~addresses, (list_roots place, []))
    | Call { target; arguments; result } -> (
        let operands = list_target_operands target @ arguments in
        collect_operands operands ~reads ~addresses;
        let stores =
          match target with
          | Intrinsic _ | Foreign _ ->
              let results =
                match result with
                | Discarded -> []
                | Returned place | Written place -> list_roots place
              in
              (results @ !reads @ !addresses, [])
          | Direct _ | Indirect _ | Evidence_call _ ->
              list_call_stores env ~local_type operands result
        in
        match result with
        | Discarded -> (None, stores)
        | Returned place | Written place -> (collect_destination place ~reads ~addresses, stores))
    | Drop place | Free_block { place; _ } ->
        collect_place ~is_addressed:false place ~reads ~addresses;
        (None, ([], []))
    | Echo { text; length; _ } ->
        collect_operands [ text; length ] ~reads ~addresses;
        (None, ([], []))
    | Fail_obligation_when { test = _, left, right; message; length; reported; trace; _ } ->
        collect_operands
          (left :: right :: list_failure_operands ~message ~length ~reported ~trace)
          ~reads ~addresses;
        (None, ([], []))
    | Fork { branches } ->
        collect_operands (List.map snd branches) ~reads ~addresses;
        (None, ([], []))
    | Fork_range { environment; first; last; _ } ->
        collect_operands [ environment; first; last ] ~reads ~addresses;
        (None, ([], []))
  in
  ( { mentioned = !addresses @ !reads; written },
    if receivers = [] && written_through = [] then None
    else Some { addressed = !addresses; reads = !reads; receivers; written_through } )

let describe_terminator (terminator : Lowered.terminator) =
  let reads = ref [] and addresses = ref [] in
  (match terminator with
  | Goto _ | Unreachable -> ()
  | Branch { test = _, left, right; _ } -> collect_operands [ left; right ] ~reads ~addresses
  | Switch { value; _ } -> collect_operand value ~reads ~addresses
  | Switch_variant { place; _ } -> collect_place ~is_addressed:false place ~reads ~addresses
  | Return operand -> collect_operands (Option.to_list operand) ~reads ~addresses
  | Fail { message; length; reported; trace; _ } ->
      collect_operands (list_failure_operands ~message ~length ~reported ~trace) ~reads ~addresses);
  { mentioned = !reads @ !addresses; written = None }

type propagation = {
  mutable reached : Locals.t;
  mutable targets : Locals.t;
  sources : Lowered.local list;
  stores : Lowered.local list;
}

let pointee_work_limit = 4_000_000

let find_pointees flows ~candidates =
  let flows =
    Array.of_list
      (List.map
         (fun (flow : flow) ->
           {
             reached = Locals.inter (Locals.of_list flow.addressed) candidates;
             targets = Locals.of_list flow.receivers;
             sources = flow.addressed @ flow.reads;
             stores = flow.receivers @ flow.written_through;
           })
         flows)
  in
  let index_flows list_locals =
    let indexed = Hashtbl.create 64 in
    Array.iteri
      (fun index flow ->
        List.iter
          (fun local ->
            Hashtbl.replace indexed local
              (index :: Option.value (Hashtbl.find_opt indexed local) ~default:[]))
          (list_locals flow))
      flows;
    fun local -> Option.value (Hashtbl.find_opt indexed local) ~default:[]
  in
  let read_by = index_flows (fun flow -> flow.sources)
  and stored_by = index_flows (fun flow -> flow.stores) in
  let pointees = Hashtbl.create 64 in
  let read local = Option.value (Hashtbl.find_opt pointees local) ~default:Locals.empty in
  let additions = Queue.create () in
  let work = ref 0 in
  let add_pointees target added =
    work := !work + Locals.cardinal added;
    if !work > pointee_work_limit then raise_notrace Exit;
    let added = Locals.diff (Locals.remove target added) (read target) in
    if not (Locals.is_empty added) then begin
      Hashtbl.replace pointees target (Locals.union (read target) added);
      Queue.add (target, added) additions
    end
  in
  match
    Array.iter
      (fun flow -> Locals.iter (fun target -> add_pointees target flow.reached) flow.targets)
      flows;
    while not (Queue.is_empty additions) do
      let local, added = Queue.pop additions in
      List.iter
        (fun index ->
          let flow = flows.(index) in
          let reached = Locals.diff added flow.reached in
          if not (Locals.is_empty reached) then begin
            flow.reached <- Locals.union flow.reached reached;
            Locals.iter (fun target -> add_pointees target reached) flow.targets
          end)
        (read_by local);
      List.iter
        (fun index ->
          let flow = flows.(index) in
          let targets = Locals.diff added flow.targets in
          if not (Locals.is_empty targets) then begin
            flow.targets <- Locals.union flow.targets targets;
            Locals.iter (fun target -> add_pointees target flow.reached) targets
          end)
        (stored_by local)
    done
  with
  | () -> Some read
  | exception Exit -> None

let list_intervals env ~local_type ~blocks ~candidates =
  let flows = ref [] in
  let described =
    List.map
      (fun (block, statements, terminator) ->
        let steps =
          List.map
            (fun statement ->
              let step, flow = describe_statement env ~local_type statement in
              Option.iter (fun flow -> flows := flow :: !flows) flow;
              step)
            statements
          @ Option.to_list (Option.map describe_terminator terminator)
        in
        (block, steps, terminator))
      blocks
  in
  let pointees, candidates =
    match find_pointees !flows ~candidates with
    | Some pointees -> (pointees, candidates)
    | None ->
        let addressed =
          List.fold_left
            (fun addressed (flow : flow) -> Locals.union addressed (Locals.of_list flow.addressed))
            Locals.empty !flows
        in
        ((fun _ -> Locals.empty), Locals.diff candidates addressed)
  in
  let list_used step =
    List.fold_left
      (fun used local ->
        let used = if Locals.mem local candidates then Locals.add local used else used in
        Locals.union (pointees local) used)
      Locals.empty step.mentioned
  in
  let steps = Hashtbl.create 64 in
  List.iter
    (fun (block, block_steps, _) ->
      Hashtbl.replace steps block
        (Array.of_list (List.map (fun step -> (step, list_used step)) block_steps)))
    described;
  let written_candidate step =
    match step.written with
    | Some local when Locals.mem local candidates -> Some local
    | Some _ | None -> None
  in
  let summaries = Hashtbl.create 64 in
  List.iter
    (fun (block, _, _) ->
      Hashtbl.replace summaries block
        (Array.fold_left
           (fun (generated, killed) (step, used) ->
             ( Locals.union generated (Locals.diff used killed),
               match written_candidate step with
               | Some local -> Locals.add local killed
               | None -> killed ))
           (Locals.empty, Locals.empty) (Hashtbl.find steps block)))
    described;
  let list_successors terminator =
    match terminator with
    | Some terminator -> List.filter (Hashtbl.mem steps) (Lowered.list_successors terminator)
    | None -> []
  in
  let find table block = Option.value (Hashtbl.find_opt table block) ~default:Locals.empty in
  let live_in = Hashtbl.create 64 and live_out = Hashtbl.create 64 in
  let changed = ref true in
  while !changed do
    changed := false;
    List.iter
      (fun (block, _, terminator) ->
        let out =
          List.fold_left
            (fun out successor -> Locals.union (find live_in successor) out)
            Locals.empty (list_successors terminator)
        in
        let generated, killed = Hashtbl.find summaries block in
        let into = Locals.union generated (Locals.diff out killed) in
        if not (Locals.equal into (find live_in block)) then changed := true;
        Hashtbl.replace live_in block into;
        Hashtbl.replace live_out block out)
      (List.rev described)
  done;
  let intervals = Hashtbl.create 64 in
  let widen position local =
    Hashtbl.replace intervals local
      (match Hashtbl.find_opt intervals local with
      | Some (start, finish) -> (min start position, max finish position)
      | None -> (position, position))
  in
  let position = ref 0 in
  List.iter
    (fun (block, _, _) ->
      let block_steps = Hashtbl.find steps block in
      let first = !position in
      position := !position + Array.length block_steps;
      let live = ref (find live_out block) in
      for index = Array.length block_steps - 1 downto 0 do
        let at = first + index in
        let step, used = block_steps.(index) in
        Locals.iter (widen at) !live;
        Option.iter
          (fun local ->
            widen at local;
            live := Locals.remove local !live)
          (written_candidate step);
        live := Locals.union used !live;
        Locals.iter (widen at) !live
      done)
    described;
  List.sort
    (fun (left, left_start, _) (right, right_start, _) ->
      match Int.compare left_start right_start with 0 -> Int.compare left right | order -> order)
    (Hashtbl.fold
       (fun local (start, finish) listed -> (local, start, finish) :: listed)
       intervals [])

let assign env ~local_type ~blocks ~candidates =
  let slots = Hashtbl.create 64 and free = Hashtbl.create 8 and occupants = ref [] in
  List.iter
    (fun (local, start, finish) ->
      let ended, occupied = List.partition (fun (ends, _, _) -> ends < start) !occupants in
      List.iter
        (fun (_, slot, ty) ->
          Hashtbl.replace free ty (slot :: Option.value (Hashtbl.find_opt free ty) ~default:[]))
        ended;
      let ty = local_type local in
      let slot =
        match Hashtbl.find_opt free ty with
        | Some (slot :: rest) ->
            Hashtbl.replace free ty rest;
            slot
        | Some [] | None -> local
      in
      Hashtbl.replace slots local slot;
      occupants := (finish, slot, ty) :: occupied)
    (list_intervals env ~local_type ~blocks ~candidates:(Locals.of_list candidates));
  slots
