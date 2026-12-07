type count = { completed : int; total : int }
type amount = Counted of count | Items of int | Uncounted
type stage = { activity : string; mutable amount : amount; started : int }

type t = {
  print_out : string -> unit;
  print_err : string -> unit;
  is_terminal : bool;
  is_colored : bool;
  columns : int option;
  mutable json : bool;
  mutable is_timed : bool;
  mutable status : string;
  mutable stage : stage option;
  mutable is_table_open : bool;
  mutable section : string option;
}

let create ~print_out ~print_err ~is_terminal ~is_colored ~columns =
  {
    print_out;
    print_err;
    is_terminal;
    is_colored;
    columns;
    json = false;
    is_timed = false;
    status = "";
    stage = None;
    is_table_open = false;
    section = None;
  }

let forbids_color () =
  match Sys.getenv_opt "NO_COLOR" with Some value -> value <> "" | None -> false

let make_output () =
  let is_terminal = Unix.isatty Unix.stderr && Sys.getenv_opt "TERM" <> Some "dumb" in
  create ~print_out:print_string
    ~print_err:(fun text ->
      flush stdout;
      prerr_string text;
      flush stderr)
    ~is_terminal
    ~is_colored:(is_terminal && not (forbids_color ()))
    ~columns:(Option.bind (Sys.getenv_opt "COLUMNS") int_of_string_opt)

let current = ref (make_output ())

let with_ output work =
  let previous = !current in
  current := output;
  Fun.protect ~finally:(fun () -> current := previous) work

let read_microseconds () = int_of_float (Unix.gettimeofday () *. 1e6)

let show_duration microseconds =
  if microseconds >= 1_000_000 then
    Printf.sprintf "%d.%02ds" (microseconds / 1_000_000) (microseconds / 10_000 mod 100)
  else if microseconds >= 1_000 then Printf.sprintf "%dms" (microseconds / 1_000)
  else Printf.sprintf "%dµs" microseconds

let erase_line = "\r\027[K"
let reset_color = "\027[0m"

let measure_width output =
  match output.columns with Some columns when columns > 10 -> columns - 1 | _ -> 79

let find_escape_end text index =
  let rec find position =
    if position >= String.length text then position
    else match text.[position] with '@' .. '~' -> position + 1 | _ -> find (position + 1)
  in
  if index + 1 < String.length text && text.[index + 1] = '[' then find (index + 2) else index + 1

let cut text limit =
  let rec cut_at index count =
    if index >= String.length text then text
    else if text.[index] = '\027' then cut_at (find_escape_end text index) count
    else if Char.code text.[index] land 0xC0 = 0x80 then cut_at (index + 1) count
    else if count = limit then String.sub text 0 index
    else cut_at (index + 1) (count + 1)
  in
  cut_at 0 0

let measure_text text =
  let rec count_from index count =
    if index >= String.length text then count
    else if text.[index] = '\027' then count_from (find_escape_end text index) count
    else if Char.code text.[index] land 0xC0 = 0x80 then count_from (index + 1) count
    else count_from (index + 1) (count + 1)
  in
  count_from 0 0

let pad_right text width = text ^ String.make (max 0 (width - measure_text text)) ' '
let pad_left text width = String.make (max 0 (width - measure_text text)) ' ' ^ text
let step_width = 43
let items_width = 11
let time_width = 8

let make_rule ~left ~middle ~right =
  let draw_column width = String.concat "" (List.init (width + 2) (fun _ -> "─")) in
  left ^ String.concat middle (List.map draw_column [ step_width; items_width; time_width ]) ^ right

let top_rule = make_rule ~left:"┌" ~middle:"┬" ~right:"┐"
let header_rule = make_rule ~left:"├" ~middle:"┼" ~right:"┤"
let bottom_rule = make_rule ~left:"└" ~middle:"┴" ~right:"┘"

let make_row ~step ~items ~time =
  Printf.sprintf "│ %s │ %s │ %s │"
    (pad_right (cut step step_width) step_width)
    (pad_left items items_width) (pad_left time time_width)

let header_row = make_row ~step:"step" ~items:"items" ~time:"time"

let paint_duration_text ~is_colored microseconds text =
  let color =
    if not is_colored then None
    else if microseconds > 10_000_000 then Some "\027[0;31m"
    else if microseconds > 1_000_000 then Some "\027[0;33m"
    else None
  in
  match color with Some start -> start ^ text ^ reset_color | None -> text

