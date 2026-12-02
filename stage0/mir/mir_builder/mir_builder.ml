let list_evaluated_asserts (code : Mir.t) =
  let evaluated = ref [] in
  Mir.iter_code
    (fun (statement : Mir.statement) ->
      match statement.kind with
      | Basic (Evaluated_assert asserted) ->
          evaluated := (Source.locate_origin statement.origin, asserted) :: !evaluated
      | _ -> ())
    code;
  List.rev !evaluated

let make_code tree : Mir.code =
  {
    tree;
    graph = Expansion.expand tree;
    evaluated_asserts =
      List.map
        (fun (node, asserted) -> (node, Expansion.expand_nested asserted))
        (list_evaluated_asserts tree);
  }

let make_body_part ?interface (form : Core.t) : Mir.body_part =
  match form.definition with
  | Constant (Some value) -> Initializer (make_code (Builder.of_expression value))
  | definition -> (
      match
        Builder.of_definition
          ~is_specification:
            (Option.fold ~none:false ~some:Interface.Definition.is_specification interface)
          ~origin:form.origin definition
      with
      | Some tree -> Body (make_code tree)
      | None -> No_code)

let list_defaults (definition : Core.definition) : Mir.code Mir.default list =
  match definition with
  | Function { parameters; _ } ->
      List.filter_map
        (fun (parameter : Core.parameter) ->
          match (parameter.default, Mir.find_local_name parameter.local) with
          | Some default, Some name ->
              Some { Mir.variant = None; name; value = make_code (Builder.of_expression default) }
          | Some _, None ->
              Compiler_bug.raise_bug ~stage:"MIR" "a parameter with a default has no name"
          | None, _ -> None)
        parameters
  | Type { defaults; _ } ->
      List.map
        (fun (variant, name, default) ->
          { Mir.variant; name; value = make_code (Builder.of_expression default) })
        defaults
  | Test _ | Law_proof _ | Trait _ | Constant _ | Empty -> []

let make_parameter ({ local; mode; type_; _ } : Core.parameter) : Mir.parameter =
  { local; mode; type_ }

let of_conditional_clause ~parameters ({ holds_when; clause } : Core.expression Core.conditional) =
  { (Builder.of_clause ~parameters clause) with holds_when }

let find_contract (definition : Core.definition) : Mir.contract option =
  match definition with
  | Function { parameters; contract; _ } ->
      Some
        {
          parameters = List.map make_parameter parameters;
          conditional_uses =
            List.map
              (fun ({ capability; unless } : Core.conditional_use) ->
                {
                  Mir.capability;
                  unless =
                    List.map
                      (fun value ->
                        { Mir.clause = Builder.of_clause ~parameters value; is_executable = false })
                      unless;
                })
              contract.conditional_uses;
          requires =
            List.map
              (fun ({ holds_when; clause = written } : Core.condition Core.conditional) ->
                {
                  Mir.clause =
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
                let bound : Mir.bound =
                  match bound with
                  | Order_of amount -> Order_of (Builder.of_clause ~parameters amount)
                  | At_most amount -> At_most (Builder.of_clause ~parameters amount)
                  | Exactly amount -> Exactly (Builder.of_clause ~parameters amount)
                in
                { Mir.origin; amortized; expected; resource; bound; holds_when })
              contract.costs;
          callbacks =
            (let entry_locals =
               List.map (fun (parameter : Core.parameter) -> parameter.local) parameters
             in
             List.concat
               (List.mapi
                  (fun position (parameter : Core.parameter) ->
                    match parameter.callback_contract with
                    | Some { inputs; requires; ensures } ->
                        [
                          ( position,
                            {
                              Mir.inputs;
                              requires = List.map (Builder.of_specification ~entry_locals) requires;
                              ensures =
                                List.map
                                  (Builder.of_specification ~entry_locals:(entry_locals @ inputs))
                                  ensures;
                            } );
                        ]
                    | None -> [])
                  parameters));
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
        }
  | Type _ | Trait _ | Constant _ | Law_proof _ | Empty -> None

let list_laws (definition : Core.definition) : Mir.law list =
  match definition with
  | Trait laws ->
      List.map
        (fun (law : Core.law) ->
          let entry_locals =
            List.map (fun (parameter : Core.parameter) -> parameter.local) law.parameters
          in
          {
            Mir.name = law.name;
            parameters =
              List.map
                (fun (parameter : Core.parameter) -> (parameter.local, parameter.type_))
                law.parameters;
            requires = List.map (Builder.of_specification ~entry_locals) law.requires;
            states = Builder.of_law_statement ~entry_locals ~origin:law.origin law.body;
          })
        laws
  | Function _ | Type _ | Constant _ | Test _ | Law_proof _ | Empty -> []

let find_type_clauses ~type_interface path (definition : Core.definition) : Mir.type_clauses option
    =
  match definition with
  | Type { invariants; potential; potential_bound; _ } ->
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
            Mir.invariants =
              List.map
                (fun (invariant : Core.condition) ->
                  {
                    Mir.clause =
                      Builder.of_clause ~is_executable:invariant.executable ~parameters:[ self ]
                        invariant.value;
                    is_executable = invariant.executable;
                  })
                invariants;
            potential = Option.map (Builder.of_specification ~entry_locals:[]) potential;
            potential_bound = Option.map (Builder.of_specification ~entry_locals:[]) potential_bound;
          })
        type_interface
  | Function _ | Trait _ | Constant _ | Test _ | Law_proof _ | Empty -> None

let make_contract_part ?type_interface path (form : Core.t) : Mir.contract_part =
  {
    contract = find_contract form.definition;
    defaults = list_defaults form.definition;
    laws = list_laws form.definition;
    type_clauses = find_type_clauses ~type_interface path form.definition;
  }

module For_testing = struct
  let make_code = make_code
end
