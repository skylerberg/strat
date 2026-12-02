type memoized = Memoized : 'read Type.Id.t * 'read -> memoized
type memo = { mutable reads : (int * Store.schema * int, memoized) Hashtbl.t option }

type t = {
  store : Store.t;
  records_reads : bool;
  bugs : (int * int, Compiler_bug.t) Hashtbl.t;
  broken : (int * int, unit) Hashtbl.t;
  memo : memo;
}

let create store ~records_reads =
  {
    store;
    records_reads;
    bugs = Hashtbl.create 8;
    broken = Hashtbl.create 8;
    memo = { reads = None };
  }

let memoize_reads tracker run =
  let outer = tracker.memo.reads in
  tracker.memo.reads <- Some (Hashtbl.create 4096);
  Fun.protect ~finally:(fun () -> tracker.memo.reads <- outer) run

exception Cancelled

let cancellation_check : (unit -> bool) ref = ref (fun () -> false)

let with_cancellation is_cancelled run =
  let previous = !cancellation_check in
  cancellation_check := is_cancelled;
  Fun.protect ~finally:(fun () -> cancellation_check := previous) run

let check_cancelled () = if !cancellation_check () then raise Cancelled

type progress = { stage : Kind.stage; completed : int; total : int; building : Path.package option }

let progress_reporter : (progress option -> unit) ref = ref ignore
let current_progress : progress option ref = ref None
let building_package : Path.package option ref = ref None

let with_building package run =
  let outer = !building_package in
  building_package := Some package;
  Fun.protect ~finally:(fun () -> building_package := outer) run

let with_progress report run =
  let previous = !progress_reporter in
  progress_reporter := report;
  Fun.protect ~finally:(fun () -> progress_reporter := previous) run

let track_progress stage ~total run =
  if total = 0 then run ()
  else begin
    let outer = !current_progress in
    let started = { stage; completed = 0; total; building = !building_package } in
    current_progress := Some started;
    !progress_reporter (Some started);
    Fun.protect
      ~finally:(fun () ->
        !progress_reporter !current_progress;
        current_progress := outer;
        !progress_reporter outer)
      run
  end

let measure_percent { completed; total; _ } = if total = 0 then 100 else completed * 100 / total

let replace_progress current revised =
  current_progress := Some revised;
  if measure_percent revised <> measure_percent current then !progress_reporter (Some revised)

let advance_progress stage count =
  match !current_progress with
  | Some current when current.stage = stage ->
      let completed = current.completed + count in
      replace_progress current { current with completed; total = max current.total completed }
  | Some _ | None -> ()

let resize_progress change =
  Option.iter
    (fun current ->
      replace_progress current
        { current with total = max current.completed (current.total + change) })
    !current_progress

let failing_unit : (Kind.stage * int * exn option) option ref = ref None

let with_failing_unit ?raising stage id run =
  failing_unit := Some (stage, id, raising);
  Fun.protect ~finally:(fun () -> failing_unit := None) run

let fail_for_test stage ids =
  match !failing_unit with
  | Some (failing_stage, id, raising) when failing_stage = stage && List.mem id ids -> (
      match raising with
      | Some raised -> raise raised
      | None -> Compiler_bug.raise_bug ~stage:"Database" "a unit fails for a test")
  | Some _ | None -> ()

let reset_broken tracker = Hashtbl.reset tracker.broken
let is_broken tracker stage id = Hashtbl.mem tracker.broken (Kind.rank_stage stage, id)

let record_bug tracker stage ids bug =
  List.iter
    (fun id ->
      Hashtbl.replace tracker.bugs (Kind.rank_stage stage, id) bug;
      Hashtbl.replace tracker.broken (Kind.rank_stage stage, id) ())
    ids

type diagnostic =
  | On_definition of Names.key * Catalog.diagnostic
  | On_file of Path.file * Renderer.file_diagnostic

type recorder = {
  note : Kind.marker -> Kind.target -> int -> string -> unit;
  report : diagnostic -> unit;
}

