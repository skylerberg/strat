val measure : Context.t -> Types.ty -> (Model.monomial * int) list
val potential_of : Context.t -> Types.ty -> Term.t -> Model.charge
val holds_potential : Context.t -> Types.ty -> bool
