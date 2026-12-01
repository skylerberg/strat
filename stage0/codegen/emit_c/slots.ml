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

(* A wholly written local, or [None] after reading the root of a partly written place. *)
let collect_destination (place : Lowered.place) ~reads ~addresses =
  match place with
  | { root = Local local; projections = [] } -> Some local
  | _ ->
      collect_place ~is_addressed:false place ~reads ~addresses;
      None

(* The step a statement takes, and the locals that may receive pointers from what it reads. *)
let describe_statement (statement : Lowered.statement) =
  let reads = ref [] and addresses = ref [] in
  let written, receivers =
    match statement with
    | Assign (place, rvalue) ->
        collect_rvalue rvalue ~reads ~addresses;
        (collect_destination place ~reads ~addresses, list_roots place)
    | Call { target; arguments; result } -> (
        collect_operands (list_target_operands target @ arguments) ~reads ~addresses;
        let passed = !reads @ !addresses in
        match result with
        | Discarded -> (None, passed)
        | Returned place | Written place ->
            (collect_destination place ~reads ~addresses, list_roots place @ passed))
    | Drop place | Free_block { place; _ } ->
        collect_place ~is_addressed:false place ~reads ~addresses;
        (None, [])
    | Defer_free_block { lend; place; _ } ->
        let lend_reads = ref [] and lend_addresses = ref [] in
        collect_operand lend ~reads:lend_reads ~addresses:lend_addresses;
        collect_place ~is_addressed:true place ~reads ~addresses;
        reads := !lend_reads @ !reads;
        addresses := !lend_addresses @ !addresses;
        (None, !lend_reads @ !lend_addresses)
    | Echo { text; length; _ } ->
        collect_operands [ text; length ] ~reads ~addresses;
        (None, [])
    | Fail_obligation_when { test = _, left, right; message; length; reported; trace; _ } ->
        collect_operands
          (left :: right :: list_failure_operands ~message ~length ~reported ~trace)
          ~reads ~addresses;
        (None, [])
    | Fork { branches } ->
        collect_operands (List.map snd branches) ~reads ~addresses;
        (None, [])
    | Fork_range { environment; first; last; _ } ->
        collect_operands [ environment; first; last ] ~reads ~addresses;
        (None, [])
  in
  ( { mentioned = !addresses @ !reads; written },
    if receivers = [] then None else Some (!addresses, !reads, receivers) )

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

(* The candidates each local's pointers may point into, ignoring control flow. Taking a local's
   address points into it and into what it points into; reading a local copies only what it points
   into. A store reaches the receiver and, through it, whatever the receiver may already point
   into. *)
let find_pointees flows ~candidates =
  let pointees = Hashtbl.create 64 in
  let read local = Option.value (Hashtbl.find_opt pointees local) ~default:Locals.empty in
  let changed = ref true in
  while !changed do
    changed := false;
    List.iter
      (fun (addressed, reads, receivers) ->
        let reached =
          List.fold_left
            (fun reached source -> Locals.union (read source) reached)
            (Locals.filter (fun local -> List.mem local addressed) candidates)
            (addressed @ reads)
        in
        List.iter
          (fun receiver ->
            let known = read receiver in
            let updated = Locals.union known (Locals.remove receiver reached) in
            if not (Locals.equal known updated) then begin
              Hashtbl.replace pointees receiver updated;
              changed := true
            end)
          (List.concat_map (fun receiver -> receiver :: Locals.elements (read receiver)) receivers))
      flows
  done;
  read

let list_intervals ~blocks ~candidates =
  let flows = ref [] in
  let described =
    List.map
      (fun (block, statements, terminator) ->
        let steps =
          List.map
            (fun statement ->
              let step, flow = describe_statement statement in
              Option.iter (fun flow -> flows := flow :: !flows) flow;
              step)
            statements
          @ Option.to_list (Option.map describe_terminator terminator)
        in
        (block, steps, terminator))
      blocks
  in
  let pointees = find_pointees !flows ~candidates in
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

let assign ~local_type ~blocks ~candidates =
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
    (list_intervals ~blocks ~candidates:(Locals.of_list candidates));
  slots
