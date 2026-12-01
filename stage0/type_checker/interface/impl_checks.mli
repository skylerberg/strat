val signatures_agree :
  normalize:(Types.ty -> Types.ty) -> Types.signature -> Types.signature -> bool

val has_default : Types.signature -> bool

val check_impl :
  Checking.state ->
  Syntax.impl_member Syntax.node list ->
  Types.impl_interface ->
  Syntax.path_type ->
  unit

val check_impl_method :
  Checking.state -> Syntax.name -> Types.signature -> Types.impl_interface -> unit
