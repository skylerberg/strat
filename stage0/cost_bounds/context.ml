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
    literal_scale = Z.one;
    function_scales = [];
    scale = None;
    chosen_charges = [];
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

let choose_charge context limit =
  let ghost = Ghosts.declare_counter context.ghosts ~origin:context.origin in
  context.chosen_charges <- (ghost, limit) :: context.chosen_charges;
  ghost

let list_choices context ~origin ghosts =
  List.filter_map
    (fun ghost ->
      Option.map
        (fun limit ->
          let chosen = Term.counter ghost in
          Ghosts.choose ~origin ghost
            ~condition:
              (Term.Connective
                 ( And,
                   Term.Compare (Greater_equal, chosen, Term.zero),
                   Term.Compare (Less_equal, chosen, Term.at_least_zero limit) ))
            ~witness:Term.zero ~check:Assertion)
        (List.assoc_opt ghost context.chosen_charges))
    ghosts

let is_in_cycle context path = List.exists (Path.equal path) context.cycle

let scale_of_integers integers =
  List.fold_left
    (fun scale value ->
      let magnitude = Z.abs value in
      if Z.geq magnitude (Z.of_int 2) then Z.mul scale (Z.succ magnitude) else scale)
    Z.one integers

let note_code_literals context code =
  context.literal_scale <-
    Z.mul context.literal_scale (scale_of_integers (Written.list_code_integers code))

let note_literals context term =
  let called =
    List.filter_map
      (fun function_ -> List.assoc_opt function_ context.function_scales)
      (Term.list_calls term)
  in
  context.literal_scale <-
    List.fold_left Z.mul
      (Z.mul context.literal_scale (scale_of_integers (Term.list_integers term)))
      called

let find_scale context =
  match context.scale with
  | Some ghost -> ghost
  | None ->
      let ghost = Ghosts.declare_counter context.ghosts ~origin:context.origin in
      context.scale <- Some ghost;
      ghost

let list_scale_entry context =
  match context.scale with
  | Some ghost ->
      [ Ghosts.assign ~origin:context.origin ghost (Term.Integer context.literal_scale) ]
  | None -> []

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
      context.function_scales <-
        (function_, scale_of_integers (Written.list_integers formula)) :: context.function_scales;
      defined
