val potential_of : Context.t -> Types.ty -> Term.t -> Model.charge
val holds_potential : Context.t -> Types.ty -> bool

val evaluate_clause :
  Context.t ->
  path:Path.t ->
  substitution:Types.substitution ->
  Mir.formula ->
  self:Term.t ->
  Model.charge option
