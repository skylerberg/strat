type private_state = {
  mutable named : (Logic.term * (Types.function_type * State.known_function)) list;
}

let private_state = Private_state.make_key (fun () -> { named = [] })

let note_named (query : Query.t) term function_type known =
  let private_state = Query.read_private_state query private_state in
  if not (List.mem_assoc term private_state.named) then
    private_state.named <- (term, (function_type, known)) :: private_state.named

let find_typed (state : State.symbolic_state) term =
  match List.assoc_opt term state.callbacks with
  | Some _ as own -> own
  | None -> List.assoc_opt term (Query.read_private_state state.query private_state).named

let find_known (state : State.symbolic_state) term = Option.map snd (find_typed state term)

let bind_own (state : State.symbolic_state) own =
  List.fold_left
    (fun (state : State.symbolic_state) (local, name, callback, inherited) ->
      match
        ( Locals.find_opt (Core_local local) state.locals,
          Encoding.find_local_type state (Core_local local) )
      with
      | Some term, Some (Types.Function function_type) ->
          State.bind_callback state term function_type (State.Own { name; callback; inherited })
      | _ -> Facts.raise_bug "the callback parameter `%s` is not a function bound at entry" name)
    state own

let apply_function (function_type : Types.function_type) callee arguments =
  let inputs = List.map (fun (_, input) -> Encoding.sort_of input) function_type.inputs in
  let output = Encoding.sort_of function_type.output in
  let value_sort = Encoding.sort_of (Types.Function function_type) in
  let symbol = Logic.Symbol.Apply ((value_sort :: inputs) @ [ output ]) in
  Logic.Apply (symbol, callee :: arguments)

let returns_value (function_type : Types.function_type) =
  not (Types.equal function_type.output Types.unit)

let make_input_variables (function_type : Types.function_type) ~label ~numbers =
  List.mapi
    (fun index (_, input) ->
      ( Query.make_variable (label ^ ".argument") ~numbers:(numbers @ [ index ]),
        Encoding.sort_of input ))
    function_type.inputs

type relation_variables = {
  inputs : (Logic.symbol * Logic.sort) list;
  changed : (int * (Logic.symbol * Logic.sort)) list;
  returned : (Logic.symbol * Logic.sort) list;
  entries : Logic.term list;
  exits : Logic.term list;
  result : Logic.term;
}

let make_relation_variables (function_type : Types.function_type) ~label ~numbers =
  let inputs = make_input_variables function_type ~label ~numbers in
  let changed =
    List.filter_map
      (fun (index, ((mode : Language.Mode.t), input)) ->
        match mode with
        | Mut ->
            Some
              ( index,
                ( Query.make_variable (label ^ ".changed") ~numbers:(numbers @ [ index ]),
                  Encoding.sort_of input ) )
        | Read | Own -> None)
      (List.mapi (fun index input -> (index, input)) function_type.inputs)
  in
  let returned =
    if returns_value function_type then
      [ (Query.make_variable (label ^ ".result") ~numbers, Encoding.sort_of function_type.output) ]
    else []
  in
  let entries = List.map (fun (name, _) -> Logic.Symbol name) inputs in
  let exits =
    List.mapi
      (fun index entry ->
        match List.assoc_opt index changed with
        | Some (name, _) -> Logic.Symbol name
        | None -> entry)
      entries
  in
  let result =
    match returned with
    | [ (name, _) ] -> Logic.Symbol name
    | _ -> Logic.Apply (Logic.Symbol.Unit, [])
  in
  { inputs; changed; returned; entries; exits; result }

let make_callback_ensures (function_type : Types.function_type) callee ~entries ~exits ~result =
  let sorts =
    Encoding.sort_of (Types.Function function_type)
    :: List.concat_map
         (fun ((mode : Language.Mode.t), input) ->
           let sort = Encoding.sort_of input in
           match mode with Mut -> [ sort; sort ] | Read | Own -> [ sort ])
         function_type.inputs
    @ if returns_value function_type then [ Encoding.sort_of function_type.output ] else []
  in
  let arguments =
    List.concat
      (List.map2
         (fun ((mode : Language.Mode.t), _) (entry, exit_) ->
           match mode with Mut -> [ entry; exit_ ] | Read | Own -> [ entry ])
         function_type.inputs (List.combine entries exits))
    @ if returns_value function_type then [ result ] else []
  in
  let symbol = Logic.Symbol.Callback_ensures sorts in
  Logic.Apply (symbol, callee :: arguments)

