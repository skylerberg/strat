let run ~skip_proofs ~shows_holes =
  let snapshot, packages = Command_packages.load_current () in
  let database = Workspace.open_database snapshot in
  let report = Report.gather ~proofs:(not skip_proofs) database snapshot packages in
  if Output.json () then Json.print (Report.make_document ~shows_holes report [])
  else Report.print ~shows_holes report;
  if Report.has_errors report then 1 else 0
