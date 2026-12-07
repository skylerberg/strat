type body_parts = { tree : Prover_tree.body_part; graph : Mir.body_part }

type contract_parts = {
  contract : Prover_tree.contract_part;
  default_graphs : Mir.code Mir.default list;
}

let list_evaluated_asserts (code : Prover_tree.t) =
  let evaluated = ref [] in
  Prover_tree.iter_code
    (fun (statement : Prover_tree.statement) ->
      match statement.kind with
      | Basic (Evaluated_assert asserted) ->
          evaluated := (Source.locate_origin statement.origin, asserted) :: !evaluated
      | _ -> ())
    code;
  List.rev !evaluated

let make_graph_code ~is_specification (tree : Prover_tree.t) : Mir.code =
  {
    graph = (if is_specification then None else Some (Expansion.expand tree));
    evaluated_asserts =
      List.map
        (fun (node, asserted) -> (node, Expansion.expand_nested asserted))
        (list_evaluated_asserts tree);
  }

let make_body_part ?interface (form : Core.t) : body_parts =
  match form.definition with
  | Constant (Some value) ->
      let tree = Builder.of_expression value in
      {
        tree = Initializer tree;
        graph = Initializer (make_graph_code ~is_specification:false tree);
      }
  | definition -> (
      let is_specification =
        Option.fold ~none:false ~some:Interface.Definition.is_specification interface
      in
      match Builder.of_definition ~is_specification ~origin:form.origin definition with
      | Some tree -> { tree = Body tree; graph = Body (make_graph_code ~is_specification tree) }
      | None -> { tree = No_code; graph = No_code })

let list_defaults (definition : Core.definition) :
    Prover_tree.t Mir.default list * Mir.code Mir.default list =
  let split defaults =
    ( List.map (fun (variant, name, tree) -> { Mir.variant; name; value = tree }) defaults,
      List.map
        (fun (variant, name, tree) ->
          { Mir.variant; name; value = make_graph_code ~is_specification:false tree })
        defaults )
  in
  match definition with
  | Function { parameters; _ } ->
      split
        (List.filter_map
           (fun (parameter : Core.parameter) ->
             match (parameter.default, Mir.find_local_name parameter.local) with
             | Some default, Some name -> Some (None, name, Builder.of_expression default)
             | Some _, None ->
                 Compiler_bug.raise_bug ~stage:"MIR" "a parameter with a default has no name"
             | None, _ -> None)
           parameters)
  | Type { defaults; _ } ->
      split
        (List.map
           (fun (variant, name, default) -> (variant, name, Builder.of_expression default))
           defaults)
  | Test _ | Law_proof _ | Trait _ | Constant _ | Empty -> ([], [])

let make_parameter ({ local; mode; type_; _ } : Core.parameter) : Prover_tree.parameter =
  { local; mode; type_ }

let of_conditional_clause ~parameters ({ holds_when; clause } : Core.expression Core.conditional) =
  { (Builder.of_clause ~parameters clause) with holds_when }