let apply_callback_ensures (function_type : Types.function_type) values =
  let rec split inputs arguments ~entries ~exits =
    match (inputs, arguments) with
    | [], rest -> (List.rev entries, List.rev exits, rest)
    | (Language.Mode.Mut, _) :: inputs, entry :: exit_ :: rest ->
        split inputs rest ~entries:(entry :: entries) ~exits:(exit_ :: exits)
    | ((Language.Mode.Read | Own), _) :: inputs, value :: rest ->
        split inputs rest ~entries:(value :: entries) ~exits:(value :: exits)
    | _ :: _, _ ->
        Facts.raise_bug "`.ensures` with fewer arguments than its function type has inputs"
  in
  match values with
  | callee :: arguments -> (
      let entries, exits, rest = split function_type.inputs arguments ~entries:[] ~exits:[] in
      match rest with
      | [ result ] -> make_callback_ensures function_type callee ~entries ~exits ~result
      | [] when not (returns_value function_type) ->
          make_callback_ensures function_type callee ~entries ~exits
            ~result:(Logic.Apply (Logic.Symbol.Unit, []))
      | _ -> Facts.raise_bug "`.ensures` with arguments that do not match its function type")
  | [] -> Facts.raise_bug "`.ensures` without the function it describes"

let is_in_the_logic (function_type : Types.function_type) =
  function_type.uses = Types.no_capabilities
  && List.for_all (fun (mode, _) -> mode <> Language.Mode.Mut) function_type.inputs

let declare_arguments (state : State.symbolic_state) inputs =
  List.map
    (fun (_, input) ->
      let input = Encoding.substitute_type state input in
      let term = Encoding.arrive state "argument" input in
      Validity.assume_valid state input term;
      term)
    inputs

let declare_results (state : State.symbolic_state) (function_type : Types.function_type)
    ~havoc_modified ~list_modified entries =
  let exits =
    List.mapi
      (fun position (((mode : Language.Mode.t), input), entry) ->
        match mode with
        | Mut ->
            let input = Encoding.substitute_type state input in
            let exit_ =
              match Option.bind (list_modified position) (havoc_modified state input entry) with
              | Some term -> term
              | None -> Encoding.arrive state "changed" input
            in
            Validity.assume_valid state input exit_;
            exit_
        | Read | Own -> entry)
      (List.combine function_type.inputs entries)
  in
  let output = Encoding.substitute_type state function_type.output in
  let result = Encoding.arrive state "result" output in
  Validity.assume_valid state output result;
  (exits, result)

type parameter_contract = (State.source * State.symbolic_state * Mir.callback) option

let bind_inputs (state : State.symbolic_state) inputs terms =
  List.fold_left2
    (fun state input term -> State.update_local state (Core_local input) term)
    state inputs terms

let read_clauses (source : State.source) inside clauses =
  List.map
    (fun (clause : Mir.formula) ->
      (Facts.quote source clause.origin, snd (Validity.read_specification inside clause)))
    clauses

let read_requires (stated : parameter_contract) arguments =
  match stated with
  | Some (source, inside, { inputs; requires; _ }) ->
      let at = State.without_obligations (State.at_entry inside) in
      read_clauses source (bind_inputs at inputs arguments) requires
  | None -> []

let read_ensures (stated : parameter_contract) ~entries ~exits ~result =
  match stated with
  | Some (source, inside, { inputs; ensures; _ }) ->
      let at = State.without_obligations (State.at_entry inside) in
      let at = State.snapshot_entry (bind_inputs at inputs entries) in
      let at = State.with_result (bind_inputs at inputs exits) (Some result) in
      read_clauses source at ensures
  | None -> []

let find_named (state : State.symbolic_state) path instantiation : State.known_function option =
  let callee =
    Callee.resolve state (Function { path; instantiation }) ~lends:None ~uses:Types.no_capabilities
  in
  match callee.target with
  | Definition ({ contract = Some contract; substitution_of; type_arguments; _ } as definition) ->
      Some
        (Named
           {
             path;
             contract;
             substitution_of;
             type_arguments;
             group_member = callee.group_member;
             may_abort = Callee.may_abort state.environment definition;
           })
  | Definition { contract = None; _ } | Function_value | Intrinsic _ -> None

let number terms = List.mapi (fun position term -> (position, term)) terms

