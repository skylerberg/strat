val axioms_for_sequence :
  Env.t -> make_validity:(Types.ty -> Logic.term -> Logic.term) -> Types.ty -> Logic.term list

val axioms_for_model : Env.t -> Types.ty -> Types.ty option * Logic.term list
val make_extensionality : Symbols.t -> Types.ty -> Logic.term -> Logic.term -> Logic.term

val find_model_symbol :
  Env.t ->
  Types.ty ->
  model:Types.ty ->
  (Logic.symbol * Logic.sort * Logic.sort * (Types.ty * Logic.term) option) option
