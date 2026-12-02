let order_callees_first (ghost_functions : Mir.ghost_function array) =
  let visited = Array.make (Array.length ghost_functions) `Unvisited and ordered = ref [] in
  let rec visit index =
    match visited.(index) with
    | `Ordered -> ()
    | `Visiting -> Facts.raise_bug "a ghost function calls itself"
    | `Unvisited ->
        visited.(index) <- `Visiting;
        List.iter visit (Mir.list_ghost_calls ghost_functions.(index));
        visited.(index) <- `Ordered;
        ordered := index :: !ordered
  in
  Array.iteri (fun index _ -> visit index) ghost_functions;
  List.rev !ordered

let read_with_arguments (symbolic_state : State.symbolic_state) (formula : Mir.formula) arguments =
  let positioned =
    List.map
      (fun parameter ->
        match formula.locals.(parameter).kind with
        | Ghost_parameter position -> List.nth arguments position
        | Source _ | Temporary | Lent _ | Ghost _ ->
            Facts.raise_bug "a ghost function's formula takes a local that is no parameter of it")
      formula.parameters
  in
  State.run_as_specification symbolic_state (fun specification ->
      symbolic_state.environment.read_formula specification formula ~arguments:positioned)

let read_each_ensured (symbolic_state : State.symbolic_state) ensures arguments ~result =
  let inside = State.with_result symbolic_state (Some result) in
  List.map (fun ensured -> (ensured, snd (read_with_arguments inside ensured arguments))) ensures

let read_ensures symbolic_state ensures arguments ~result =
  Logic.conjunction (List.map snd (read_each_ensured symbolic_state ensures arguments ~result))

let reject_fresh_values (symbolic_state : State.symbolic_state) mark (formula : Mir.formula) term =
  if Query.mentions_fresh_since symbolic_state.query mark term then
    Facts.raise_unsupported (Facts.locate symbolic_state formula.origin) Ghost_function_definition

let make_parameters (symbolic_state : State.symbolic_state) sorts =
  List.map (fun sort -> (Query.make_fresh_name symbolic_state.query "ghost_parameter", sort)) sorts

let define (symbolic_state : State.symbolic_state) symbol ~sorts ~result_sort (body : Mir.formula) =
  let parameters = make_parameters symbolic_state sorts in
  let inputs = List.map (fun (parameter, _) -> Logic.Symbol parameter) parameters in
  let mark = Query.mark symbolic_state.query in
  let defined, facts =
    Facts.run_in_axiom_scope symbolic_state (List.map fst parameters) (fun inside ->
        snd (read_with_arguments inside body inputs))
  in
  reject_fresh_values symbolic_state mark body defined;
  match facts with
  | [] ->
      Query.declare symbolic_state.query
        (Logic.Definition { symbol; parameters; result = result_sort; body = defined })
  | facts ->
      let applied = Logic.Apply (symbol, inputs) in
      Query.declare symbolic_state.query (Logic.Function (symbol, sorts, result_sort));
      Query.add_theorem symbolic_state.query ~because:Lemma
        (Logic.forall ~trigger:[ applied ]
           (parameters, Logic.( ==> ) (Logic.conjunction facts) (Logic.equal applied defined)))

let oblige_witness (symbolic_state : State.symbolic_state) ~types ~ensures ~(witness : Mir.formula)
    ~reason =
  let arguments =
    List.map
      (fun ty ->
        let argument = Encoding.arrive symbolic_state "witnessed" ty in
        Validity.assume_valid symbolic_state ty argument;
        argument)
      types
  in
  let after, witnessed = read_with_arguments symbolic_state witness arguments in
  Obligations.oblige_ghost_check symbolic_state reason ~moment:None
    ~written:
      ( witness.origin,
        Assertion_may_fail { clause = Facts.quote symbolic_state.source witness.origin } )
    (read_ensures after ensures arguments ~result:witnessed)

let assume_ensures (symbolic_state : State.symbolic_state) symbol ~types ~sorts ~result_sort
    ~ensures =
  let parameters = make_parameters symbolic_state sorts in
  let inputs = List.map (fun (parameter, _) -> Logic.Symbol parameter) parameters in
  let applied = Logic.Apply (symbol, inputs) in
  Query.declare symbolic_state.query (Logic.Function (symbol, sorts, result_sort));
  let mark = Query.mark symbolic_state.query in
  let (are_valid, ensured), facts =
    Facts.run_in_axiom_scope symbolic_state (List.map fst parameters) (fun inside ->
        ( Logic.conjunction
            (List.map2
               (fun ty input ->
                 Validity.make_validity inside ~assuming:true ~includes_ranges:true ty input)
               types inputs),
          read_each_ensured inside ensures inputs ~result:applied ))
  in
  List.iter (fun (formula, term) -> reject_fresh_values symbolic_state mark formula term) ensured;
  Query.add_theorem symbolic_state.query ~because:Lemma
    (Logic.forall ~trigger:[ applied ]
       ( parameters,
         Logic.( ==> )
           (Logic.conjunction (are_valid :: facts))
           (Logic.conjunction (List.map snd ensured)) ))

let enter ~obliges_witnesses (symbolic_state : State.symbolic_state) (code : Mir.t) =
  let symbols =
    Array.map
      (fun _ -> Query.make_fresh_name symbolic_state.query "ghost_function")
      code.ghost_functions
  in
  let inside = State.with_ghost_functions symbolic_state symbols in
  List.iter
    (fun index ->
      let ghost_function = code.ghost_functions.(index) and symbol = symbols.(index) in
      let types = List.map (Encoding.substitute_type inside) ghost_function.parameter_types in
      let sorts = List.map Encoding.sort_of types
      and result_sort =
        Encoding.sort_of (Encoding.substitute_type inside ghost_function.result_type)
      in
      match ghost_function.definition with
      | Defined body -> define inside symbol ~sorts ~result_sort body
      | Abstract { ensures; witness; reason } ->
          if obliges_witnesses then oblige_witness inside ~types ~ensures ~witness ~reason;
          assume_ensures inside symbol ~types ~sorts ~result_sort ~ensures)
    (order_callees_first code.ghost_functions);
  inside