let untracked =
  {
    note = (fun _ _ _ _ -> ());
    report =
      (fun _ -> Compiler_bug.raise_bug ~stage:"Database" "a diagnostic is reported outside a unit");
  }

let reads = Kind.encode_markers [ Reads ]

let locate (target : Kind.target) id name : Store.endpoint =
  { kind = Kind.rank_target target; id; name }

let locate_unit stage id : Store.endpoint = { kind = Kind.rank_stage stage; id; name = "" }

let mark_stale tracker stage id =
  Store.mark_stale tracker.store ~stage:(Kind.rank_stage stage) ~ids:[ id ]

let mark_readers tracker target id name =
  if tracker.records_reads then
    Store.mark_sources_stale tracker.store ~target:(locate target id name) ~markers:reads

let mark_readers_of_all tracker targets =
  if tracker.records_reads then
    Store.mark_readers_of_targets tracker.store
      ~targets:(List.map (fun (target, id, name) -> locate target id name) targets)
      ~markers:reads

let stages_holding_positions =
  List.fold_left (fun stages stage -> stages lor (1 lsl Kind.rank_stage stage)) 0 [ Kind.Lower ]

let mark_position_holders tracker target id name =
  if tracker.records_reads then
    Store.mark_position_holders_stale tracker.store ~target:(locate target id name) ~markers:reads
      ~stages:stages_holding_positions

let import_kind = Kind.rank_target (Entity Import)
let definition_kind = Kind.rank_target (Entity Definition)

let proof_graph : Store.proof_graph =
  {
    unit_kind = Kind.rank_stage List_calls;
    node_kind = definition_kind;
    markers = Kind.encode_markers [ Calls; Assumes ];
  }

let mark_groups_stale tracker paths =
  if paths <> [] then begin
    let stage = Kind.rank_stage Group_recursion in
    Store.mark_stale tracker.store ~stage ~ids:paths;
    Store.mark_groups_stale_many tracker.store ~stage ~paths
  end

let follow_edge_changes tracker (stage : Kind.stage) changes_by_unit =
  let differs (change : Store.edge_change) marker =
    Kind.has_marker change.before marker <> Kind.has_marker change.after marker
  in
  let rereferenced_paths = ref [] in
  let instantiation_ids = ref [] in
  let reader_targets = ref [] in
  let recursion_paths = ref [] in
  List.iter
    (fun (id, changes) ->
      if stage = Check_body && tracker.records_reads then begin
        List.iter
          (fun (change : Store.edge_change) ->
            if change.changed.kind = definition_kind then begin
              if differs change References then
                rereferenced_paths := change.changed.id :: !rereferenced_paths;
              if differs change Names_as_value then
                reader_targets :=
                  (Kind.Selection Function_values, change.changed.id, "") :: !reader_targets
            end)
          changes;
        if
          List.exists
            (fun (change : Store.edge_change) ->
              change.changed.kind = definition_kind
              && (differs change Instantiates || differs change Grows))
            changes
        then instantiation_ids := id :: !instantiation_ids
      end;
      List.iter
        (fun (change : Store.edge_change) ->
          if change.changed.kind = import_kind && differs change References then
            reader_targets :=
              (Kind.Selection Import_references, change.changed.id, "") :: !reader_targets)
        changes;
      if
        stage = List_calls
        && List.exists
             (fun (change : Store.edge_change) ->
               change.changed.kind = definition_kind
               && (differs change Calls || differs change Assumes))
             changes
      then recursion_paths := id :: !recursion_paths)
    changes_by_unit;
  if !rereferenced_paths <> [] then
    Store.mark_paths_stale tracker.store
      ~stage:(Kind.rank_stage Check_package_usage)
      ~paths:!rereferenced_paths;
  if !instantiation_ids <> [] then begin
    let stage = Kind.rank_stage Check_instantiation in
    Store.mark_stale tracker.store ~stage ~ids:!instantiation_ids;
    Store.mark_reported_units_stale tracker.store ~stage
  end;
  if !reader_targets <> [] then mark_readers_of_all tracker !reader_targets;
  if !recursion_paths <> [] then mark_groups_stale tracker !recursion_paths