let make_own_contract (state : State.symbolic_state) (inherited : State.symbolic_state option)
    callback =
  match inherited with
  | None -> Some (state.source, state, callback)
  | Some inside -> Some (inside.source, State.in_caller_context ~from:state inside, callback)

let list_requires (state : State.symbolic_state) (known : State.known_function) arguments =
  match known with
  | Named { substitution_of; contract; _ } ->
      let clauses = Contracts.select_precondition_clauses contract in
      let substitution = substitution_of clauses in
      read_clauses clauses.callee
        (Contracts.make_entry_state state clauses ~arguments:(number arguments) ~substitution)
        (Facts.list_clauses clauses.requires)
  | Own { callback; inherited; _ } ->
      read_requires (make_own_contract state inherited callback) arguments

let list_ensures (state : State.symbolic_state) (known : State.known_function) ~entries ~exits
    ~result =
  match known with
  | Named { substitution_of; contract; _ } ->
      let clauses = contract.callee_clauses in
      let substitution = substitution_of clauses in
      read_clauses clauses.callee
        (Contracts.make_exit_state state clauses ~entries:(number entries) ~exits:(number exits)
           ~result:(Some result) ~substitution)
        clauses.ensures
  | Own { callback; inherited; _ } ->
      read_ensures (make_own_contract state inherited callback) ~entries ~exits ~result

let specify_parameter (stated : parameter_contract) : Specification.t =
  {
    list_requires = read_requires stated;
    list_ensures = read_ensures stated;
    has_ensures =
      (match stated with Some (_, _, { ensures = _ :: _; _ }) -> true | Some _ | None -> false);
  }

let specify_known (known : State.known_function) (state : State.symbolic_state) : Specification.t =
  {
    list_requires = list_requires state known;
    list_ensures = list_ensures state known;
    has_ensures = true;
  }

let has_requires : State.known_function -> bool = function
  | Named { contract; _ } -> (Contracts.select_precondition_clauses contract).requires <> []
  | Own { callback; _ } -> callback.requires <> []

type use = Called | Not_called of Catalog.Prover.function_use

let describe_requirement location (known : State.known_function) ~use clause :
    Catalog.Prover.obligation =
  match (use, known) with
  | Called, Named { path; _ } ->
      Precondition_may_fail { clause; call = { at = location; callee = Some path } }
  | Called, Own { name; _ } ->
      Callback_precondition { clause; call = { at = location; callee = None }; name }
  | Not_called use, Named { path; _ } ->
      Function_requirement { function_ = Named_function path; use; clause }
  | Not_called use, Own { name; _ } ->
      Function_requirement { function_ = Callback_parameter name; use; clause }

let oblige_known_requires (state : State.symbolic_state) location (known : State.known_function)
    ~use arguments =
  Specification.oblige_requires state location (specify_known known state) arguments
    ~describe:(describe_requirement location known ~use)

let check_escaping (state : State.symbolic_state) location known
    (function_type : Types.function_type) =
  if has_requires known then
    let _, supposed = Facts.suppose state "called" in
    ignore
      (oblige_known_requires supposed location known
         ~use:(Not_called (Used_as_value (Types.Function function_type)))
         (declare_arguments supposed function_type.inputs))

let check_read (state : State.symbolic_state) term =
  if state.makes_obligations && not state.is_reading_callback then
    match find_typed state term with
    | Some (function_type, (Own { callback = { requires = first :: _; _ }; inherited; _ } as known))
      ->
        let source =
          Option.fold ~none:state.source
            ~some:(fun (inside : State.symbolic_state) -> inside.source)
            inherited
        in
        check_escaping state
          (Facts.locate_source state.environment source first.origin)
          known function_type
    | Some (_, (Own _ | Named _)) | None -> ()

