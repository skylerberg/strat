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
}

let create lookups ~definition ~ghosts ~origin =
  {
    lookups;
    definition;
    ghosts;
    bounds =
      Interface.Impls.list_definition_bounds lookups.interface ~current:definition ~condition:[];
    cycle = lookups.list_recursion_group definition;
    origin;
    atoms = [];
    clause_functions = [];
    potential_functions = [];
    entry = [];
  }

let add_entry context statement = context.entry <- context.entry @ [ statement ]

let find_atom context atom =
  match List.find_opt (fun (known, _) -> Model.equal_atoms known atom) context.atoms with
  | Some (_, ghost) -> ghost
  | None ->
      let ghost = Ghosts.declare_counter context.ghosts ~origin:context.origin in
      let floor = Term.integer (Model.atom_floor atom) in
      add_entry context
        (Ghosts.choose ~origin:context.origin ghost
           ~condition:(Term.Compare (Greater_equal, Term.counter ghost, floor))
           ~witness:floor ~check:Assertion);
      context.atoms <- context.atoms @ [ (atom, ghost) ];
      ghost

let is_in_cycle context path = List.exists (Path.equal path) context.cycle

let has_readable_fields context path =
  Option.is_none
    (Interface.Definition.find_hidden_field_boundary context.lookups.interface
       ~from:(Path.locate_module context.definition)
       path)

let decide context ~assuming condition =
  match condition with
  | [] -> true
  | _ -> (
      let list_bounds =
        Interface.Impls.add_condition_bounds context.lookups.interface context.bounds assuming
      in
      match Interface.Impls.decide_condition context.lookups.interface ~list_bounds condition with
      | Some [] -> true
      | Some _ | None -> false)

let define_clause_function context ~path ~substitution (formula : Mir.formula) =
  match
    List.find_opt
      (fun ((known_path, known_formula, known_substitution), _) ->
        Path.equal known_path path && known_formula == formula && known_substitution = substitution)
      context.clause_functions
  with
  | Some (_, defined) -> defined
  | None ->
      let parameterized = Written.parameterize formula in
      let parameter_types =
        List.map
          (fun local -> parameterized.formula.locals.(local).Mir.type_)
          parameterized.formula.parameters
      in
      let function_ =
        Ghosts.define context.ghosts
          ~parameter_types:(List.map (Types.substitute substitution) parameter_types)
          ~result_type:(Types.substitute substitution formula.type_)
          ~substitution (Defined parameterized.formula)
      in
      let defined : Written.clause_function =
        {
          function_;
          read_parameters = parameterized.read_parameters;
          extras = parameterized.extras;
        }
      in
      context.clause_functions <-
        context.clause_functions @ [ ((path, formula, substitution), defined) ];
      defined
