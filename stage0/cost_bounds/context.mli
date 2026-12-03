type lookups = {
  interface : Interface.Lookups.t;
  mir : Mir.lookups;
  list_recursion_group : Path.t -> Path.t list;
  list_callees : Path.t -> Path.t list;
}

type t = {
  lookups : lookups;
  definition : Path.t;
  ghosts : Ghosts.t;
  bounds : Interface.Impls.bounds;
  cycle : Path.t list;
  origin : Source.origin;
  mutable atoms : (Model.atom * int) list;
  mutable clause_functions :
    ((Path.t * Mir.formula * Types.substitution) * Written.clause_function) list;
  mutable potential_functions : (Types.ty * (Model.monomial * int) list) list;
  mutable entry : Mir.statement list;
  mutable literal_scale : Z.t;
  mutable function_scales : (int * Z.t) list;
  mutable scale : int option;
  mutable chosen_charges : (int * Term.t) list;
}

val create : lookups -> definition:Path.t -> ghosts:Ghosts.t -> origin:Source.origin -> t
val find_atom : t -> Model.atom -> int
val choose_charge : t -> Term.t -> int
val list_choices : t -> origin:Source.origin -> int list -> Mir.statement list
val is_in_cycle : t -> Path.t -> bool
val note_literals : t -> Term.t -> unit
val note_code_literals : t -> Mir.t -> unit
val find_scale : t -> int
val list_scale_entry : t -> Mir.statement list
val has_readable_fields : t -> Path.t -> bool
val decide : t -> assuming:Types.condition -> Types.condition -> bool

val define_clause_function :
  t -> path:Path.t -> substitution:Types.substitution -> Mir.formula -> Written.clause_function
