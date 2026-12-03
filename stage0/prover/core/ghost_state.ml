let check_calls_earlier (symbolic_state : State.symbolic_state) index ghost_function =
  List.iter
    (fun callee ->
      if callee >= index then
        Facts.raise_bug
          "`%s`: ghost function %d calls ghost function %d, which is not declared before it"
          (Names.show_key symbolic_state.source.key)
          index callee)
    (Mir.list_ghost_calls ghost_function)

let read_with_arguments (symbolic_state : State.symbolic_state) (formula : Mir.formula) arguments =
  if List.length formula.parameters <> List.length arguments then
    Facts.raise_bug "`%s`: a ghost function's formula takes %d parameters, and the call gives %d"
      (Names.show_key symbolic_state.source.key)
      (List.length formula.parameters) (List.length arguments);
  State.run_as_specification symbolic_state (fun specification ->
      symbolic_state.environment.read_formula specification formula ~arguments)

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

let define (symbolic_state : State.symbolic_state) symbol ~sorts ~result_sort ~substitution
    (body : Mir.formula) =
  let parameters = make_parameters symbolic_state sorts in
  let inputs = List.map (fun (parameter, _) -> Logic.Symbol parameter) parameters in
  let mark = Query.mark symbolic_state.query in
  let defined, facts =
    Facts.run_in_axiom_scope symbolic_state (List.map fst parameters) (fun inside ->
        let written_in =
          State.with_substitution inside
            (Types.combine_substitutions
               (Types.substitute_substitution inside.substitution substitution)
               inside.substitution)
        in
        snd (read_with_arguments written_in body inputs))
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

let bind_ghosts (symbolic_state : State.symbolic_state) (code : Mir.t) =
  let bound = ref symbolic_state in
  Array.iteri
    (fun ghost (declaration : Mir.ghost_declaration) ->
      let ghost_type = Encoding.substitute_type !bound declaration.ghost_type in
      let after, initial =
        match declaration.initial with
        | Some initial -> Validity.read_specification !bound initial
        | None -> (!bound, Encoding.arrive !bound "ghost" ghost_type)
      in
      bound := State.bind after (Ghost ghost) ghost_type initial)
    code.ghosts;
  !bound

let enter ~obliges_witnesses (symbolic_state : State.symbolic_state) (code : Mir.t) =
  let symbols =
    Array.map
      (fun _ -> Query.make_fresh_name symbolic_state.query "ghost_function")
      code.ghost_functions
  in
  let inside = State.with_ghost_functions symbolic_state symbols in
  Array.iteri
    (fun index (ghost_function : Mir.ghost_function) ->
      check_calls_earlier inside index ghost_function;
      let symbol = symbols.(index) in
      let types = List.map (Encoding.substitute_type inside) ghost_function.parameter_types in
      let sorts = List.map Encoding.sort_of types
      and result_sort =
        Encoding.sort_of (Encoding.substitute_type inside ghost_function.result_type)
      in
      match ghost_function.definition with
      | Defined body ->
          define inside symbol ~sorts ~result_sort ~substitution:ghost_function.substitution body
      | Abstract { ensures; witness; reason } ->
          if obliges_witnesses then oblige_witness inside ~types ~ensures ~witness ~reason;
          assume_ensures inside symbol ~types ~sorts ~result_sort ~ensures)
    code.ghost_functions;
  bind_ghosts inside code
