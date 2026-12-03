val substitute_target : Types.substitution -> Mir.operand Mir.target -> Mir.operand Mir.target
val of_named : Context.t -> Callees.named -> Language.Metric.t -> Model.charge option

val of_term :
  Context.t ->
  Language.Metric.t ->
  Mir.operand Mir.target ->
  substitution:Types.substitution ->
  provided:(Path.t -> string -> Callees.named option) ->
  function_value:(Mir.operand -> Model.charge option) ->
  Model.charge option