let replace_edges tracker stage units =
  let changes = Store.replace_edges tracker.store ~source_kind:(Kind.rank_stage stage) units in
  follow_edge_changes tracker stage changes;
  changes

type observation =
  | Computed of { stage : Kind.stage; ids : int list; reads : int; distinct_reads : int }
  | Unchanged of { stage : Kind.stage; id : int }
  | Written of { stage : Kind.stage; id : int; is_removal : bool }

let observer : (observation -> unit) ref = ref ignore

let with_observer observe run =
  let previous = !observer in
  observer := observe;
  Fun.protect ~finally:(fun () -> observer := previous) run

let report stage id ~is_changed =
  !observer
    (if is_changed then Written { stage; id; is_removal = false } else Unchanged { stage; id })

let encode_diagnostic ~package ~definition ~file (description : _ Description.t) detail :
    Store.diagnostic =
  {
    package = Path.show_package package;
    definition;
    file;
    is_error = description.severity = Error;
    code = Diagnostic.Code.name description.code;
    detail = Marshal.to_string detail [];
  }

let encode_reported : diagnostic -> Store.diagnostic = function
  | On_definition (key, diagnostic) ->
      encode_diagnostic ~package:key.module_.package
        ~definition:(Some (Ids.of_key key))
        ~file:None (Catalog.describe diagnostic) diagnostic
  | On_file (file, diagnostic) ->
      encode_diagnostic ~package:file.module_.package ~definition:None
        ~file:(Some (Ids.of_file file))
        (Renderer.describe_file_diagnostic diagnostic)
        diagnostic

let replace_reported tracker stage units =
  if Kind.may_report stage then
    Store.replace_diagnostics tracker.store ~stage:(Kind.rank_stage stage)
      (List.map
         (fun (unit, reported) : Store.unit_diagnostics ->
           { unit; diagnostics = List.map encode_reported reported })
         units)
  else []

let count_reads noted =
  Hashtbl.fold
    (fun _ markers count -> if Kind.has_marker markers Reads then count + 1 else count)
    noted 0

let list_noted_edges tracker noted =
  Hashtbl.fold
    (fun target markers edges ->
      match if tracker.records_reads then markers else markers land lnot reads with
      | 0 -> edges
      | markers -> { Store.target; markers } :: edges)
    noted []

type 'result captured = {
  result : 'result;
  edges : Store.edge list;
  reads : int;
  distinct_reads : int;
  reported : diagnostic list;
}

let capture tracker stage ~should_note compute =
  let noted = Hashtbl.create 16 in
  let read_count = ref 0 in
  let reported = ref [] in
  let note (marker : Kind.marker) target target_id name =
    if marker = Reads then incr read_count;
    let endpoint = locate target target_id name in
    if should_note endpoint then
      Hashtbl.replace noted endpoint
        (Option.value (Hashtbl.find_opt noted endpoint) ~default:0
        lor Kind.encode_markers [ marker ])
  in
  let report diagnostic =
    if not (Kind.may_report stage) then
      Compiler_bug.raise_bug ~stage:"Database"
        "a unit that computes the %s reports a diagnostic, and its stage reports none"
        (Kind.show_stage stage);
    reported := diagnostic :: !reported
  in
  let result = compute { note; report } in
  {
    result;
    edges = list_noted_edges tracker noted;
    reads = !read_count;
    distinct_reads = count_reads noted;
    reported = List.rev !reported;
  }

let observe_computed stage ids (captured : _ captured) =
  advance_progress stage (List.length ids);
  !observer
    (Computed { stage; ids; reads = captured.reads; distinct_reads = captured.distinct_reads })

let record_unit tracker stage id compute =
  let captured = capture tracker stage ~should_note:(fun _ -> true) compute in
  observe_computed stage [ id ] captured;
  let changes =
    match replace_edges tracker stage [ (id, captured.edges) ] with
    | [ (_, changes) ] -> changes
    | _ -> []
  in
  let is_diagnosed_otherwise =
    List.exists snd (replace_reported tracker stage [ (id, captured.reported) ])
  in
  (captured.result, changes, is_diagnosed_otherwise)