let check_passed (state : State.symbolic_state) ~at ~havoc_modified (callee : Callee.t)
    (passed : State.passed) ~arguments =
  let known = find_known state passed.term in
  let location = Facts.locate state (Option.value passed.origin ~default:at) in
  match (Callee.find_parameter_type state.environment callee passed.position, passed.type_) with
  | Some (Types.Function expected), _ ->
      let stated =
        specify_parameter (Callee.find_callback state callee passed.position ~known:arguments)
      in
      if stated.has_ensures || Option.fold ~none:false ~some:has_requires known then begin
        let _, supposed = Facts.suppose state "called" in
        let unpromised : Catalog.Prover.unpromised =
          match known with
          | Some (Named { path; _ }) -> Ensures_may_not_promise path
          | Some (Own { name; _ }) -> Type_may_not_promise name
          | None -> Nothing_promises
        in
        let list_modified position =
          match known with
          | Some (Named { path; _ }) ->
              Contracts.list_modified_parts state.environment path position
          | Some (Own _) -> (
              match find_typed state passed.term with
              | Some (known_type, _) -> Types.list_function_modified_parts known_type position
              | None -> Types.list_function_modified_parts expected position)
          | None -> (
              match passed.type_ with
              | Types.Function passed_type -> (
                  match Types.list_function_modified_parts passed_type position with
                  | Some _ as parts -> parts
                  | None -> Types.list_function_modified_parts expected position)
              | _ -> Types.list_function_modified_parts expected position)
        in
        let entries = declare_arguments supposed expected.inputs in
        Specification.refine supposed location
          ~by:
            (Option.map
               (fun known ->
                 ( specify_known known,
                   describe_requirement location known ~use:(Not_called Passed_for_parameter) ))
               known)
          stated entries
          ~havoc:(fun () ->
            declare_results supposed expected ~havoc_modified ~list_modified entries)
          ~describe_ensures:(fun promise -> Callback_promise { promise; unpromised })
      end
  | _, Types.Function passed_type ->
      Option.iter (fun known -> check_escaping state location known passed_type) known
  | _, _ -> ()

let check_impl_contract (state : State.symbolic_state) ~havoc_modified ~parameter ~function_type
    ~(own : Mir.callback) ~(trait : parameter_contract) =
  let first_origin =
    match own.requires @ own.ensures with
    | first :: _ -> first.origin
    | [] -> Facts.raise_bug "a callback contract for `%s` has no clauses" parameter
  in
  let impl_location = Facts.locate state first_origin in
  let list_modified = Types.list_function_modified_parts function_type in
  let make_trait_specification (supposed : State.symbolic_state) =
    specify_parameter
      (Option.map
         (fun (trait_source, trait_inside, trait_callback) ->
           (trait_source, State.in_caller_context ~from:supposed trait_inside, trait_callback))
         trait)
  in
  let check_direction ~label ~refined ~by ~locate_requires ~describe_requires ~locate_ensures
      ~describe_ensures =
    let _, supposed = Facts.suppose state label in
    let entries = declare_arguments supposed function_type.inputs in
    let (refined : Specification.t) = refined supposed in
    let at_call =
      State.restrict supposed (Logic.conjunction (List.map snd (refined.list_requires entries)))
    in
    let (by : Specification.t) = by at_call in
    let required = by.list_requires entries in
    List.iter
      (fun (clause, term) ->
        Obligations.oblige at_call (locate_requires clause) (describe_requires clause) term)
      required;
    let returned =
      State.restrict_unless_proven at_call (Logic.conjunction (List.map snd required))
    in
    if refined.has_ensures then begin
      let exits, result =
        declare_results supposed function_type ~havoc_modified ~list_modified entries
      in
      Specification.assume_ensures returned by ~entries ~exits ~result;
      List.iter
        (fun (clause, term) ->
          Obligations.oblige at_call (locate_ensures clause) (describe_ensures clause) term)
        (refined.list_ensures ~entries ~exits ~result)
    end
  in
  check_direction ~label:"callback.impl"
    ~refined:(fun supposed -> specify_parameter (Some (state.source, supposed, own)))
    ~by:make_trait_specification
    ~locate_requires:(fun _ -> impl_location)
    ~describe_requires:(fun clause -> Trait_callback_requires { parameter; clause })
    ~locate_ensures:(fun clause -> Facts.locate state clause.origin)
    ~describe_ensures:(fun clause -> Impl_callback_ensures { parameter; clause });
  check_direction ~label:"callback.trait" ~refined:make_trait_specification
    ~by:(fun supposed -> specify_parameter (Some (state.source, supposed, own)))
    ~locate_requires:(fun clause -> Facts.locate state clause.origin)
    ~describe_requires:(fun clause -> Impl_callback_requires { parameter; clause })
    ~locate_ensures:(fun _ -> impl_location)
    ~describe_ensures:(fun clause -> Trait_callback_ensures { parameter; clause })

let oblige_requires (state : State.symbolic_state) (site : Invocation.site) called arguments =
  match find_known state called with
  | Some known ->
      oblige_known_requires state (Facts.locate state site.origin) known ~use:Called arguments
  | None -> Logic.Boolean true

