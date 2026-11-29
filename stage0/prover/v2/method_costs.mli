val make_callback_cost :
  Theory.t -> ?bound:Logic.symbol list -> Language.Metric.t -> Types.ty -> Logic.term -> Logic.term

val make_method_cost :
  Theory.t ->
  Language.Metric.t ->
  Path.t ->
  trait_arguments:Types.argument list ->
  Types.ty ->
  Logic.term

val compute_method_cost : Theory.t -> Language.Metric.t -> Callee.t -> Logic.term
val has_method_cost : Env.t -> Callee.definition -> bool