let record_observed tracker stage id compute =
  let result, changes, _ = record_unit tracker stage id compute in
  (result, changes)

let record tracker stage id compute = fst (record_observed tracker stage id compute)

let record_reported tracker stage id compute =
  let result, _, is_diagnosed_otherwise = record_unit tracker stage id compute in
  (result, is_diagnosed_otherwise)

let record_group tracker stage ids ~own compute =
  let own_kinds = List.map (fun fact -> Kind.rank_target (Fact fact)) own in
  let captured =
    capture tracker stage
      ~should_note:(fun endpoint ->
        not (List.mem endpoint.kind own_kinds && List.mem endpoint.id ids))
      compute
  in
  if captured.reported <> [] then
    Compiler_bug.raise_bug ~stage:"Database"
      "a group of units reports a diagnostic, and no one unit of the group holds it";
  observe_computed stage ids captured;
  ignore (replace_edges tracker stage (List.map (fun id -> (id, captured.edges)) ids));
  captured.result

let run_batch tracker ?on_bug stage ids ~compute =
  if ids = [] then []
  else begin
    let succeeded = ref [] in
    List.iter
      (fun id ->
        if not (is_broken tracker stage id) then begin
          let fail bug =
            record_bug tracker stage [ id ] bug;
            match on_bug with Some on_bug -> on_bug bug | None -> raise (Compiler_bug.Bug bug)
          in
          match
            fail_for_test stage [ id ];
            capture tracker stage ~should_note:(fun _ -> true) (compute id)
          with
          | captured -> succeeded := (id, captured) :: !succeeded
          | exception Compiler_bug.Bug bug -> fail bug
          | exception Interface.Properties.Recursion_limit _ ->
              fail
                {
                  stage = "Database";
                  message = "a stage after the checks reached a recursion limit";
                  doing = [];
                }
        end)
      ids;
    let succeeded = List.rev !succeeded in
    if succeeded = [] then []
    else begin
      let succeeded_ids = List.map fst succeeded in
      let rank = Kind.rank_stage stage in
      Store.unmark_stale_many tracker.store ~stage:rank ~ids:succeeded_ids;
      try
        List.iter (fun (id, captured) -> observe_computed stage [ id ] captured) succeeded;
        ignore
          (replace_edges tracker stage
             (List.map (fun (id, (captured : unit captured)) -> (id, captured.edges)) succeeded));
        replace_reported tracker stage
          (List.map (fun (id, captured) -> (id, captured.reported)) succeeded)
      with raised ->
        let backtrace = Printexc.get_raw_backtrace () in
        Store.mark_stale tracker.store ~stage:rank ~ids:succeeded_ids;
        Printexc.raise_with_backtrace raised backtrace
    end
  end

let remove_edges tracker stage id = ignore (replace_edges tracker stage [ (id, []) ])

type 'value outcome = Value of 'value | Failed | Blocked
type state = Has_value | Has_failed | Is_blocked

exception Reads_failed_fact

type 'value view = {
  table : string;
  stage : Kind.stage;
  targets : Kind.fact list;
  stored : Store.fact;
  width : int;
  id_column : string;
  is_keyed_by_path : bool;
  decode : Store.cell array -> 'value;
  guard : guard option;
  identity : 'value outcome Store.current Type.Id.t;
}

and guard = { guard_stage : Kind.stage; guard_table : string }

type 'value fact = {
  whole : 'value view;
  groups : (Kind.fact * int) list;
  encode : 'value -> Store.cell list;
}

type any_fact = Any : 'value fact -> any_fact

let make_stored ~table ~id_column ~fixed ~columns =
  Store.make_fact ~table ~id_column ~fixed ~columns:("state" :: columns)

let facts_of_stages : (Kind.stage, any_fact) Hashtbl.t = Hashtbl.create 32
let list_facts stage = List.rev (Hashtbl.find_all facts_of_stages stage)

