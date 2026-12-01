type t = {
  print_out : string -> unit;
  print_err : string -> unit;
  is_terminal : bool;
  is_colored : bool;
  columns : int option;
  mutable json : bool;
  mutable status : string;
}

let create ~print_out ~print_err ~is_terminal ~is_colored ~columns =
  { print_out; print_err; is_terminal; is_colored; columns; json = false; status = "" }

let forbids_color () =
  match Sys.getenv_opt "NO_COLOR" with Some value -> value <> "" | None -> false

let make_output () =
  let is_terminal = Unix.isatty Unix.stderr && Sys.getenv_opt "TERM" <> Some "dumb" in
  create ~print_out:print_string
    ~print_err:(fun text ->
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

let draw_status output text =
  output.status <- text;
  output.print_err (erase_line ^ text)

let show_status text =
  let output = !current in
  let text = cut text (measure_width output) in
  if output.is_terminal && (not output.json) && text <> output.status then draw_status output text

let show_progress activity ~completed ~total =
  show_status (Printf.sprintf "%s %d/%d" activity completed total)

let clear_status () =
  let output = !current in
  if output.status <> "" then draw_status output ""

let print text =
  clear_status ();
  !current.print_out text

let print_line text = print (text ^ "\n")
let printf format = Printf.ksprintf print format

let eprint text =
  clear_status ();
  !current.print_err text

let eprint_line text = eprint (text ^ "\n")
let eprintf format = Printf.ksprintf eprint format
let is_terminal () = !current.is_terminal
let is_colored () = !current.is_colored
let columns () = !current.columns
let json () = !current.json
let set_json json = !current.json <- json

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
