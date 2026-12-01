type count = { completed : int; total : int }
type stage = { activity : string; mutable count : count option; started : int }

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

let measure_width output =
  match output.columns with Some columns when columns > 10 -> columns - 1 | _ -> 79

let cut text limit =
  let rec cut_at index count =
    if index >= String.length text then text
    else if Char.code text.[index] land 0xC0 = 0x80 then cut_at (index + 1) count
    else if count = limit then String.sub text 0 index
    else cut_at (index + 1) (count + 1)
  in
  cut_at 0 0

let shows_status output = output.is_terminal && not output.json

let draw_status output text =
  output.status <- text;
  output.print_err (erase_line ^ text)

let show_status text =
  let output = !current in
  let text = cut text (measure_width output) in
  if shows_status output && text <> output.status then draw_status output text

let clear_status () =
  let output = !current in
  if output.status <> "" then draw_status output ""

let describe_stage stage =
  match stage.count with
  | Some { completed; total } -> Printf.sprintf "%s %d/%d" stage.activity completed total
  | None -> stage.activity

let end_stage () =
  let output = !current in
  clear_status ();
  Option.iter
    (fun stage ->
      output.stage <- None;
      if shows_status output && output.is_timed then
        output.print_err
          (Printf.sprintf "%s in %s\n" (describe_stage stage)
             (show_duration (read_microseconds () - stage.started))))
    output.stage

let begin_stage activity =
  let output = !current in
  match output.stage with
  | Some stage when String.equal stage.activity activity -> stage
  | Some _ | None ->
      end_stage ();
      let stage = { activity; count = None; started = read_microseconds () } in
      output.stage <- Some stage;
      stage

let show_stage ?(details = []) stage =
  show_status (String.concat " · " (describe_stage stage :: details))

let show_activity activity = show_stage (begin_stage activity)

let show_progress ?details activity ~completed ~total =
  let stage = begin_stage activity in
  stage.count <- Some { completed; total };
  show_stage ?details stage

let print text =
  end_stage ();
  !current.print_out text

let print_line text = print (text ^ "\n")
let printf format = Printf.ksprintf print format

let eprint text =
  end_stage ();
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
end