let make_fact ~stage ~table ~id_column ~fixed ~groups ~encode ~decode =
  let columns = List.concat_map snd groups in
  let fact =
    {
      whole =
        {
          table;
          stage;
          targets = List.map fst groups;
          stored = make_stored ~table ~id_column ~fixed ~columns;
          width = List.length columns;
          id_column;
          is_keyed_by_path = id_column = "path";
          decode;
          guard = None;
          identity = Type.Id.make ();
        };
      groups = List.map (fun (target, columns) -> (target, List.length columns)) groups;
      encode;
    }
  in
  Hashtbl.add facts_of_stages stage (Any fact);
  fact

let make_view ~stage ~table ~id_column ~fixed ~target ~columns ~decode =
  {
    table;
    stage;
    targets = [ target ];
    stored = make_stored ~table ~id_column ~fixed ~columns;
    width = List.length columns;
    id_column;
    is_keyed_by_path = id_column = "path";
    decode;
    guard = None;
    identity = Type.Id.make ();
  }

let guard_view view ~stage ~table ~id_column ~targets =
  {
    view with
    targets;
    stored = Store.guard_fact view.stored ~table ~id_column;
    guard = Some { guard_stage = stage; guard_table = table };
    identity = Type.Id.make ();
  }

let marshal value = Store.Blob (Marshal.to_string value [])

let unmarshal : Store.cell -> 'value = function
  | Blob bytes -> Marshal.from_string bytes 0
  | Text _ | Integer _ | Null ->
      Compiler_bug.raise_bug ~stage:"Database" "a column that holds a marshaled value holds none"

let decode_state table : Store.cell -> state = function
  | Integer 0 -> Has_value
  | Integer 1 -> Has_failed
  | Integer 2 -> Is_blocked
  | Blob _ | Text _ | Integer _ | Null ->
      Compiler_bug.raise_bug ~stage:"Database" "a row of %s holds no state" table

let decode view (cells : Store.cell array) =
  match decode_state view.table cells.(0) with
  | Has_value -> Value (view.decode (Array.sub cells 1 view.width))
  | Has_failed -> Failed
  | Is_blocked -> Blocked

let encode fact : _ outcome -> Store.cell list = function
  | Value value -> Integer 0 :: fact.encode value
  | Failed -> Integer 1 :: List.init fact.whole.width (fun _ -> Store.Null)
  | Blocked -> Integer 2 :: List.init fact.whole.width (fun _ -> Store.Null)

let decode_row view (cells : Store.cell array) =
  List.iter
    (fun guard ->
      match cells.(Array.length cells - 1) with
      | Integer 0 -> ()
      | Integer _ -> raise Reads_failed_fact
      | Null ->
          Compiler_bug.raise_bug ~stage:"Database" "a row of %s is not computed" guard.guard_table
      | Blob _ | Text _ ->
          Compiler_bug.raise_bug ~stage:"Database" "a row of %s holds no state" guard.guard_table)
    (Option.to_list view.guard);
  decode view cells

let read_current tracker (view : _ view) (schema : Store.schema) ~id : _ Store.current =
  let stages =
    view.stage :: List.map (fun guard -> guard.guard_stage) (Option.to_list view.guard)
  in
  let find_in schema =
    Store.find_fact tracker.store schema view.stored ~id ~stages:(List.map Kind.rank_stage stages)
  in
  let row =
    match find_in schema with
    | Absent when view.is_keyed_by_path && schema <> Main -> find_in Main
    | row -> row
  in
  match row with
  | Current cells -> Current (decode_row view cells)
  | Absent -> Absent
  | Stale -> Stale

let find_current (type value) tracker recorder (view : value view) package ~id :
    value outcome Store.current =
  List.iter (fun target -> recorder.note Reads (Fact target) id "") view.targets;
  let schema = Store.locate_schema tracker.store package in
  match tracker.memo.reads with
  | None -> read_current tracker view schema ~id
  | Some reads -> (
      let key = (Type.Id.uid view.identity, schema, id) in
      match Hashtbl.find_opt reads key with
      | Some (Memoized (identity, current)) -> (
          match Type.Id.provably_equal identity view.identity with
          | Some Equal -> current
          | None -> Compiler_bug.raise_bug ~stage:"Database" "two views share a memoized read")
      | None ->
          let current = read_current tracker view schema ~id in
          Hashtbl.replace reads key (Memoized (view.identity, current));
          current)

