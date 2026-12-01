type trait_method = {
  trait : Types.trait_reference;
  name : string;
  self_type : Types.ty;
  evidence : Types.evidence;
}

type definition = {
  path : Path.t;
  contract : State.contract option;
  substitution_of : State.clauses -> Types.substitution;
  type_arguments : Types.argument list;
  declaration : Path.t;
  declaration_substitution : Types.substitution;
  trait_method : trait_method option;
  capability_method : (Path.t * string) option;
}

type target =
  | Definition of definition
  | Function_value
  | Intrinsic of { operation : Intrinsic.operation; type_arguments : Types.argument list }

type t = {
  target : target;
  group_member : Path.t option;
  lends : Language.Mode.t option;
  uses : Types.capability_set;
}

let substitute_arguments (symbolic_state : State.symbolic_state) arguments =
  List.map
    (fun argument ->
      match Types.substitute_argument_erased symbolic_state.substitution argument with
      | Types.Type ty -> Types.Type (Encoding.substitute_type symbolic_state ty)
      | other -> other)
    arguments

let bind_generics (environment : State.environment) path (instantiation : Types.instantiation)
    ~fixed =
  let generics, capability_parameters =
    match Contracts.read_signature environment path with
    | Some (signature : Types.signature) ->
        ( List.map (fun (generic : Types.generic) -> generic.generic) signature.generics,
          signature.capability_parameters )
    | None -> ([], [])
  in
  let rec bind_remaining substitution parameters arguments =
    match (parameters, arguments) with
    | parameter :: parameters, argument :: arguments ->
        bind_remaining (Types.bind_argument parameter argument substitution) parameters arguments
    | _ -> substitution
  in
  Types.combine_substitutions
    (bind_remaining fixed
       (List.filter
          (fun parameter -> Option.is_none (Types.find_argument parameter fixed))
          generics)
       instantiation.type_arguments)
    (Types.make_capability_substitution capability_parameters instantiation.capability_arguments)

let add_restated_clauses (environment : State.environment) (method_ : trait_method) instantiation
    (contract : State.contract) =
  {
    contract with
    restated_clauses =
      List.map
        (fun ((subtrait : Types.trait_reference), (clauses : State.clauses)) ->
          {
            clauses with
            bindings =
              bind_generics environment
                (Path.Method { owner = subtrait.trait; name = method_.name })
                instantiation
                ~fixed:
                  (Contracts.make_trait_substitution environment.lookups subtrait method_.self_type);
          })
        (Contracts.list_restated_clauses environment
           ~packages:(Operations.list_impl_packages environment method_.self_type)
           ~self_type:method_.self_type method_.trait method_.name);
  }

let bind_clauses substitution_of (clauses : State.clauses) =
  Types.combine_substitutions (substitution_of clauses) clauses.bindings

let rec resolve_target (symbolic_state : State.symbolic_state) (written : _ Mir.target) =
  let substitute_instantiation (instantiation : Types.instantiation) : Types.instantiation =
    {
      type_arguments = substitute_arguments symbolic_state instantiation.type_arguments;
      capability_arguments =
        List.map
          (fun (name, argument) ->
            (name, Types.substitute_capabilities symbolic_state.substitution argument))
          instantiation.capability_arguments;
    }
  in
  match written with
  | Function { path; instantiation } ->
      let instantiation = substitute_instantiation instantiation in
      let substitution =
        bind_generics symbolic_state.environment path instantiation ~fixed:Types.no_substitution
      in
      Definition
        {
          path;
          contract = Contracts.find_function_contract symbolic_state.environment path;
          substitution_of = bind_clauses (fun _ -> substitution);
          type_arguments = instantiation.type_arguments;
          declaration = path;
          declaration_substitution = substitution;
          trait_method = None;
          capability_method = None;
        }
  | Trait_method { trait; name; evidence; self_type; instantiation } ->
      let instantiation = substitute_instantiation instantiation in
      let evidence =
        Interface.Impls.resolve_evidence symbolic_state.environment.lookups.interface
          symbolic_state.substitution ~self_type ~trait evidence
      in
      let method_ =
        {
          trait =
            {
              trait with
              trait_arguments = substitute_arguments symbolic_state trait.trait_arguments;
            };
          name;
          self_type = Encoding.substitute_type symbolic_state self_type;
          evidence;
        }
      in
      let declaration = Path.Method { owner = trait.trait; name } in
      let declaration_substitution =
        bind_generics symbolic_state.environment declaration instantiation
          ~fixed:
            (Contracts.make_trait_substitution symbolic_state.environment.lookups method_.trait
               method_.self_type)
      in
      let path, substitution =
        match evidence with
        | Impl { impl; substitution } | Derived_for_view { viewed = impl; substitution } ->
            let path = Path.Method { owner = impl; name } in
            (path, bind_generics symbolic_state.environment path instantiation ~fixed:substitution)
        | Bound -> (declaration, declaration_substitution)
      in
      Definition
        {
          path;
          contract =
            Option.map
              (add_restated_clauses symbolic_state.environment method_ instantiation)
              (Contracts.find_method_contract symbolic_state.environment method_.trait name evidence);
          substitution_of =
            bind_clauses (fun clauses ->
                if clauses.inherited then declaration_substitution else substitution);
          type_arguments =
            Facts.list_method_type_arguments method_.trait ~self_type:method_.self_type
              instantiation.type_arguments;
          declaration;
          declaration_substitution;
          trait_method = Some method_;
          capability_method = None;
        }
  | Capability_method { capability; name } ->
      let path : Path.t = Method { owner = capability; name } in
      Definition
        {
          path;
          contract = Contracts.find_capability_contract symbolic_state.environment capability name;
          substitution_of = bind_clauses (fun _ -> Types.no_substitution);
          type_arguments = [];
          declaration = path;
          declaration_substitution = Types.no_substitution;
          trait_method = None;
          capability_method = Some (capability, name);
        }
  | Indirect _ -> Function_value
  | Intrinsic { operation; type_arguments } when Intrinsic.has_contract operation ->
      let path = Intrinsic.make_contract_path operation in
      if Option.is_none (Contracts.find_callee_clauses symbolic_state.environment path) then
        Facts.raise_bug "`%s` has no contract in `standard.intrinsic_contracts`"
          (Intrinsic.show_operation operation);
      resolve_target symbolic_state
        (Function { path; instantiation = { type_arguments; capability_arguments = [] } })
  | Intrinsic { operation; type_arguments } -> Intrinsic { operation; type_arguments }