let assume_returned (state : State.symbolic_state) (function_type : Types.function_type) called
    ~entries ~exits ~result =
  Facts.assume state (make_callback_ensures function_type called ~entries ~exits ~result);
  Option.iter
    (fun known ->
      Specification.assume_ensures state (specify_known known state) ~entries ~exits ~result)
    (find_known state called)

let find_logic_link (function_type : Types.function_type) term =
  if is_in_the_logic function_type && returns_value function_type then
    let { inputs; returned; entries; result; _ } =
      make_relation_variables function_type ~label:"relation" ~numbers:[]
    in
    let holds = make_callback_ensures function_type term ~entries ~exits:entries ~result in
    Some
      (Logic.forall ~trigger:[ holds ]
         ( inputs @ returned,
           Logic.equal holds (Logic.equal result (apply_function function_type term entries)) ))
  else None

let state_relation (state : State.symbolic_state) (function_type : Types.function_type) term known
    ~proven_by =
  let { inputs; changed; returned; entries; exits; result } =
    make_relation_variables function_type ~label:"named" ~numbers:[]
  in
  let parameters = inputs @ List.map snd changed @ returned in
  let holds = make_callback_ensures function_type term ~entries ~exits ~result in
  let mark = Query.mark state.query in
  let bound = List.map fst parameters in
  let (premise, ensures), _ =
    Facts.run_in_axiom_scope state bound (fun inside ->
        ( Logic.conjunction
            (List.map2
               (fun (_, input) entry ->
                 Logic.( &&& )
                   (Encoding.make_in_range input entry)
                   (Validity.make_validity inside ~assuming:true input entry))
               function_type.inputs entries
            @ List.map snd (list_requires inside known entries)),
          List.map snd (list_ensures inside known ~entries ~exits ~result) ))
  in
  if
    ensures <> []
    && not (List.exists (Query.mentions_fresh_since state.query mark) (premise :: ensures))
  then
    Query.add_theorem state.query ~because:(Proven_by proven_by)
      (Logic.forall ~trigger:[ holds ]
         (parameters, Logic.( ==> ) holds (Logic.( ==> ) premise (Logic.conjunction ensures))))

let state_definition (state : State.symbolic_state) (function_type : Types.function_type) term ~path
    ~contract ~substitution_of ~type_arguments ~group_member =
  let parameters =
    make_input_variables function_type ~label:"parameter" ~numbers:[ List.length state.bound ]
  in
  let inputs = List.map (fun (name, _) -> Logic.Symbol name) parameters in
  let sorts = List.map snd parameters in
  let symbol =
    Contract_axioms.declare_function state.query ~path ~type_arguments ~sorts
      ~result_type:function_type.output
  in
  let value = Logic.Apply (symbol, inputs) in
  Contract_axioms.state_contract state
    { symbol; sorts; term = value; is_limited = false }
    contract ~substitution_of ~result_type:function_type.output ~group_member
    ~is_on_bound_values:true;
  Facts.add_theorem state ~because:(Defines term)
    (Logic.forall (parameters, Logic.equal (apply_function function_type term inputs) value))

let read_named_function (state : State.symbolic_state) (site : Invocation.site) path instantiation
    ~is_argument =
  let location = Facts.locate state site.origin in
  let type_ = Encoding.substitute_type state site.type_ in
  match (find_named state path instantiation, type_) with
  | ( Some (Named { contract; substitution_of; type_arguments; group_member; may_abort; _ } as known),
      Types.Function function_type ) ->
      if state.makes_obligations && not is_argument then
        check_escaping state location known function_type;
      if state.makes_obligations && Types.states_no_allocation function_type.costs && may_abort then
        Obligations.oblige state location (May_not_return_under_no_allocation (Named_function path))
          (Logic.Boolean false);
      let symbol = Logic.Symbol.Function_value { callee = path; type_arguments } in
      Query.declare state.query (Logic.Constant (symbol, Encoding.sort_of type_));
      let term = Logic.Symbol symbol in
      note_named state.query term function_type known;
      Facts.run_once_at_top_level state (Value_of symbol) (fun top_level ->
          if not may_abort then begin
            if is_in_the_logic function_type && contract.is_logic_function then
              state_definition top_level function_type term ~path ~contract ~substitution_of
                ~type_arguments ~group_member;
            Option.iter
              (Query.add_theorem top_level.query ~because:Lemma)
              (find_logic_link function_type term)
          end;
          state_relation top_level function_type term known ~proven_by:path);
      term
  | _ -> Facts.raise_unsupported location Unreadable_function_value