let paint_duration ~is_colored microseconds =
  paint_duration_text ~is_colored microseconds (show_duration microseconds)

let shows_status output = output.is_terminal && not output.json

let draw_status output text =
  output.status <- text;
  output.print_err (erase_line ^ text)

let show_status text =
  let output = !current in
  let shown = cut text (measure_width output) in
  let shown =
    if String.length shown < String.length text && String.contains shown '\027' then
      shown ^ reset_color
    else shown
  in
  if shows_status output && shown <> output.status then draw_status output shown

let clear_status () =
  let output = !current in
  if output.status <> "" then draw_status output ""

let is_tabled output = shows_status output && output.is_timed

let describe_stage stage =
  match stage.amount with
  | Counted { completed; total } -> Printf.sprintf "%s %d/%d" stage.activity completed total
  | Items items -> Printf.sprintf "%s %d" stage.activity items
  | Uncounted -> stage.activity

let describe_items ~is_running = function
  | Counted { completed; total } when is_running || completed <> total ->
      Printf.sprintf "%d/%d" completed total
  | Counted { total; _ } -> string_of_int total
  | Items items -> string_of_int items
  | Uncounted -> ""

let make_stage_row output stage ~is_running =
  make_row ~step:stage.activity
    ~items:(describe_items ~is_running stage.amount)
    ~time:
      (let elapsed = read_microseconds () - stage.started in
       paint_duration_text ~is_colored:output.is_colored elapsed
         (pad_left (show_duration elapsed) time_width))

let open_table output =
  if is_tabled output && not output.is_table_open then begin
    output.is_table_open <- true;
    output.print_err
      (String.concat "" (List.map (fun line -> line ^ "\n") [ top_rule; header_row; header_rule ]))
  end

let end_stage () =
  let output = !current in
  clear_status ();
  Option.iter
    (fun stage ->
      output.stage <- None;
      if is_tabled output then
        output.print_err (make_stage_row output stage ~is_running:false ^ "\n"))
    output.stage

let end_table () =
  end_stage ();
  let output = !current in
  if output.is_table_open then begin
    output.is_table_open <- false;
    output.print_err (bottom_rule ^ "\n")
  end

let begin_section section =
  let output = !current in
  if section <> output.section then begin
    end_table ();
    output.section <- section;
    match section with
    | Some title when is_tabled output -> output.print_err (title ^ "\n")
    | Some _ | None -> ()
  end

let begin_stage activity =
  let output = !current in
  match output.stage with
  | Some stage when String.equal stage.activity activity -> stage
  | Some _ | None ->
      end_stage ();
      open_table output;
      let stage = { activity; amount = Uncounted; started = read_microseconds () } in
      output.stage <- Some stage;
      stage

let show_stage ?(details = []) stage =
  let output = !current in
  let shown =
    if is_tabled output then make_stage_row output stage ~is_running:true else describe_stage stage
  in
  show_status (String.concat " · " (shown :: details))

let show_activity ?items activity =
  let stage = begin_stage activity in
  stage.amount <- (match items with Some items -> Items items | None -> Uncounted);
  show_stage stage

let show_progress ?details activity ~completed ~total =
  let stage = begin_stage activity in
  stage.amount <- Counted { completed; total };
  show_stage ?details stage

let print text =
  end_table ();
  !current.print_out text

let print_line text = print (text ^ "\n")
let printf format = Printf.ksprintf print format

let eprint text =
  end_table ();
  !current.print_err text

let eprint_line text = eprint (text ^ "\n")
let eprintf format = Printf.ksprintf eprint format
let is_terminal () = !current.is_terminal
let is_colored () = !current.is_colored
let columns () = !current.columns
let json () = !current.json
let set_json json = !current.json <- json
let set_timed is_timed = !current.is_timed <- is_timed

let show_list = function
  | [] -> ""
  | [ only ] -> only
  | [ first; second ] -> first ^ " and " ^ second
  | several -> (
      match List.rev several with
      | last :: rest -> String.concat ", " (List.rev rest) ^ ", and " ^ last
      | [] -> "")

module For_testing = struct
  let cut = cut
  let step_width = step_width
  let paint_duration = paint_duration
end
