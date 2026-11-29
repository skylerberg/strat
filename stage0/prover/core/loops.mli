val lower_while :
  State.t ->
  loop:Mir.loop ->
  condition:Mir.block ->
  body:Mir.block ->
  failed:Mir.statement list ->
  compared:Mir.compared option ->
  State.outcome

val lower_for :
  State.t ->
  loop:Mir.loop ->
  iteration:Mir.iteration ->
  part:Mir.local ->
  elements:Mir.elements option ->
  bindings:Mir.block ->
  body:Mir.block ->
  State.outcome