let find tracker recorder view package ~id =
  match find_current tracker recorder view package ~id with
  | Current outcome -> Some outcome
  | Absent -> None
  | Stale -> (
      match
        List.find_map
          (fun stage -> Hashtbl.find_opt tracker.bugs (Kind.rank_stage stage, id))
          (view.stage :: List.map (fun guard -> guard.guard_stage) (Option.to_list view.guard))
      with
      | Some bug -> raise (Compiler_bug.Bug bug)
      | None ->
          Compiler_bug.raise_bug ~stage:"Database" "a row of %s is read while its unit is stale"
            view.table)

let find_settled tracker recorder view package ~id =
  match find_current tracker recorder view package ~id with
  | Current outcome -> Some outcome
  | Absent | Stale -> None

let read tracker recorder view package ~id =
  match find tracker recorder view package ~id with
  | Some outcome -> outcome
  | None -> Compiler_bug.raise_bug ~stage:"Database" "a row of %s is not computed" view.table

let require_value = function Value value -> value | Failed | Blocked -> raise Reads_failed_fact

let read_value tracker recorder view package ~id =
  require_value (read tracker recorder view package ~id)

let find_value tracker recorder view package ~id =
  Option.map require_value (find tracker recorder view package ~id)

let rec list_changed_groups groups before after =
  match groups with
  | [] -> []
  | (target, width) :: rest ->
      let is_equal = List.take width before = List.take width after in
      let changed = list_changed_groups rest (List.drop width before) (List.drop width after) in
      if is_equal then changed else target :: changed

let write_observed tracker fact ~id outcome =
  let stored = fact.whole.stored in
  let before = Store.find_stored_fact tracker.store stored ~id in
  let changed =
    match (before, Option.map (encode fact) outcome) with
    | None, None -> []
    | Some _, None ->
        Store.remove_fact tracker.store stored ~id;
        fact.whole.targets
    | before, Some cells ->
        let changed =
          match Option.map Array.to_list before with
          | Some (state_before :: before) when state_before = List.hd cells ->
              list_changed_groups fact.groups before (List.tl cells)
          | Some _ | None -> fact.whole.targets
        in
        if Option.map Array.to_list before <> Some cells then
          Store.replace_fact tracker.store stored ~id cells;
        changed
  in
  List.iter
    (fun target -> mark_readers tracker (Fact target) id "")
    (List.concat_map Kind.list_read_targets changed);
  if List.mem Kind.Needs_termination_verdict changed then mark_groups_stale tracker [ id ];
  !observer
    (if changed = [] then Unchanged { stage = fact.whole.stage; id }
     else Written { stage = fact.whole.stage; id; is_removal = Option.is_none outcome });
  ( Option.map (fun (cells : Store.cell array) -> decode_state fact.whole.table cells.(0)) before,
    changed <> [] )

let write tracker fact ~id outcome = fst (write_observed tracker fact ~id outcome)

let report_computed stage ids =
  advance_progress stage (List.length ids);
  !observer (Computed { stage; ids; reads = 0; distinct_reads = 0 })

let forget tracker stage id =
  List.iter (fun (Any fact) -> ignore (write tracker fact ~id None)) (list_facts stage);
  remove_edges tracker stage id;
  if Kind.may_report stage then
    ignore
      (Store.replace_diagnostics tracker.store ~stage:(Kind.rank_stage stage)
         [ { unit = id; diagnostics = [] } ]);
  ignore (Store.unmark_stale tracker.store ~stage:(Kind.rank_stage stage) ~id)

type description = {
  table : string;
  id_column : string;
  targets : Kind.fact list;
  read_targets : Kind.fact list;
}

let describe (Any fact) : description =
  {
    table = fact.whole.table;
    id_column = fact.whole.id_column;
    targets = fact.whole.targets;
    read_targets = List.concat_map Kind.list_read_targets fact.whole.targets;
  }
