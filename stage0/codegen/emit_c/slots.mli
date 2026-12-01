(** The C declaration each local of one C function shares. Locals of the same type whose live
    intervals, in the order the blocks are written, do not overlap share one declaration, so a
    function's frame holds only what is live at once. A local is live while it, or any pointer that
    may point into it, can still be read. *)

val assign :
  local_type:(Lowered.local -> Lowered.ty) ->
  blocks:(Lowered.block * Lowered.statement list * Lowered.terminator option) list ->
  candidates:Lowered.local list ->
  (Lowered.local, Lowered.local) Hashtbl.t
(** [assign ~local_type ~blocks ~candidates] maps each candidate that the blocks use to the local
    whose declaration it shares, which is itself when it shares none. [blocks] are the function's
    reached blocks in the order they are written, each with its statements in order. *)
