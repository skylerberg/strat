val check_contract : State.state -> Core.t -> Types.capability_set

val check_body :
  State.state -> Interface.Environment.elaborated_interface -> Core.block -> Types.capability_set
