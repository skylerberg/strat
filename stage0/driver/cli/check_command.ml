let run ~skip_proofs =
  let snapshot, packages = Command_packages.load_current () in
  let database = Workspace.open_database snapshot in
  let report = Report.gather ~proofs:(not skip_proofs) database snapshot packages in
  if Output.json () then Json.print (Report.make_document report []) else Report.print report;
  if Report.has_errors report then 1 else 0