let find_contract (definition : Core.definition) : Prover_tree.contract option =
  match definition with
  | Function { parameters; contract; _ } ->
      Some
        {
          parameters = List.map make_parameter parameters;
          conditional_uses =
            List.map
              (fun ({ capability; unless } : Core.conditional_use) ->
                {
                  Prover_tree.capability;
                  unless =
                    List.map
                      (fun value ->
                        {
                          Prover_tree.clause = Builder.of_clause ~parameters value;
                          is_executable = false;
                        })
                      unless;
                })
              contract.conditional_uses;
          requires =
            List.map
              (fun ({ holds_when; clause = written } : Core.condition Core.conditional) ->
                {
                  Prover_tree.clause =
                    {
                      (Builder.of_clause ~is_executable:written.executable ~parameters written.value)
                      with
                      holds_when;
                    };
                  is_executable = written.executable;
                })
              contract.requires;
          ensures = List.map (of_conditional_clause ~parameters) contract.ensures;
          decreases = List.map (of_conditional_clause ~parameters) contract.decreases;
          costs =
            List.map
              (fun ({ holds_when; clause = { origin; amortized; expected; resource; bound } } :
                     Core.cost Core.conditional) ->
                let bound : Prover_tree.bound =
                  match bound with
                  | Order_of amount -> Order_of (Builder.of_clause ~parameters amount)
                  | At_most amount -> At_most (Builder.of_clause ~parameters amount)
                  | Exactly amount -> Exactly (Builder.of_clause ~parameters amount)
                in
                { Prover_tree.origin; amortized; expected; resource; bound; holds_when })
              contract.costs;
          callbacks =
            (let entry_locals =
               List.map (fun (parameter : Core.parameter) -> parameter.local) parameters
             in
             List.concat
               (List.mapi
                  (fun position (parameter : Core.parameter) ->
                    match parameter.callback_contract with
                    | Some { parameters; requires; ensures } ->
                        [
                          ( position,
                            {
                              Prover_tree.parameters;
                              requires = List.map (Builder.of_specification ~entry_locals) requires;
                              ensures =
                                List.map
                                  (Builder.of_specification ~entry_locals:(entry_locals @ parameters))
                                  ensures;
                            } );
                        ]
                    | None -> [])
                  parameters));
          transparent_body = contract.transparent_body;
        }
  | Test _ ->
      Some
        {
          parameters = [];
          conditional_uses = [];
          requires = [];
          ensures = [];
          decreases = [];
          costs = [];
          callbacks = [];
          transparent_body = None;
        }
  | Type _ | Trait _ | Constant _ | Law_proof _ | Empty -> None

let list_laws (definition : Core.definition) : Prover_tree.law list =
  match definition with
  | Trait laws ->
      List.map
        (fun (law : Core.law) ->
          let entry_locals =
            List.map (fun (parameter : Core.parameter) -> parameter.local) law.parameters
          in
          {
            Prover_tree.name = law.name;
            parameters =
              List.map
                (fun (parameter : Core.parameter) -> (parameter.local, parameter.type_))
                law.parameters;
            requires = List.map (Builder.of_specification ~entry_locals) law.requires;
            states = Builder.of_law_statement ~entry_locals ~origin:law.origin law.body;
          })
        laws
  | Function _ | Type _ | Constant _ | Test _ | Law_proof _ | Empty -> []

let find_type_clauses ~type_interface path (definition : Core.definition) :
    Prover_tree.type_clauses option =
  match definition with
  | Type { invariants; potential; _ } ->
      Option.map
        (fun (interface : Types.type_interface) ->
          let self : Core.parameter =
            {
              local = Self;
              mode = Read;
              type_ =
                Types.Named
                  { path; arguments = Types.list_generic_arguments interface.type_generics };
              default = None;
              callback_contract = None;
            }
          in
          {
            Prover_tree.invariants =
              List.map
                (fun (invariant : Core.condition) ->
                  {
                    Prover_tree.clause =
                      Builder.of_clause ~is_executable:invariant.executable ~parameters:[ self ]
                        invariant.value;
                    is_executable = invariant.executable;
                  })
                invariants;
            potential = Option.map (Builder.of_specification ~entry_locals:[]) potential;
          })
        type_interface
  | Function _ | Trait _ | Constant _ | Test _ | Law_proof _ | Empty -> None

let make_contract_part ?type_interface path (form : Core.t) : contract_parts =
  let defaults, default_graphs = list_defaults form.definition in
  {
    contract =
      {
        contract = find_contract form.definition;
        defaults;
        laws = list_laws form.definition;
        type_clauses = find_type_clauses ~type_interface path form.definition;
      };
    default_graphs;
  }

module For_testing = struct
  let make_graph_code tree = make_graph_code ~is_specification:false tree
end