let keep_holding_clauses (symbolic_state : State.symbolic_state) (definition : definition) =
  let keep clauses =
    Conditions.keep_holding symbolic_state.environment symbolic_state.query
      ~substitution:(definition.substitution_of clauses)
      clauses
  in
  {
    definition with
    contract =
      Option.map
        (fun (contract : State.contract) ->
          {
            contract with
            callee_clauses = keep contract.callee_clauses;
            trait_clauses = Option.map keep contract.trait_clauses;
            restated_clauses = List.map keep contract.restated_clauses;
          })
        definition.contract;
  }

let resolve (symbolic_state : State.symbolic_state) written ~lends ~uses =
  {
    target =
      (match resolve_target symbolic_state written with
      | Definition definition -> Definition (keep_holding_clauses symbolic_state definition)
      | (Function_value | Intrinsic _) as target -> target);
    group_member = Cycles.find_group_member symbolic_state written;
    lends;
    uses;
  }

let may_abort (environment : State.environment) (definition : definition) =
  environment.lookups.may_abort definition.path
  || Option.is_some definition.trait_method
     && Path.equal definition.path definition.declaration
     && not
          (match Contracts.read_signature environment definition.declaration with
          | Some signature ->
              signature.specification_only || Types.states_no_allocation signature.costs
          | None -> false)

let find_parameter_type (environment : State.environment) (callee : t) index =
  match callee.target with
  | Definition { declaration; declaration_substitution; _ } ->
      Option.bind (Contracts.read_signature environment declaration)
        (fun (signature : Types.signature) ->
          let types =
            (match signature.receiver with Some (_, ty) -> [ ty ] | None -> [])
            @ List.map (fun (info : Types.parameter_info) -> info.type_) signature.parameters
          in
          Option.map (Types.substitute_erased declaration_substitution) (List.nth_opt types index))
  | Function_value | Intrinsic _ -> None

let find_callback (symbolic_state : State.symbolic_state) (callee : t) position ~known =
  match callee.target with
  | Definition { declaration; declaration_substitution; _ } -> (
      let lookup clauses substitution =
        Option.map
          (fun callback ->
            ( clauses.State.callee,
              Contracts.make_entry_state symbolic_state clauses ~arguments:known ~substitution,
              callback ))
          (List.assoc_opt position clauses.callbacks)
      in
      match
        Option.bind (Contracts.find_callee_clauses symbolic_state.environment declaration)
          (fun clauses -> lookup clauses declaration_substitution)
      with
      | Some _ as callback -> callback
      | None ->
          Option.bind (Contracts.find_inherited_clauses symbolic_state.environment declaration)
            (fun (trait_clauses, trait_substitution) ->
              lookup trait_clauses
                (Types.combine_substitutions
                   (Types.substitute_substitution declaration_substitution trait_substitution)
                   declaration_substitution)))
  | Function_value | Intrinsic _ -> None
