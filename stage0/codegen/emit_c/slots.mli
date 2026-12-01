val assign :
  local_type:(Lowered.local -> Lowered.ty) ->
  blocks:(Lowered.block * Lowered.statement list * Lowered.terminator option) list ->
  candidates:Lowered.local list ->
  (Lowered.local, Lowered.local) Hashtbl.t
