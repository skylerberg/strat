let () =
  match Sys.argv with
  | [| _; "__serve"; key |] ->
      Workspace.serve ~key ~handle:(fun ~report_progress:_ () -> Sys.getcwd ())
  | [| _; key |] -> (
      match (Workspace.call ~key ~report_progress:ignore () : (string, string) result) with
      | Ok directory -> print_endline directory
      | Error message ->
          prerr_endline message;
          exit 1)
  | _ ->
      prerr_endline "usage: served_directory KEY";
      exit 2
