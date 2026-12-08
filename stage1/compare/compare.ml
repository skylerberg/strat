let read_file path = In_channel.with_open_bin path In_channel.input_all

let measure_best_time ~rounds run =
  let best = ref infinity in
  for _ = 1 to rounds do
    let start = Unix.gettimeofday () in
    run ();
    best := Float.min !best (Unix.gettimeofday () -. start)
  done;
  Int64.of_float (!best *. 1e9)

let time_file ~rounds path =
  let text = read_file path in
  let lexing =
    measure_best_time ~rounds (fun () -> ignore (Lexer.lex (Source.create ~path text)))
  in
  let tokens, lexer_diagnostics = Lexer.lex (Source.create ~path text) in
  let parsing =
    measure_best_time ~rounds (fun () -> ignore (Parser.parse tokens ~lexer_diagnostics))
  in
  Printf.printf "%Ld %Ld %d %s\n" lexing parsing (String.length text) path;
  (lexing, parsing)

let () =
  match Array.to_list Sys.argv with
  | _ :: "time" :: rounds :: paths ->
      let rounds = int_of_string rounds in
      let lexing, parsing =
        List.fold_left
          (fun (lexing, parsing) path ->
            let file_lexing, file_parsing = time_file ~rounds path in
            (Int64.add lexing file_lexing, Int64.add parsing file_parsing))
          (0L, 0L) paths
      in
      Printf.printf "%Ld %Ld total\n" lexing parsing
  | _ ->
      prerr_endline "compare time ROUNDS FILE...";
      exit 2
