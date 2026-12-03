type lookups = {
  interface : Interface.Lookups.t;
  mir : Mir.lookups;
  list_recursion_group : Path.t -> Path.t list;
  list_callees : Path.t -> Path.t list;
}

type clause_function = { function_ : int; extras : Written.extra list }

type t = {
  lookups : lookups;
  definition : Path.t;
  ghosts : Ghosts.t;
  bounds : Interface.Impls.bounds;
  cycle : Path.t list;
  origin : Source.origin;
  mutable atoms : (Model.atom * int) list;
  mutable clause_functions : ((Path.t * Mir.formula * Types.substitution) * clause_function) list;
  mutable potential_functions : (Types.ty * (Model.monomial * int) list) list;
  mutable entry : Mir.statement list;
}

val create : lookups -> definition:Path.t -> ghosts:Ghosts.t -> origin:Source.origin -> t
val find_atom : t -> Model.atom -> int
val is_in_cycle : t -> Path.t -> bool
val decide : t -> assuming:Types.condition -> Types.condition -> bool

val define_clause_function :
  t -> path:Path.t -> substitution:Types.substitution -> Mir.formula -> clause_function
