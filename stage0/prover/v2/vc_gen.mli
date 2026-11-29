val generate :
  ?substitution:Types.substitution ->
  ?only_conditional:bool ->
  Theory.t ->
  Vc.block ->
  Obligation.t list
