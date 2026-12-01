type exit = { exited : State.symbolic_state; exit_locals : Locals.local list }

type branch = {
  read : State.symbolic_state -> State.symbolic_state option * exit list;
  read_end : State.symbolic_state -> State.symbolic_state option;
  list_changed_parts : State.symbolic_state -> State.changed_part list;
}

val read :
  State.symbolic_state ->
  Source.origin ->
  concurrent:bool ->
  branch list ->
  State.symbolic_state option
