type budget = Written_budget of Mir.formula | Iterations of int | Fixed of Term.t
type shape = Order of budget | At_most of budget | Exactly of budget
type goal_kind = Written_clause | Default_loop_clause | Default_lambda_clause

type clause = {
  resource : Core.resource;
  shape : shape;
  is_amortized : bool;
  holds_when : Types.condition;
  owner : Model.owner;
  origin : Source.origin;
  written_in : Path.t;
  substitution : Types.substitution;
  goal_kind : goal_kind;
  mutable accounts : (Model.monomial * int) list;
}

type part = { value : Mir.operand option; provider : Path.t option; type_ : Types.ty }

type loop_frame = {
  parts : part list;
  entry_potential : (Model.monomial * int) list;
  measured : (Model.monomial * int) list;
  iterations : int;
  broke : int;
  count : int option;
  is_in_cycle : bool;
}

type kind = Definition_region | Lambda_region | Loop_region of loop_frame
type region = { clauses : clause list; kind : kind; enclosing : region option }

type boundary = {
  entry : (Model.monomial * int) list;
  exit : (Model.monomial * int) list;
  mutated : int list;
}

type walker = {
  context : Context.t;
  definition_body : Mir.body;
  lambdas : Mir.body array;
  body : Mir.body;
  region : region;
  provided : (Mir.provided_capability * Mir.operand) list;
  entry_values : Term.t list;
  boundary : boundary option;
  capabilities : Path.t list;
}

type selection = Charged of Model.charge | Fails of Catalog.Ghost.generated_check

let make_place local : Mir.place = { root = Local local; projections = [] }

let use_local (body : Mir.body) local origin : Mir.operand =
  Use { place = make_place local; type_ = body.locals.(local).type_; origin }

let account (context : Context.t) clause monomial =
  match
    List.find_opt (fun (known, _) -> Model.compare_monomials known monomial = 0) clause.accounts
  with
  | Some (_, ghost) -> ghost
  | None ->
      let ghost = Ghosts.declare_counter context.ghosts ~origin:clause.origin in
      clause.accounts <- clause.accounts @ [ (monomial, ghost) ];
      ghost

let fail ~origin clause check =
  Ghosts.assert_ ~origin ~check ~holds_when:clause.holds_when ~arguments:[] (Term.Boolean false)

let metric_of clause = match clause.resource with Metric metric -> Some metric | Calls _ -> None

let rec reaches (context : Context.t) ~package ~visited from =
  Path.equal from context.definition
  || (not (List.exists (Path.equal from) visited))
     && Path.compare_package (Path.locate_package from) package = 0
     && List.exists
          (reaches context ~package ~visited:(from :: visited))
          (context.lookups.list_callees from)

let names_a_constant_chosen_later (context : Context.t) charge =
  let package = Path.locate_package context.definition in
  List.exists
    (fun (monomial, _) ->
      List.exists
        (function
          | Model.Clause_of { definition; _ } ->
              Context.is_in_cycle context definition
              || reaches context ~package ~visited:[] definition
          | Lambda_of _ | Loop_of _ -> false)
        (Model.list_owners monomial))
    (Model.list_terms charge)

let apply walker clause ~origin ~arguments selection =
  match selection with
  | Charged charge when names_a_constant_chosen_later walker.context charge ->
      [ fail ~origin clause Cycle_of_constants ]
  | Charged charge ->
      List.map
        (fun (monomial, coefficient) ->
          Ghosts.add_to ~origin (account walker.context clause monomial) ~arguments coefficient)
        (Model.list_terms charge)
  | Fails check -> [ fail ~origin clause check ]

let charge_region walker ~origin ~arguments select =
  List.concat_map
    (fun clause -> apply walker clause ~origin ~arguments (select clause))
    walker.region.clauses

let charge_steps walker ~origin ~metric amount =
  charge_region walker ~origin ~arguments:[] (fun clause ->
      if metric_of clause = Some metric then Charged (Model.of_term Model.exact amount)
      else Charged Model.nothing)

let find_provided walker capability =
  List.find_map
    (fun ((provided : Mir.provided_capability), value) ->
      if Path.equal provided.capability capability then Some (provided, value) else None)
    walker.provided

let provider_ghost (context : Context.t) capability =
  Context.find_atom context (Provider_potential capability)

let rechoose_provider walker ~origin capability =
  let ghost = provider_ghost walker.context capability in
  Ghosts.choose ~origin ghost ~arguments:[]
    ~condition:(Term.Compare (Greater_equal, Term.counter ghost, Term.zero))
    ~witness:Term.zero ~check:Assertion

let list_capabilities (uses : Types.capability_set) =
  List.filter_map
    (function Types.Capability path -> Some path | _ -> None)
    (Types.list_capabilities uses)

let measure_parts walker ~origin parts =
  let arguments = List.filter_map (fun part -> part.value) parts in
  let index_of operand =
    match List.find_index (fun known -> known == operand) arguments with
    | Some index -> index
    | None -> Compiler_bug.raise_bug ~stage:"cost_bounds" "a boundary part that is not an argument"
  in
  let charge =
    List.fold_left
      (fun total part ->
        let potential =
          match (part.value, part.provider) with
          | Some operand, _ ->
              Potentials.potential_of walker.context part.type_ (Term.Parameter (index_of operand))
          | None, Some capability ->
              Model.of_term Model.exact (Term.counter (provider_ghost walker.context capability))
          | None, None -> Model.nothing
        in
        Model.plus total potential)
      Model.nothing parts
  in
  (charge, arguments, origin)

let ghost_charge ghosts =
  List.fold_left
    (fun total (monomial, ghost) -> Model.plus total (Model.of_term monomial (Term.counter ghost)))
    Model.nothing ghosts

let snapshot walker ~origin parts =
  let charge, arguments, _ = measure_parts walker ~origin parts in
  let taken =
    List.map
      (fun (monomial, term) ->
        let ghost = Ghosts.declare_counter walker.context.ghosts ~origin in
        ((monomial, ghost), Ghosts.assign ~origin ghost ~arguments term))
      (Model.list_terms charge)
  in
  (List.map fst taken, List.map snd taken)

let evaluate_written walker ~path ~substitution formula ~base ~resolve_extra =
  let defined = Context.define_clause_function walker.context ~path ~substitution formula in
  let extras = List.map resolve_extra defined.extras in
  if List.exists Option.is_none extras then None
  else
    Some (Written.evaluate ~function_:defined.function_ ~base ~extras:(List.map Option.get extras))

let find_definition_parameter walker local =
  match List.find_index (Int.equal local) walker.body.parameters with
  | Some parameter when walker.body == walker.definition_body -> Some parameter
  | Some _ | None -> (
      match walker.body.locals.(local).kind with
      | Source { local = source; _ } ->
          List.find_index
            (fun parameter ->
              match walker.definition_body.locals.(parameter).kind with
              | Source { local; _ } -> local = source
              | Temporary | Lent _ -> false)
            walker.definition_body.parameters
      | Temporary | Lent _ -> None)

let function_value_charge walker metric (operand : Mir.operand) =
  match operand with
  | Use { place = { root = Local local; projections = [] }; _ }
  | Borrow { place = { root = Local local; projections = [] }; _ } ->
      Option.map
        (fun parameter ->
          Model.of_term Model.exact
            (Term.counter (Context.find_atom walker.context (Function_value { parameter; metric }))))
        (find_definition_parameter walker local)
  | _ -> None

let provided_named walker capability name =
  Option.map
    (fun ((provided : Mir.provided_capability), _) ->
      Callees.resolve_named walker.context.lookups
        (Path.Method { owner = provided.impl; name })
        { type_arguments = []; capability_arguments = [] }
        ~fixed:provided.arguments)
    (find_provided walker capability)

let stated_limit (function_type : Types.function_type) metric =
  List.find_map
    (fun (cost : Types.cost) ->
      match (cost.resource, cost.bound) with
      | Metric stated, (No_more_than limit | Exactly_cost limit)
        when stated = metric && not (cost.amortized || cost.expected) ->
          Some limit
      | _ -> None)
    function_type.costs

let passed_function_charge walker metric (argument : Mir.argument) =
  match argument.function_ with
  | Some (Lambda_expression { body; type_; _ }) -> (
      match type_ with
      | Types.Function function_type when Option.is_some (stated_limit function_type metric) ->
          Option.map
            (fun limit -> Model.of_term Model.exact (Term.Integer limit))
            (stated_limit function_type metric)
      | _ ->
          Some
            (Model.domination_constant (Lambda_of { definition = walker.context.definition; body }))
      )
  | Some (Function_reference { path; _ }) ->
      Times.of_named walker.context
        (Callees.resolve_named walker.context.lookups path
           { type_arguments = []; capability_arguments = [] }
           ~fixed:Types.no_substitution)
        metric
  | None -> function_value_charge walker metric argument.value

let resolve_callee_extra walker ~(call : Mir.call) ~(formula : Mir.formula) ~substitution
    ~destination_index = function
  | Written.Result_value ->
      Option.map (fun index -> Model.of_term Model.exact (Term.Parameter index)) destination_index
  | Visited_value -> None
  | Callee_cost_term { metric; callee } ->
      Times.of_term walker.context metric callee ~substitution ~provided:(provided_named walker)
  | Callback_cost_term { metric; function_value } -> (
      match function_value with
      | Use { place = { root = Local local; projections = [] }; _ } -> (
          match List.find_index (Int.equal local) formula.parameters with
          | Some position ->
              Option.bind
                (List.nth_opt call.arguments position)
                (passed_function_charge walker metric)
          | None -> None)
      | _ -> None)

let growth_value charge = Model.exact_value charge

let refund_potential clause ~is_amortized ~before_after charge =
  match (clause.resource, before_after) with
  | Metric Time, Some change ->
      let counted =
        if is_amortized then change else Model.map_coefficients Term.at_least_zero change
      in
      Model.plus charge (Model.negate counted)
  | (Metric (Allocations | Allocated_bytes) | Calls _), _ | Metric Time, None -> charge

let charge_of_bound walker (clause : clause) (candidate : Callees.clause) ~call ~destination_index
    ~arguments_count ~before_after =
  let base = List.init arguments_count (fun index -> Term.Parameter index) in
  let evaluate formula =
    evaluate_written walker ~path:candidate.written_in ~substitution:candidate.substitution formula
      ~base
      ~resolve_extra:
        (resolve_callee_extra walker ~call ~formula ~substitution:candidate.substitution
           ~destination_index)
  in
  let with_potential charge =
    refund_potential clause ~is_amortized:candidate.cost.amortized ~before_after charge
  in
  match (candidate.cost.bound, clause.shape) with
  | Order_of growth, Order _ -> (
      match evaluate growth with
      | Some growth ->
          Charged
            (with_potential
               (Model.plus
                  (Model.multiply_by_monomial
                     (Model.of_constant (Factor candidate.owner))
                     (Model.map_coefficients Term.at_least_zero growth))
                  (Model.of_term (Model.of_constant (Offset candidate.owner)) Term.one)))
      | None -> Fails Callee_cost_undefined)
  | Order_of _, (At_most _ | Exactly _) -> Fails No_constant_charges
  | (At_most limit | Exactly limit), (Order _ | At_most _) -> (
      match evaluate limit with Some limit -> Charged limit | None -> Fails Callee_cost_undefined)
  | Exactly limit, Exactly _ -> (
      match evaluate limit with Some limit -> Charged limit | None -> Fails Callee_cost_undefined)
  | At_most _, Exactly _ -> Fails Exact_charges_equal

let matches_resource clause (candidate : Callees.clause) =
  match (clause.resource, candidate.cost.resource) with
  | Metric first, Metric second -> first = second
  | Calls _, _ | _, Calls _ -> false

let is_exact_shape = function Order _ -> false | At_most _ | Exactly _ -> true

let list_candidates walker clause (named : Callees.named) =
  let applies (candidate : Callees.clause) =
    matches_resource clause candidate
    && Context.decide walker.context ~assuming:clause.holds_when candidate.cost.holds_when
  in
  let applying = List.filter applies named.clauses in
  let groups =
    if is_exact_shape clause.shape then
      [
        List.filter
          (fun (candidate : Callees.clause) ->
            match (candidate.cost.bound, clause.shape) with
            | Exactly _, _ -> true
            | At_most _, At_most _ -> true
            | _ -> false)
          applying;
        List.filter
          (fun (candidate : Callees.clause) ->
            match candidate.cost.bound with At_most _ -> true | _ -> false)
          applying;
      ]
    else
      let preferred, fallback =
        List.partition
          (fun (candidate : Callees.clause) -> candidate.cost.amortized = clause.is_amortized)
          applying
      in
      [ preferred; fallback ]
  in
  match List.find_opt (fun group -> group <> []) groups with Some group -> group | None -> []

let select_least candidates ~charge ~growth =
  match candidates with
  | [] -> Fails Call_has_no_bound
  | [ only ] -> charge only
  | first :: _ -> (
      let valued = List.map (fun candidate -> (candidate, growth candidate)) candidates in
      if List.exists (fun (_, value) -> Option.is_none value) valued then charge first
      else
        let selections =
          List.map (fun (candidate, value) -> (charge candidate, Option.get value)) valued
        in
        if List.exists (function Fails _, _ -> true | Charged _, _ -> false) selections then
          charge first
        else
          match selections with
          | [] -> Fails Call_has_no_bound
          | (first_selection, first_value) :: rest ->
              fst
                (List.fold_left
                   (fun (selection, value) (other, other_value) ->
                     match (selection, other) with
                     | Charged chosen, Charged candidate ->
                         let condition = Term.Compare (Less_equal, value, other_value) in
                         ( Charged (Model.choose ~condition chosen candidate),
                           Term.choose ~condition value other_value )
                     | _ -> (selection, value))
                   (first_selection, first_value) rest))

let callee_mentions_time_of clause (named : Callees.named) =
  match clause.shape with
  | Order (Written_budget formula)
  | At_most (Written_budget formula)
  | Exactly (Written_budget formula) ->
      List.exists
        (function
          | Written.Callee_cost_term { callee = Function { path; _ }; _ } ->
              Path.equal path named.path
          | _ -> false)
        (Written.parameterize formula).extras
  | _ -> false

let shape_of_cycle_member growth =
  Term.add (Term.multiply (Term.integer 131072) (Term.at_least_zero growth)) (Term.integer 65536)

let select_for_named walker clause (named : Callees.named) ~call ~destination_index ~arguments_count
    ~before_after =
  if Context.is_in_cycle walker.context named.path then
    let matching =
      List.find_opt
        (fun (candidate : Callees.clause) ->
          matches_resource clause candidate
          && candidate.cost.amortized = clause.is_amortized
          && match candidate.cost.bound with Order_of _ -> true | _ -> false)
        named.clauses
    in
    match (matching, walker.region.kind) with
    | _, Lambda_region -> Fails Cycle_of_constants
    | Some candidate, _ -> (
        let growth =
          match candidate.cost.bound with
          | Order_of growth ->
              evaluate_written walker ~path:candidate.written_in
                ~substitution:candidate.substitution growth
                ~base:(List.init arguments_count (fun index -> Term.Parameter index))
                ~resolve_extra:
                  (resolve_callee_extra walker ~call ~formula:growth
                     ~substitution:candidate.substitution ~destination_index)
          | At_most _ | Exactly _ -> None
        in
        match Option.bind growth growth_value with
        | Some growth ->
            let charge =
              Model.of_term (Model.of_constant Cycle_factor) (shape_of_cycle_member growth)
            in
            Charged
              (refund_potential clause ~is_amortized:candidate.cost.amortized ~before_after charge)
        | None -> Fails Callee_cost_undefined)
    | None, _ -> Fails Call_has_no_bound
  else if callee_mentions_time_of clause named then
    match metric_of clause with
    | Some metric -> (
        match
          List.find_opt
            (fun (candidate : Callees.clause) ->
              candidate.cost.resource = Metric metric && candidate.cost.holds_when = [])
            named.clauses
        with
        | Some candidate ->
            let atom =
              Term.counter
                (Context.find_atom walker.context
                   (Own_bound { clause = clause.owner; callee = named.path }))
            in
            Charged
              (refund_potential clause ~is_amortized:candidate.cost.amortized ~before_after
                 (Model.of_term Model.exact atom))
        | None -> Fails Call_has_no_bound)
    | None -> Fails Call_has_no_bound
  else
    let candidates = list_candidates walker clause named in
    let charge candidate =
      charge_of_bound walker clause candidate ~call ~destination_index ~arguments_count
        ~before_after
    in
    let growth (candidate : Callees.clause) =
      let formula =
        match candidate.cost.bound with
        | Order_of formula | At_most formula | Exactly formula -> formula
      in
      Option.bind
        (evaluate_written walker ~path:candidate.written_in ~substitution:candidate.substitution
           formula
           ~base:(List.init arguments_count (fun index -> Term.Parameter index))
           ~resolve_extra:
             (resolve_callee_extra walker ~call ~formula ~substitution:candidate.substitution
                ~destination_index))
        growth_value
    in
    select_least candidates ~charge ~growth

let reads_result (named : Callees.named) =
  List.exists
    (fun (candidate : Callees.clause) ->
      let formula =
        match candidate.cost.bound with
        | Order_of formula | At_most formula | Exactly formula -> formula
      in
      List.mem Written.Result_value (Written.parameterize formula).extras)
    named.clauses

let boundary_parts walker (call : Mir.call) ~destination =
  let arguments =
    List.filter_map
      (fun (argument : Mir.argument) ->
        match argument.mode with
        | Mut | Own ->
            Some
              ( argument.mode,
                {
                  value = Some (Ghosts.read_operand argument.value);
                  provider = None;
                  type_ = Mir.extract_operand_type argument.value;
                } )
        | Read -> None)
      call.arguments
  in
  let providers =
    List.map
      (fun capability ->
        match find_provided walker capability with
        | Some (_, value) ->
            {
              value = Some (Ghosts.read_operand value);
              provider = None;
              type_ = Mir.extract_operand_type value;
            }
        | None -> { value = None; provider = Some capability; type_ = Types.Integer })
      (list_capabilities call.callee.uses)
  in
  let before = List.map snd arguments @ providers in
  let after =
    List.filter_map
      (fun (mode, part) -> if mode = Language.Mode.Mut then Some part else None)
      arguments
    @ providers
    @ Option.to_list
        (Option.map
           (fun (place : Mir.place) ->
             let type_ =
               match place.root with
               | Local local -> walker.body.locals.(local).type_
               | Constant _ | Literal _ -> Types.Integer
             in
             {
               value = Some (Mir.Use { place; type_; origin = call.origin });
               provider = None;
               type_;
             })
           destination)
  in
  (before, after)

let source_of_operand walker (operand : Mir.operand) =
  match operand with
  | Use { place = { root = Local local; projections = [] }; _ }
  | Borrow { place = { root = Local local; projections = [] }; _ }
  | Take { place = { root = Local local; projections = [] }; _ } -> (
      match walker.body.locals.(local).kind with
      | Source { local = source; _ } -> Some source
      | Temporary | Lent _ -> None)
  | Use _ | Borrow _ | Take _ | Immediate _ -> None

let captures_source walker lambda source =
  let body : Mir.body = walker.lambdas.(lambda) in
  List.exists
    (fun capture ->
      match body.locals.(capture).kind with
      | Source { local; _ } -> local = source
      | Temporary | Lent _ -> false)
    body.captures

let is_call_of_target walker (target : Core.calls_target) (call : Mir.call) =
  match (target, call.callee.target) with
  | Function_parameter parameter, Indirect operand ->
      source_of_operand walker operand = Some parameter
  | Capability capability, Capability_method { capability = called; _ } ->
      Path.equal capability called && Option.is_none (find_provided walker called)
  | ( Capability_method (capability, name),
      Capability_method { capability = called; name = called_name } ) ->
      Path.equal capability called && String.equal name called_name
      && Option.is_none (find_provided walker called)
  | _ -> false

let uses_capability (uses : Types.capability_set) capability =
  List.exists (Path.equal capability) (list_capabilities uses)

let impl_uses_capability (context : Context.t) impl capability =
  match Interface.Definition.find_impl_interface context.lookups.interface impl with
  | Some interface ->
      uses_capability interface.impl_uses capability
      || List.exists
           (fun name ->
             match
               Interface.Impls.read_signature context.lookups.interface
                 (Path.Method { owner = impl; name })
             with
             | Some signature -> uses_capability signature.uses capability
             | None -> false)
           interface.impl_methods
  | None -> true

let read_contract_parameters (context : Context.t) path =
  match Mir.read_contract context.lookups.mir path with
  | Some { form; _ } -> form.parameters
  | None -> []

let select_calls_bound walker clause (named : Callees.named) ~call ~destination_index ~receives =
  let candidates =
    List.filter
      (fun (candidate : Callees.clause) ->
        match candidate.cost.resource with Calls target -> receives target | Metric _ -> false)
      named.clauses
  in
  match candidates with
  | [] -> Fails Untracked_call
  | _ ->
      let arguments_count = List.length call.Mir.arguments in
      select_least candidates
        ~charge:(fun candidate ->
          charge_of_bound walker clause candidate ~call ~destination_index ~arguments_count
            ~before_after:None)
        ~growth:(fun _ -> None)

let select_calls walker clause (target : Core.calls_target) (call : Mir.call) ~destination_index =
  let direct = if is_call_of_target walker target call then Term.one else Term.zero in
  let reach =
    match (target, Callees.resolve walker.context.lookups call.callee.target) with
    | Function_parameter parameter, resolved -> (
        let passed =
          List.filter_map
            (fun (position, (argument : Mir.argument)) ->
              let passes_value = source_of_operand walker argument.value = Some parameter in
              let lambda_captures =
                match argument.function_ with
                | Some (Lambda_expression { body; _ }) -> captures_source walker body parameter
                | Some (Function_reference _) | None -> false
              in
              if lambda_captures then Some None
              else if passes_value then Some (Some position)
              else None)
            (List.mapi (fun position argument -> (position, argument)) call.arguments)
        in
        match (passed, resolved) with
        | [], _ -> Charged Model.nothing
        | _, _ when List.exists Option.is_none passed -> Fails Untracked_call
        | _, Named named ->
            let parameters = read_contract_parameters walker.context named.path in
            List.fold_left
              (fun total position ->
                match (total, Option.bind position (List.nth_opt parameters)) with
                | Fails _, _ -> total
                | Charged _, None -> Fails Untracked_call
                | Charged sum, Some (callee_parameter : Mir.parameter) -> (
                    match
                      select_calls_bound walker clause named ~call ~destination_index
                        ~receives:(function
                        | Function_parameter received -> received = callee_parameter.local
                        | Capability _ | Capability_method _ -> false)
                    with
                    | Charged charge -> Charged (Model.plus sum charge)
                    | Fails check -> Fails check))
              (Charged Model.nothing) passed
        | _, (Bound_method _ | By_fields _ | Provider_method _ | Function_value _ | Intrinsic _) ->
            Fails Untracked_call)
    | (Capability capability | Capability_method (capability, _)), resolved -> (
        let method_ = match target with Capability_method (_, name) -> Some name | _ -> None in
        if not (uses_capability call.callee.uses capability) then Charged Model.nothing
        else
          match (find_provided walker capability, resolved) with
          | Some (provided, _), _ ->
              if impl_uses_capability walker.context provided.impl capability then
                Fails Untracked_call
              else Charged Model.nothing
          | None, Named named ->
              select_calls_bound walker clause named ~call ~destination_index ~receives:(function
                | Capability received -> Path.equal received capability
                | Capability_method (received, name) ->
                    Path.equal received capability && method_ = Some name
                | Function_parameter _ -> false)
          | None, Provider_method _ -> Charged Model.nothing
          | None, (Bound_method _ | By_fields _ | Function_value _ | Intrinsic _) ->
              Fails Untracked_call)
  in
  match reach with
  | Charged charge -> Charged (Model.plus (Model.of_term Model.exact direct) charge)
  | Fails check -> Fails check

let charge_named_call ?pulled_from walker (call : Mir.call) (named : Callees.named) ~destination =
  let origin = call.origin in
  let base_arguments =
    List.map (fun (argument : Mir.argument) -> Ghosts.read_operand argument.value) call.arguments
  in
  let arguments_count = List.length base_arguments in
  let before_parts, after_parts =
    match pulled_from with
    | Some (frame : loop_frame) -> ([], frame.parts)
    | None -> boundary_parts walker call ~destination
  in
  let needs_potential =
    let before_charge, _, _ = measure_parts walker ~origin before_parts in
    let after_charge, _, _ = measure_parts walker ~origin after_parts in
    Model.list_terms before_charge <> [] || Model.list_terms after_charge <> []
  in
  let before_ghosts, snapshot_statements =
    match pulled_from with
    | Some frame -> (frame.measured, [])
    | None -> if needs_potential then snapshot walker ~origin before_parts else ([], [])
  in
  let after_charge, after_arguments, _ =
    if needs_potential then measure_parts walker ~origin after_parts else (Model.nothing, [], origin)
  in
  let destination_value =
    Option.map
      (fun (place : Mir.place) ->
        let type_ =
          match place.root with
          | Local local -> walker.body.locals.(local).type_
          | Constant _ | Literal _ -> Types.Integer
        in
        Mir.Use { place; type_; origin })
      destination
  in
  let is_after = reads_result named || needs_potential in
  let arguments = base_arguments @ Option.to_list destination_value @ after_arguments in
  let destination_index = Option.map (fun _ -> arguments_count) destination_value in
  let offset = arguments_count + Option.fold ~none:0 ~some:(fun _ -> 1) destination_value in
  let shifted = Model.map_coefficients (Term.shift_parameters offset) after_charge in
  let before_after =
    if needs_potential then Some (Model.plus shifted (Model.negate (ghost_charge before_ghosts)))
    else None
  in
  let charges =
    charge_region walker ~origin ~arguments (fun clause ->
        match clause.resource with
        | Metric _ ->
            select_for_named walker clause named ~call ~destination_index ~arguments_count
              ~before_after
        | Calls target -> select_calls walker clause target call ~destination_index)
  in
  let reproviding =
    List.filter_map
      (fun capability ->
        match find_provided walker capability with
        | Some _ -> None
        | None -> Some (rechoose_provider walker ~origin capability))
      (list_capabilities call.callee.uses)
  in
  if is_after then (snapshot_statements, charges @ reproviding)
  else (snapshot_statements @ charges, reproviding)

let select_indirect walker clause operand =
  match (metric_of clause, Mir.extract_operand_type operand) with
  | Some metric, Types.Function function_type -> (
      match
        List.find_opt
          (fun (cost : Types.cost) -> cost.resource = Metric metric && not cost.amortized)
          function_type.costs
      with
      | Some { bound = No_more_than limit | Exactly_cost limit; _ } ->
          Charged (Model.of_term Model.exact (Term.Integer limit))
      | Some { bound = Order_of; _ } | None -> (
          match function_value_charge walker metric operand with
          | Some charge -> Charged charge
          | None -> Fails Unknown_function_value))
  | None, _ -> Charged Model.nothing
  | Some _, _ -> Fails Unknown_function_value

let select_intrinsic clause operation (arguments : Mir.operand list) =
  let cost = Intrinsic.classify_cost operation in
  match metric_of clause with
  | Some Time -> (
      match cost.time with
      | Constant_time -> Charged Model.nothing
      | Linear_in position -> (
          match Option.map Mir.extract_operand_type (List.nth_opt arguments position) with
          | Some (Types.Named { arguments = [ Type element ]; _ }) ->
              Charged
                (Model.of_term Model.exact
                   (Term.Intrinsic
                      {
                        operation = Buffer Storage_length;
                        type_arguments = [ Type element ];
                        arguments = [ Term.Parameter position ];
                        type_ = Types.make_builtin UInt64;
                      }))
          | _ -> Fails Unbounded_intrinsic)
      | Unbounded_time -> Fails Unbounded_intrinsic)
  | Some (Allocations | Allocated_bytes) -> (
      match cost.allocations with
      | No_allocations -> Charged Model.nothing
      | Unknown_allocations -> Fails Unbounded_intrinsic)
  | None -> Charged Model.nothing

let select_atom walker clause atom_of =
  match metric_of clause with
  | Some metric ->
      Charged
        (Model.of_term Model.exact
           (Term.counter (Context.find_atom walker.context (atom_of metric))))
  | None -> Charged Model.nothing

let project_argument ~self_type projection field_type (argument : Mir.argument) =
  if Types.equal (Types.erase_views (Mir.extract_operand_type argument.value)) self_type then
    match argument.value with
    | Use { place; origin; _ } | Borrow { place; origin; _ } | Take { place; origin; _ } ->
        ( {
            argument with
            value =
              Use
                {
                  place = { place with projections = place.projections @ [ projection ] };
                  type_ = field_type;
                  origin;
                };
          },
          true )
    | Immediate _ -> (argument, false)
  else (argument, false)

let is_indirect_variant (context : Context.t) (ty : Types.ty) variant =
  match ty with
  | Named { path; _ } -> (
      match Interface.Definition.find_interface context.lookups.interface path with
      | Some (Type_interface { shape = Sum variants; _ }) ->
          List.exists
            (fun (known : Types.variant) -> Some known.variant_name = variant && known.indirect)
            variants
      | _ -> false)
  | _ -> false

let copy_target self_type : Mir.operand Mir.target =
  Trait_method
    {
      trait = { trait = Well_known.make_path Copyable; trait_arguments = []; associated = [] };
      name = "copy";
      self_type;
      instantiation = { type_arguments = []; capability_arguments = [] };
      evidence = Bound;
    }

let is_plain walker ty =
  Interface.Impls.is_plain walker.context.lookups.interface ~list_bounds:walker.context.bounds ty

let select_block_allocation clause =
  match (metric_of clause, clause.shape) with
  | Some Allocations, _ | Some Allocated_bytes, Order _ ->
      Charged (Model.of_term Model.exact Term.one)
  | Some Allocated_bytes, (At_most _ | Exactly _) -> Fails Unknown_block_size
  | Some Time, _ | None, _ -> Charged Model.nothing

let select_literal_copy clause (literal : Language.Literal.t) =
  match (metric_of clause, literal) with
  | Some Time, _ -> Charged (Model.of_term Model.exact Term.one)
  | None, _ | Some (Allocations | Allocated_bytes), (Text "" | Elements []) -> Charged Model.nothing
  | Some Allocated_bytes, Text text when is_exact_shape clause.shape ->
      Charged (Model.of_term Model.exact (Term.integer (String.length text)))
  | Some (Allocations | Allocated_bytes), (Text _ | Elements _) -> select_block_allocation clause

let read_storage operation element =
  Term.Intrinsic
    {
      operation = Buffer operation;
      type_arguments = [ Type element ];
      arguments = [ Term.Parameter 0 ];
      type_ = Types.make_builtin UInt64;
    }

let select_storage_copy walker clause element =
  let length = read_storage Storage_length element in
  let element_copy metric =
    if is_plain walker element then Some Model.nothing
    else
      Times.of_term walker.context metric (copy_target element) ~substitution:Types.no_substitution
        ~provided:(provided_named walker)
  in
  match metric_of clause with
  | None -> Charged Model.nothing
  | Some metric -> (
      match (element_copy metric, metric, clause.shape) with
      | None, _, _ -> Fails Call_has_no_bound
      | Some per_element, Time, _ ->
          Charged
            (Model.plus
               (Model.of_term Model.exact Term.one)
               (Model.scale length (Model.plus (Model.of_term Model.exact Term.one) per_element)))
      | Some _, Allocations, Exactly _ -> Fails Exact_charges_equal
      | Some per_element, Allocations, (Order _ | At_most _) ->
          Charged (Model.plus (Model.of_term Model.exact Term.one) (Model.scale length per_element))
      | Some per_element, Allocated_bytes, Order _ ->
          Charged
            (Model.plus
               (Model.of_term Model.exact (read_storage Storage_capacity element))
               (Model.scale length per_element))
      | Some _, Allocated_bytes, (At_most _ | Exactly _) -> Fails Unknown_block_size)

let rec select_call_at ~expanding walker clause (call : Mir.call) ~destination_index ~before_after =
  let arguments_count = List.length call.arguments in
  match Callees.resolve walker.context.lookups call.callee.target with
  | Named named ->
      select_for_named walker clause named ~call ~destination_index ~arguments_count ~before_after
  | By_fields { trait; name; self_type } ->
      select_by_fields ~expanding walker clause call ~trait ~name ~self_type
  | Bound_method { self_type; method_ } ->
      select_atom walker clause (fun metric -> Bound_method { self_type; method_; metric })
  | Provider_method { capability; name } -> (
      match provided_named walker capability name with
      | Some named ->
          select_for_named walker clause named ~call ~destination_index ~arguments_count
            ~before_after
      | None ->
          select_atom walker clause (fun metric ->
              Provider_method { capability; method_ = name; metric }))
  | Function_value operand -> select_indirect walker clause operand
  | Intrinsic operation ->
      select_intrinsic clause operation
        (List.map (fun (argument : Mir.argument) -> argument.value) call.arguments)

and select_by_fields ~expanding walker clause (call : Mir.call) ~trait ~name ~self_type =
  let is_copy = Well_known.is Copyable trait.trait in
  let step =
    match metric_of clause with
    | Some Time -> Model.of_term Model.exact Term.one
    | _ -> Model.nothing
  in
  let field_charge projection project_term (field : Types.field) =
    let projected =
      List.map (project_argument ~self_type projection field.field_type) call.arguments
    in
    let field_call =
      {
        call with
        callee =
          {
            call.callee with
            target =
              Trait_method
                {
                  trait;
                  name;
                  self_type = field.field_type;
                  instantiation = { type_arguments = []; capability_arguments = [] };
                  evidence = Bound;
                };
          };
        arguments = List.map fst projected;
      }
    in
    let selection =
      match (is_copy, projected) with
      | true, [ (argument, _) ] ->
          select_copy ~expanding:(self_type :: expanding) walker clause ~origin:call.origin
            argument.value
      | true, _ -> Fails Call_has_no_bound
      | false, _ ->
          select_call_at ~expanding:(self_type :: expanding) walker clause field_call
            ~destination_index:None ~before_after:None
    in
    match selection with
    | Fails check -> Fails check
    | Charged charge ->
        Charged
          (Model.map_coefficients
             (Term.map_parameters (fun index ->
                  match List.nth_opt projected index with
                  | Some (_, true) -> project_term (Term.Parameter index) field
                  | Some (_, false) | None -> Term.Parameter index))
             charge)
  in
  let charge_fields ~start projection project_term fields =
    List.fold_left
      (fun total field ->
        match (total, field_charge (projection field) project_term field) with
        | Fails check, _ | _, Fails check -> Fails check
        | Charged sum, Charged charge -> Charged (Model.plus sum charge))
      start fields
  in
  let variant_start (variant : Types.variant) =
    match (is_copy && variant.indirect, select_block_allocation clause) with
    | false, _ -> Charged step
    | true, Charged block -> Charged (Model.plus step block)
    | true, (Fails _ as failed) -> failed
  in
  let self_index =
    List.find_index
      (fun (argument : Mir.argument) ->
        Types.equal (Types.erase_views (Mir.extract_operand_type argument.value)) self_type)
      call.arguments
  in
  if List.exists (Types.equal self_type) expanding then Fails Call_has_no_bound
  else
    match self_type with
    | Named { path; arguments } -> (
        match Interface.Definition.find_interface walker.context.lookups.interface path with
        | Some (Type_interface type_interface) -> (
            match (type_interface.shape, self_index) with
            | Record _, _ -> (
                match Types.instantiate_fields type_interface arguments with
                | Some fields ->
                    charge_fields ~start:(Charged step)
                      (fun (field : Types.field) -> Mir.Field field.field_name)
                      (fun value (field : Types.field) ->
                        Term.Field { value; field = field.field_name; type_ = field.field_type })
                      fields
                | None -> Fails Call_has_no_bound)
            | Sum _, Some self_index -> (
                match Types.instantiate_variants type_interface arguments with
                | Some variants ->
                    List.fold_right
                      (fun (variant : Types.variant) otherwise ->
                        let charge =
                          charge_fields ~start:(variant_start variant)
                            (fun (field : Types.field) ->
                              Mir.Variant_field
                                { variant = variant.variant_name; field = field.field_name })
                            (fun value (field : Types.field) ->
                              Term.Variant_field
                                {
                                  value;
                                  variant = variant.variant_name;
                                  field = field.field_name;
                                  type_ = field.field_type;
                                })
                            (Option.value variant.fields ~default:[])
                        in
                        match (charge, otherwise) with
                        | Fails check, _ | _, Fails check -> Fails check
                        | Charged charge, Charged otherwise ->
                            Charged
                              (Model.choose
                                 ~condition:
                                   (Term.Is_variant
                                      {
                                        value = Term.Parameter self_index;
                                        variant = variant.variant_name;
                                      })
                                 charge otherwise))
                      variants (Charged step)
                | None -> Fails Call_has_no_bound)
            | (Sum _ | Todo_type | Builtin_type _), _ -> Fails Call_has_no_bound)
        | Some _ | None -> Fails Call_has_no_bound)
    | _ -> Fails Call_has_no_bound

and select_copy ~expanding walker clause ~origin (operand : Mir.operand) =
  let copied_type = Types.erase_views (Mir.extract_operand_type operand) in
  match operand with
  | Use { place = { root = Literal { value; _ }; projections = [] }; _ }
  | Borrow { place = { root = Literal { value; _ }; projections = [] }; _ } ->
      select_literal_copy clause value
  | _ when is_plain walker copied_type -> Charged Model.nothing
  | _ -> (
      match (copied_type, clause.resource) with
      | Named { path; arguments = [ Type element ] }, _
        when Well_known.find_builtin_type path = Some Storage ->
          select_storage_copy walker clause element
      | _, Calls _ -> Charged Model.nothing
      | _, Metric _ ->
          select_call_at ~expanding walker clause
            {
              callee = { target = copy_target copied_type; uses = Types.no_capabilities };
              arguments =
                [ { mode = Read; value = operand; function_ = None; is_lent_capture = false } ];
              node = Term.node_of_origin origin;
              origin;
            }
            ~destination_index:None ~before_after:None)

let select_call walker clause call ~destination_index ~before_after =
  select_call_at ~expanding:[] walker clause call ~destination_index ~before_after

let charge_call ?pulled_from walker (call : Mir.call) ~destination =
  let named_callee =
    match Callees.resolve walker.context.lookups call.callee.target with
    | Named named -> Some named
    | Provider_method { capability; name } -> provided_named walker capability name
    | Bound_method _ | By_fields _ | Function_value _ | Intrinsic _ -> None
  in
  match named_callee with
  | Some named -> charge_named_call ?pulled_from walker call named ~destination
  | None ->
      let arguments =
        List.map
          (fun (argument : Mir.argument) -> Ghosts.read_operand argument.value)
          call.arguments
      in
      let reproviding =
        match call.callee.target with
        | Capability_method { capability; _ } ->
            [ rechoose_provider walker ~origin:call.origin capability ]
        | _ -> []
      in
      ( charge_region walker ~origin:call.origin ~arguments (fun clause ->
            match clause.resource with
            | Metric _ -> select_call walker clause call ~destination_index:None ~before_after:None
            | Calls target -> select_calls walker clause target call ~destination_index:None),
        reproviding )

type charge_item = { arguments : Mir.operand list; select : clause -> selection }

let call_charge walker (call : Mir.call) =
  {
    arguments =
      List.map (fun (argument : Mir.argument) -> Ghosts.read_operand argument.value) call.arguments;
    select =
      (fun clause ->
        match clause.resource with
        | Metric _ -> select_call walker clause call ~destination_index:None ~before_after:None
        | Calls target -> select_calls walker clause target call ~destination_index:None);
  }

let operand_local : Mir.operand -> int option = function
  | Use { place = { root = Local local; _ }; _ }
  | Borrow { place = { root = Local local; _ }; _ }
  | Take { place = { root = Local local; _ }; _ } ->
      Some local
  | Use _ | Borrow _ | Take _ | Immediate _ -> None

let rec rvalue_charge walker ~origin (rvalue : Mir.rvalue) =
  match rvalue with
  | Construct { variant; type_; _ } when is_indirect_variant walker.context type_ variant ->
      Some { arguments = []; select = select_block_allocation }
  | Operation { operation; operands; _ } ->
      Some
        {
          arguments = List.map Ghosts.read_operand operands;
          select = (fun clause -> select_intrinsic clause (Scalar operation) operands);
        }
  | Copy operand ->
      Some
        {
          arguments = [ Ghosts.read_operand operand ];
          select = (fun clause -> select_copy ~expanding:[] walker clause ~origin operand);
        }
  | Specification
      (Quantified { range = Over_range { start; stop; inclusive }; parameter; matches; body; _ }) ->
      Some (quantifier_charge walker ~start ~stop ~inclusive ~parameter ~blocks:[ matches; body ])
  | Construct _ | Operand _ | Compare _ | Not _ | Array _ | Is_variant _ | Convert _
  | Function_value _ | Lambda _ | Value_parameter _ | Specification _ ->
      None

and list_pure_charges walker ~is_conditional (block : Mir.block) =
  List.concat_map (pure_statement_charges walker ~is_conditional) block.statements

and pure_statement_charges walker ~is_conditional (statement : Mir.statement) =
  match statement.kind with
  | Basic (Call { call; _ } | Lend { call; _ }) -> [ (call_charge walker call, is_conditional) ]
  | Basic (Assign { value; _ }) ->
      List.map
        (fun item -> (item, is_conditional))
        (Option.to_list (rvalue_charge walker ~origin:statement.origin value))
  | Choose { choice = Conditional { condition; then_; else_ }; _ } ->
      list_pure_charges walker ~is_conditional condition
      @ list_pure_charges walker ~is_conditional:true then_
      @ list_pure_charges walker ~is_conditional:true else_
  | Choose { choice = Cases cases; _ } ->
      List.concat
        (List.mapi
           (fun index (case : Mir.case) ->
             list_pure_charges walker ~is_conditional:(is_conditional || index > 0) case.tests
             @ List.concat_map
                 (list_pure_charges walker ~is_conditional:true)
                 (Option.to_list case.guard @ [ case.value ]))
           cases)
  | Choose { choice = Connective { left; right; _ }; _ } ->
      list_pure_charges walker ~is_conditional left
      @ list_pure_charges walker ~is_conditional:true right
  | Basic
      ( Live _ | Dead _ | Assert _ | Echo _ | Loan_start _ | Loan_end _ | Ghost_assert _
      | Ghost_assign _ | Ghost_choose _ | Proof _ | Evaluated_assert _ )
  | Assert_by_bit_vector _ | While _ | For _ | Fork _ | Provide _ | Resume _ | Yield _ | Jump _ ->
      []

and quantifier_charge walker ~start ~stop ~inclusive ~parameter ~blocks =
  let assigned =
    parameter
    :: List.filter_map
         (fun (changed : Mir.changed) ->
           match changed.place.root with
           | Local local -> Some local
           | Constant _ | Literal _ -> None)
         (Mir.list_changed_places ~list_modified:(fun _ _ -> None) blocks)
  in
  let items = List.concat_map (list_pure_charges walker ~is_conditional:false) blocks in
  let offsets =
    List.rev
      (snd
         (List.fold_left
            (fun (offset, offsets) ((item : charge_item), _) ->
              (offset + List.length item.arguments, offset :: offsets))
            (2, []) items))
  in
  let size = Term.subtract (Term.Parameter 1) (Term.Parameter 0) in
  let count = Term.at_least_zero (if inclusive then Term.add size Term.one else size) in
  let varies (item : charge_item) index =
    match Option.bind (List.nth_opt item.arguments index) operand_local with
    | Some local -> List.mem local assigned
    | None -> false
  in
  let select clause =
    let step =
      match metric_of clause with
      | Some Time -> Model.of_term Model.exact Term.one
      | _ -> Model.nothing
    in
    let per_element =
      List.fold_left2
        (fun total ((item : charge_item), is_conditional) offset ->
          match (total, item.select clause) with
          | Fails _, _ -> total
          | _, Fails check -> Fails check
          | Charged sum, Charged charge ->
              if
                List.exists
                  (fun (_, term) -> Term.mentions_parameter (varies item) term)
                  (Model.list_terms charge)
              then Fails Quantifier_cost_varies
              else if
                is_conditional
                && Model.list_terms charge <> []
                && match clause.shape with Exactly _ -> true | Order _ | At_most _ -> false
              then Fails Exact_charges_equal
              else
                Charged
                  (Model.plus sum (Model.map_coefficients (Term.shift_parameters offset) charge)))
        (Charged step) items offsets
    in
    match per_element with
    | Charged charge -> Charged (Model.scale count charge)
    | Fails check -> Fails check
  in
  {
    arguments =
      [ Ghosts.read_operand start; Ghosts.read_operand stop ]
      @ List.concat_map (fun ((item : charge_item), _) -> item.arguments) items;
    select;
  }

let charge_rvalue walker ~origin (rvalue : Mir.rvalue) =
  match rvalue_charge walker ~origin rvalue with
  | Some item -> charge_region walker ~origin ~arguments:item.arguments item.select
  | None -> []

let pay walker ~origin = charge_steps walker ~origin ~metric:Time Term.one

let find_visited_type (formula : Mir.formula) =
  let visited_type = ref Types.Integer in
  Mir.iter_formula
    (fun (statement : Mir.statement) ->
      match statement.kind with
      | Basic
          (Assign
             { target = { root = Local local; projections = [] }; value = Specification Visited })
        ->
          visited_type := formula.locals.(local).type_
      | _ -> ())
    formula;
  !visited_type

let find_source_local (body : Mir.body) source =
  List.find_index
    (fun (info : Mir.local_info) ->
      match info.kind with Source { local; _ } -> local = source | Temporary | Lent _ -> false)
    (Array.to_list body.locals)

let read_formula_arguments walker (formula : Mir.formula) =
  let operands =
    List.map
      (fun parameter ->
        match formula.locals.(parameter).kind with
        | Source { local = source; _ } ->
            Option.map
              (fun local -> use_local walker.body local formula.origin)
              (find_source_local walker.body source)
        | Temporary | Lent _ -> None)
      formula.parameters
  in
  if List.exists Option.is_none operands then None else Some (List.map Option.get operands)

let callback_atom walker clause (formula : Mir.formula) metric (operand : Mir.operand) =
  match operand with
  | Use { place = { root = Local local; projections = [] }; _ } ->
      let parameter =
        match clause.owner with
        | Clause_of _ -> List.find_index (Int.equal local) formula.parameters
        | Lambda_of _ | Loop_of _ -> (
            match formula.locals.(local).kind with
            | Source { local = source; _ } ->
                Option.bind (find_source_local walker.body source) (fun body_local ->
                    List.find_index (Int.equal body_local) walker.body.parameters)
            | Temporary | Lent _ -> None)
      in
      Option.map
        (fun parameter ->
          Model.of_term Model.exact
            (Term.counter (Context.find_atom walker.context (Function_value { parameter; metric }))))
        parameter
  | _ -> None

type budget_site = { arguments : Mir.operand list; base : Term.t list; result : Term.t option }

let budget_site walker clause ~returned =
  let returned_arguments = Option.to_list (Option.map Ghosts.read_operand returned) in
  let result = Option.map (fun _ -> Term.Parameter 0) returned in
  let offset = List.length returned_arguments in
  match (clause.owner, clause.shape) with
  | Clause_of _, _ -> Some { arguments = returned_arguments; base = walker.entry_values; result }
  | ( Loop_of _,
      ( Order (Written_budget formula)
      | At_most (Written_budget formula)
      | Exactly (Written_budget formula) ) ) ->
      Option.map
        (fun operands ->
          {
            arguments = returned_arguments @ operands;
            base = List.mapi (fun index _ -> Term.Parameter (offset + index)) operands;
            result;
          })
        (read_formula_arguments walker formula)
  | (Loop_of _ | Lambda_of _), _ -> Some { arguments = returned_arguments; base = []; result }

let budget_term walker clause site =
  let evaluate (formula : Mir.formula) =
    let defined =
      Context.define_clause_function walker.context ~path:clause.written_in
        ~substitution:clause.substitution formula
    in
    let extras =
      List.map
        (function
          | Written.Result_value -> Option.map (Model.of_term Model.exact) site.result
          | Visited_value ->
              Some (Model.of_term Model.exact (Term.Visited (find_visited_type formula)))
          | Callee_cost_term { callee = Function { path; _ }; _ } ->
              Some
                (Model.of_term Model.exact
                   (Term.counter
                      (Context.find_atom walker.context
                         (Own_bound { clause = clause.owner; callee = path }))))
          | Callee_cost_term { metric; callee } ->
              Times.of_term walker.context metric callee ~substitution:clause.substitution
                ~provided:(provided_named walker)
          | Callback_cost_term { metric; function_value } ->
              callback_atom walker clause formula metric function_value)
        defined.extras
    in
    if List.exists Option.is_none extras then None
    else
      Model.exact_value
        (Written.evaluate ~function_:defined.function_ ~base:site.base
           ~extras:(List.map Option.get extras))
  in
  match clause.shape with
  | Order budget | At_most budget | Exactly budget -> (
      match budget with
      | Fixed term -> Some term
      | Iterations ghost -> Some (Term.counter ghost)
      | Written_budget formula -> evaluate formula)

let goals walker clause ~origin ~adjustment ~returned =
  let coefficient monomial ghost =
    Term.add (Term.counter ghost)
      (match
         List.find_opt
           (fun (known, _) -> Model.compare_monomials known monomial = 0)
           (Model.list_terms adjustment)
       with
      | Some (_, term) -> term
      | None -> Term.zero)
  in
  let accounted =
    List.map (fun (monomial, ghost) -> (monomial, coefficient monomial ghost)) clause.accounts
  in
  let unaccounted =
    List.filter
      (fun (monomial, _) ->
        not
          (List.exists
             (fun (known, _) -> Model.compare_monomials known monomial = 0)
             clause.accounts))
      (Model.list_terms adjustment)
  in
  let all = accounted @ unaccounted in
  let constant_part =
    Term.sum
      (List.filter_map
         (fun (monomial, term) ->
           if Model.is_exact monomial then None else Some (Term.at_least_zero term))
         all)
  in
  let exact_part =
    Term.sum
      (List.filter_map
         (fun (monomial, term) -> if Model.is_exact monomial then Some term else None)
         all)
  in
  let check_of (written : Catalog.Ghost.generated_check) =
    match clause.goal_kind with
    | Written_clause -> written
    | Default_loop_clause -> Catalog.Ghost.Default_loop_clause_holds
    | Default_lambda_clause -> Default_lambda_clause_holds
  in
  match budget_site walker clause ~returned with
  | None -> [ fail ~origin clause Callee_cost_undefined ]
  | Some site -> (
      let assert_ check term =
        Ghosts.assert_ ~origin ~check:(check_of check) ~holds_when:clause.holds_when
          ~arguments:site.arguments term
      in
      match budget_term walker clause site with
      | None -> [ fail ~origin clause Callee_cost_undefined ]
      | Some budget -> (
          match clause.shape with
          | Order _ ->
              let bound = shape_of_cycle_member budget in
              [
                assert_ Constant_charges_fit (Term.Compare (Less_equal, constant_part, bound));
                assert_ All_charges_fit
                  (Term.Compare (Less_equal, Term.add constant_part exact_part, bound));
              ]
          | At_most _ ->
              [
                assert_ No_constant_charges (Term.Compare (Less_equal, constant_part, Term.zero));
                assert_ Exact_charges_fit (Term.Compare (Less_equal, exact_part, budget));
              ]
          | Exactly _ ->
              [
                assert_ No_constant_charges (Term.Compare (Less_equal, constant_part, Term.zero));
                assert_ Exact_charges_equal (Term.Compare (Equal, exact_part, budget));
              ]))

let loop_owner walker (loop : Mir.loop) =
  Model.Loop_of { definition = walker.context.definition; loop = loop.node }

let make_clause walker ~resource ~shape ~holds_when ~owner ~origin ~goal_kind ~is_amortized =
  {
    resource;
    shape;
    is_amortized;
    holds_when;
    owner;
    origin;
    written_in = walker.context.definition;
    substitution = Types.no_substitution;
    goal_kind;
    accounts = [];
  }

let list_loop_clauses walker (loop : Mir.loop) ~is_counted ~iterations =
  let written =
    List.filter_map
      (function
        | Mir.Cost (cost : Mir.cost) ->
            Some
              (make_clause walker ~resource:cost.resource
                 ~shape:
                   (match cost.bound with
                   | Order_of formula -> Order (Written_budget formula)
                   | At_most formula -> At_most (Written_budget formula)
                   | Exactly formula -> Exactly (Written_budget formula))
                 ~holds_when:cost.holds_when ~owner:(loop_owner walker loop) ~origin:cost.origin
                 ~goal_kind:Written_clause ~is_amortized:true)
        | Invariant _ | Decreases _ -> None)
      loop.clauses
  in
  let is_stated resource =
    List.exists (fun (clause : clause) -> clause.resource = resource) written
  in
  List.fold_left
    (fun (clauses, missing) (enclosing : clause) ->
      if is_stated enclosing.resource then (clauses, missing)
      else if not is_counted then (clauses, missing @ [ enclosing ])
      else
        let shape =
          match enclosing.shape with
          | Order _ -> Order (Iterations iterations)
          | At_most _ | Exactly _ -> Exactly (Fixed Term.zero)
        in
        if
          List.exists
            (fun (clause : clause) -> clause.resource = enclosing.resource && clause.shape = shape)
            clauses
        then (clauses, missing)
        else
          ( clauses
            @ [
                make_clause walker ~resource:enclosing.resource ~shape
                  ~holds_when:enclosing.holds_when ~owner:(loop_owner walker loop)
                  ~origin:loop.origin ~goal_kind:Default_loop_clause ~is_amortized:true;
              ],
            missing ))
    (written, []) walker.region.clauses

let provider_parts walker =
  List.filter_map
    (fun capability ->
      match find_provided walker capability with
      | Some _ -> None
      | None -> Some { value = None; provider = Some capability; type_ = Types.Integer })
    walker.capabilities

let changed_parts walker (blocks : Mir.block list) ~origin =
  let roots =
    List.sort_uniq Int.compare
      (List.filter_map
         (fun (changed : Mir.changed) ->
           match changed.place.root with
           | Local local -> Some local
           | Constant _ | Literal _ -> None)
         (Mir.list_changed_places ~list_modified:(fun _ _ -> None) blocks))
  in
  List.filter_map
    (fun local ->
      let type_ = walker.body.locals.(local).type_ in
      if Potentials.holds_potential walker.context type_ then
        Some { value = Some (use_local walker.body local origin); provider = None; type_ }
      else None)
    roots
  @ provider_parts walker

let declare_measurement walker ~origin parts =
  let charge, _, _ = measure_parts walker ~origin parts in
  List.map
    (fun (monomial, _) -> (monomial, Ghosts.declare_counter walker.context.ghosts ~origin))
    (Model.list_terms charge)

let assign_measurement walker ~origin ghosts parts =
  let charge, arguments, _ = measure_parts walker ~origin parts in
  List.map
    (fun (monomial, ghost) ->
      let term =
        match
          List.find_opt
            (fun (known, _) -> Model.compare_monomials known monomial = 0)
            (Model.list_terms charge)
        with
        | Some (_, term) -> term
        | None -> Term.zero
      in
      Ghosts.assign ~origin ghost ~arguments term)
    ghosts

let loop_adjustment (frame : loop_frame) =
  Model.plus (ghost_charge frame.measured) (Model.negate (ghost_charge frame.entry_potential))

let contains_cycle_call walker (blocks : Mir.block list) =
  let contains = ref false in
  List.iter
    (Mir.iter_run_block (fun (statement : Mir.statement) ->
         match statement.kind with
         | Basic (Call { call = { callee = { target = Function { path; _ }; _ }; _ }; _ }) ->
             if Context.is_in_cycle walker.context path then contains := true
         | _ -> ()))
    blocks;
  !contains

let loop_charge walker clause (frame : loop_frame) site =
  let budget =
    match (clause.shape, frame.count) with
    | Order (Iterations _), Some count -> Some (Term.counter count)
    | _ -> budget_term walker clause site
  in
  let refund = Model.negate (loop_adjustment frame) in
  match budget with
  | None -> Fails Callee_cost_undefined
  | Some budget -> (
      match clause.shape with
      | Order _ ->
          let shaped =
            if frame.is_in_cycle then
              Model.of_term (Model.of_constant Cycle_factor) (shape_of_cycle_member budget)
            else
              Model.plus
                (Model.of_term
                   (Model.of_constant (Factor clause.owner))
                   (Term.at_least_zero budget))
                (Model.of_term (Model.of_constant (Offset clause.owner)) Term.one)
          in
          Charged (Model.plus shaped refund)
      | At_most _ | Exactly _ -> Charged (Model.plus (Model.of_term Model.exact budget) refund))

let charge_loop_exit walker ~origin (frame : loop_frame) =
  match walker.region.enclosing with
  | None -> []
  | Some enclosing ->
      let enclosing_walker = { walker with region = enclosing } in
      List.concat_map
        (fun clause ->
          match
            List.find_opt
              (fun (loop_clause : clause) ->
                loop_clause.resource = clause.resource
                && ((not (is_exact_shape clause.shape)) || is_exact_shape loop_clause.shape))
              walker.region.clauses
          with
          | None ->
              apply enclosing_walker clause ~origin ~arguments:[] (Fails Loop_needs_cost_clause)
          | Some loop_clause -> (
              match budget_site walker loop_clause ~returned:None with
              | None ->
                  apply enclosing_walker clause ~origin ~arguments:[] (Fails Callee_cost_undefined)
              | Some site ->
                  apply enclosing_walker clause ~origin ~arguments:site.arguments
                    (loop_charge walker loop_clause frame site)))
        enclosing.clauses

let remeasure walker ~origin (frame : loop_frame) =
  assign_measurement walker ~origin frame.measured frame.parts

let loop_goal_statements walker ~origin (frame : loop_frame) =
  List.concat_map
    (fun clause -> goals walker clause ~origin ~adjustment:(loop_adjustment frame) ~returned:None)
    walker.region.clauses

let rec enclosing_loops walker =
  match walker.region.kind with
  | Loop_region frame ->
      (walker, frame)
      ::
      (match walker.region.enclosing with
      | Some enclosing -> enclosing_loops { walker with region = enclosing }
      | None -> [])
  | Definition_region | Lambda_region -> []

let rec function_walker walker =
  match (walker.region.kind, walker.region.enclosing) with
  | Loop_region _, Some enclosing -> function_walker { walker with region = enclosing }
  | _ -> walker

let twin clause = { clause with accounts = [] }

let transfer walker ~origin ~factor twins targets =
  List.concat
    (List.map2
       (fun twin_clause target ->
         List.map
           (fun (monomial, ghost) ->
             Ghosts.add_to ~origin
               (account walker.context target monomial)
               ~arguments:[]
               (Term.multiply factor (Term.counter ghost)))
           twin_clause.accounts)
       twins targets)

let zero_accounts ~origin clauses =
  List.concat_map
    (fun clause ->
      List.map
        (fun (_, ghost) -> Ghosts.assign ~origin ghost ~arguments:[] Term.zero)
        clause.accounts)
    clauses

let measured_invariants walker ~origin (frame : loop_frame) =
  let charge, arguments, _ = measure_parts walker ~origin frame.parts in
  List.map
    (fun (monomial, ghost) ->
      let term =
        match
          List.find_opt
            (fun (known, _) -> Model.compare_monomials known monomial = 0)
            (Model.list_terms charge)
        with
        | Some (_, term) -> term
        | None -> Term.zero
      in
      Ghosts.invariant ~origin ~check:Loop_clause_holds ~holds_when:[] ~arguments
        (Term.Compare (Equal, Term.counter ghost, term)))
    frame.measured

let goal_invariants walker ~origin (frame : loop_frame) =
  List.filter_map
    (fun (goal : Mir.statement) ->
      match goal.kind with
      | Basic (Ghost_assert { condition; arguments; reason; _ }) ->
          Some (Mir.Invariant { clause = condition; arguments; reason })
      | _ -> None)
    (loop_goal_statements walker ~origin frame)

let enter_loop walker ~(loop : Mir.loop) ~blocks ~is_counted ~count =
  let origin = loop.origin in
  let ghosts = walker.context.ghosts in
  let iterations = Ghosts.declare_counter ghosts ~origin in
  let broke = Ghosts.declare_counter ghosts ~origin in
  let clauses, missing = list_loop_clauses walker loop ~is_counted ~iterations in
  let parts = changed_parts walker blocks ~origin in
  let frame =
    {
      parts;
      entry_potential = declare_measurement walker ~origin parts;
      measured = declare_measurement walker ~origin parts;
      iterations;
      broke;
      count;
      is_in_cycle = contains_cycle_call walker blocks;
    }
  in
  ( { walker with region = { clauses; kind = Loop_region frame; enclosing = Some walker.region } },
    frame,
    missing )

let start_iteration inner ~origin (frame : loop_frame) =
  pay inner ~origin @ [ Ghosts.add_to ~origin frame.iterations ~arguments:[] Term.one ]

let map_choice_blocks map : Mir.choice -> Mir.choice = function
  | Conditional { condition; then_; else_ } ->
      Conditional { condition = map condition; then_ = map then_; else_ = map else_ }
  | Cases cases ->
      Cases
        (List.map
           (fun (case : Mir.case) ->
             {
               Mir.tests = map case.tests;
               guard = Option.map map case.guard;
               value = map case.value;
             })
           cases)
  | Connective { connective; left; right } ->
      Connective { connective; left = map left; right = map right }

let rec insert_exit_goals ~goals ~is_nested (block : Mir.block) : Mir.block =
  {
    block with
    statements = List.concat_map (insert_statement_goals ~goals ~is_nested) block.statements;
  }

and insert_statement_goals ~goals ~is_nested (statement : Mir.statement) : Mir.statement list =
  let inside = insert_exit_goals ~goals ~is_nested in
  let nested = insert_exit_goals ~goals ~is_nested:true in
  let rebuilt (kind : Mir.statement_kind) = [ { statement with kind } ] in
  match statement.kind with
  | Jump Break when not is_nested -> goals @ [ statement ]
  | Jump (Return _) -> goals @ [ statement ]
  | Choose { target; choice } ->
      rebuilt (Choose { target; choice = map_choice_blocks inside choice })
  | Fork { fork; concurrent; branches } ->
      rebuilt (Fork { fork; concurrent; branches = List.map inside branches })
  | Provide provide -> rebuilt (Provide { provide with body = inside provide.body })
  | Resume { winner; exits } ->
      rebuilt
        (Resume
           {
             winner;
             exits =
               List.map
                 (fun (exit_ : Mir.early_exit) -> { exit_ with resumed = inside exit_.resumed })
                 exits;
           })
  | While loop ->
      rebuilt
        (While
           {
             loop with
             condition = nested loop.condition;
             body = nested loop.body;
             failed = (nested { statements = loop.failed; value = None }).statements;
           })
  | For loop -> rebuilt (For { loop with bindings = nested loop.bindings; body = nested loop.body })
  | Basic _ | Assert_by_bit_vector _ | Yield _
  | Jump (Break | Continue | Cancel _ | Unreachable | Written_unreachable | Todo) ->
      [ statement ]

let finish_loop walker inner ~(statement : Mir.statement) ~(loop : Mir.loop) (frame : loop_frame)
    ~missing ~before_loop ~rebuilt =
  let origin = loop.origin in
  let loop =
    {
      loop with
      clauses =
        loop.clauses @ measured_invariants inner ~origin frame @ goal_invariants inner ~origin frame;
    }
  in
  let exit_goals =
    insert_exit_goals ~goals:(loop_goal_statements inner ~origin frame) ~is_nested:false
  in
  let kind : Mir.statement_kind = rebuilt ~exit_goals loop in
  List.map (fun clause -> fail ~origin clause Loop_needs_cost_clause) missing
  @ zero_accounts ~origin inner.region.clauses
  @ [
      Ghosts.assign ~origin frame.iterations ~arguments:[] Term.zero;
      Ghosts.assign ~origin frame.broke ~arguments:[] Term.zero;
    ]
  @ before_loop
  @ assign_measurement walker ~origin frame.entry_potential frame.parts
  @ assign_measurement walker ~origin frame.measured frame.parts
  @ [ { statement with kind } ]
  @ charge_loop_exit inner ~origin frame

let rec instrument_block walker (block : Mir.block) : Mir.block =
  { block with statements = List.concat_map (instrument_statement walker) block.statements }

and instrument_choice walker : Mir.choice -> Mir.choice = function
  | Conditional { condition; then_; else_ } ->
      Conditional
        {
          condition = instrument_block walker condition;
          then_ = instrument_block walker then_;
          else_ = instrument_block walker else_;
        }
  | Cases cases ->
      Cases
        (List.map
           (fun (case : Mir.case) ->
             {
               Mir.tests = instrument_block walker case.tests;
               guard = Option.map (instrument_block walker) case.guard;
               value = instrument_block walker case.value;
             })
           cases)
  | Connective { connective; left; right } ->
      Connective
        { connective; left = instrument_block walker left; right = instrument_block walker right }

and instrument_statement walker (statement : Mir.statement) : Mir.statement list =
  let origin = statement.origin in
  match statement.kind with
  | Basic (Assign { value; _ }) -> charge_rvalue walker ~origin value @ [ statement ]
  | Basic (Call { destination; call }) ->
      let before, after = charge_call walker call ~destination in
      before @ [ statement ] @ after
  | Basic (Lend { part; call }) ->
      let before, after = charge_call walker call ~destination:(Some (make_place part)) in
      before @ [ statement ] @ after
  | Basic
      ( Live _ | Dead _ | Assert _ | Echo _ | Loan_start _ | Loan_end _ | Ghost_assert _
      | Ghost_assign _ | Ghost_choose _ | Proof _ | Evaluated_assert _ )
  | Assert_by_bit_vector _ | Yield _
  | Jump (Cancel _ | Unreachable | Written_unreachable | Todo) ->
      [ statement ]
  | Choose { target; choice } ->
      [ { statement with kind = Choose { target; choice = instrument_choice walker choice } } ]
  | Fork { fork; concurrent; branches } ->
      [
        {
          statement with
          kind = Fork { fork; concurrent; branches = List.map (instrument_block walker) branches };
        };
      ]
  | Provide { target; provided; can_use_tasks; body } ->
      let walker =
        {
          walker with
          provided =
            List.concat_map
              (fun (provided : Mir.provided) ->
                List.map (fun capability -> (capability, provided.value)) provided.provides)
              provided
            @ walker.provided;
        }
      in
      [
        {
          statement with
          kind = Provide { target; provided; can_use_tasks; body = instrument_block walker body };
        };
      ]
  | Resume { winner; exits } ->
      [
        {
          statement with
          kind =
            Resume
              {
                winner;
                exits =
                  List.map
                    (fun (exit_ : Mir.early_exit) ->
                      { exit_ with resumed = instrument_block walker exit_.resumed })
                    exits;
              };
        };
      ]
  | Jump (Return returned) -> leave_for_return walker ~origin ~returned @ [ statement ]
  | Jump Break -> (
      match walker.region.kind with
      | Loop_region frame ->
          remeasure walker ~origin frame
          @ [ Ghosts.assign ~origin frame.broke ~arguments:[] Term.one; statement ]
      | Definition_region | Lambda_region -> [ statement ])
  | Jump Continue -> (
      match walker.region.kind with
      | Loop_region frame -> remeasure walker ~origin frame @ [ statement ]
      | Definition_region | Lambda_region -> [ statement ])
  | While { loop; condition; body; failed; compared } ->
      instrument_while walker statement ~loop ~condition ~body ~failed ~compared
  | For { loop; iteration; part; elements; bindings; body } ->
      instrument_for walker statement ~loop ~iteration ~part ~elements ~bindings ~body

and leave_for_return walker ~origin ~returned =
  let loops = enclosing_loops walker in
  let exits =
    List.concat_map
      (fun (at_loop, frame) ->
        remeasure at_loop ~origin frame @ charge_loop_exit at_loop ~origin frame)
      loops
  in
  exits @ return_goals (function_walker walker) ~origin ~returned

and return_goals walker ~origin ~returned =
  let exit_measurement =
    match walker.boundary with
    | Some boundary ->
        let parts =
          List.map
            (fun local ->
              {
                value = Some (use_local walker.body local origin);
                provider = None;
                type_ = walker.body.locals.(local).type_;
              })
            boundary.mutated
          @ Option.to_list
              (Option.map
                 (fun operand ->
                   {
                     value = Some (Ghosts.read_operand operand);
                     provider = None;
                     type_ = Mir.extract_operand_type operand;
                   })
                 returned)
          @ provider_parts walker
        in
        assign_measurement walker ~origin boundary.exit parts
    | None -> []
  in
  let adjustment_for clause =
    match (walker.boundary, clause.resource) with
    | Some boundary, Metric Time ->
        let change =
          Model.plus (ghost_charge boundary.exit) (Model.negate (ghost_charge boundary.entry))
        in
        if clause.is_amortized then change else Model.map_coefficients Term.at_least_zero change
    | _ -> Model.nothing
  in
  exit_measurement
  @ List.concat_map
      (fun clause -> goals walker clause ~origin ~adjustment:(adjustment_for clause) ~returned)
      walker.region.clauses

and instrument_while walker statement ~loop ~condition ~body ~failed ~compared =
  let origin = loop.origin in
  let inner, frame, missing =
    enter_loop walker ~loop ~blocks:[ condition; body ] ~is_counted:false ~count:None
  in
  let loop_twins = List.map twin inner.region.clauses in
  let enclosing_twins = List.map twin walker.region.clauses in
  let testing =
    { inner with region = { inner.region with clauses = loop_twins @ enclosing_twins } }
  in
  let condition = instrument_block testing condition in
  let condition =
    {
      condition with
      statements = zero_accounts ~origin (loop_twins @ enclosing_twins) @ condition.statements;
    }
  in
  let body = instrument_block inner body in
  let body =
    {
      body with
      statements =
        transfer inner ~origin ~factor:Term.one loop_twins inner.region.clauses
        @ start_iteration inner ~origin frame
        @ body.statements @ remeasure inner ~origin frame;
    }
  in
  let failed =
    transfer walker ~origin ~factor:Term.one enclosing_twins walker.region.clauses
    @ List.concat_map (instrument_statement walker) failed
  in
  finish_loop walker inner ~statement ~loop frame ~missing ~before_loop:[]
    ~rebuilt:(fun ~exit_goals loop ->
      While { loop; condition = exit_goals condition; body = exit_goals body; failed; compared })

and instrument_for walker statement ~loop ~iteration ~part ~elements ~bindings ~body =
  let origin = loop.origin in
  let count = Ghosts.declare_counter walker.context.ghosts ~origin in
  let counting, elements =
    match (iteration, elements) with
    | Mir.Range { start; stop; inclusive }, _ ->
        let size = Term.subtract (Term.Parameter 1) (Term.Parameter 0) in
        ( [
            Ghosts.assign ~origin count
              ~arguments:[ Ghosts.read_operand start; Ghosts.read_operand stop ]
              (Term.at_least_zero (if inclusive then Term.add size Term.one else size));
          ],
          elements )
    | Pull _, Some (elements : Mir.elements) ->
        let counted = instrument_block walker elements.count in
        let captured =
          match counted.value with
          | Some value ->
              [
                Ghosts.assign ~origin count
                  ~arguments:[ Ghosts.read_operand value ]
                  (Term.Parameter 0);
              ]
          | None -> []
        in
        ( [],
          Some { elements with count = { counted with statements = counted.statements @ captured } }
        )
    | Pull _, None -> ([], None)
  in
  let is_counted =
    match (iteration, elements) with Range _, _ | Pull _, Some _ -> true | Pull _, None -> false
  in
  let inner, frame, missing =
    enter_loop walker ~loop ~blocks:[ bindings; body ] ~is_counted
      ~count:(if is_counted then Some count else None)
  in
  let next_twins = List.map twin walker.region.clauses in
  let next_call =
    match iteration with
    | Pull { cursor; next; next_origin } ->
        let cursor_type =
          match cursor.root with
          | Local local -> walker.body.locals.(local).type_
          | Constant _ | Literal _ -> Types.Integer
        in
        Some
          ({
             callee = next;
             arguments =
               [
                 {
                   mode = Mut;
                   value = Use { place = cursor; type_ = cursor_type; origin = next_origin };
                   function_ = None;
                   is_lent_capture = false;
                 };
               ];
             node = Term.node_of_origin next_origin;
             origin = next_origin;
           }
            : Mir.call)
    | Range _ -> None
  in
  let charge_next walker =
    match next_call with
    | Some call ->
        let before, after = charge_call ~pulled_from:frame walker call ~destination:None in
        before @ after
    | None -> []
  in
  let final_next =
    charge_next { walker with region = { walker.region with clauses = next_twins } }
  in
  let bindings = instrument_block inner bindings in
  let body = instrument_block inner body in
  let bindings =
    {
      bindings with
      statements = start_iteration inner ~origin frame @ charge_next inner @ bindings.statements;
    }
  in
  let body = { body with statements = body.statements @ remeasure inner ~origin frame } in
  let after_loop =
    zero_accounts ~origin next_twins @ final_next
    @ transfer walker ~origin
        ~factor:(Term.subtract Term.one (Term.counter frame.broke))
        next_twins walker.region.clauses
  in
  finish_loop walker inner ~statement ~loop frame ~missing ~before_loop:counting
    ~rebuilt:(fun ~exit_goals loop ->
      For
        { loop; iteration; part; elements; bindings = exit_goals bindings; body = exit_goals body })
  @ match next_call with Some _ -> after_loop | None -> []

let declare_entry_value (context : Context.t) (body : Mir.body) local =
  let info = body.locals.(local) in
  Term.Ghost
    {
      ghost =
        Ghosts.declare context.ghosts ~type_:info.type_
          ~initial:
            {
              parameters = [ 0 ];
              locals = [| info |];
              value =
                {
                  statements = [];
                  value =
                    Some (Use { place = make_place 0; type_ = info.type_; origin = info.origin });
                };
              type_ = info.type_;
              origin = info.origin;
              lambdas = [||];
              holds_when = [];
            };
      type_ = info.type_;
    }

let shape_of_written : Mir.bound -> shape = function
  | Order_of formula -> Order (Written_budget formula)
  | At_most formula -> At_most (Written_budget formula)
  | Exactly formula -> Exactly (Written_budget formula)

let definition_clauses (context : Context.t) =
  List.map
    (fun (written : Callees.clause) ->
      {
        resource = written.cost.resource;
        shape = shape_of_written written.cost.bound;
        is_amortized = written.cost.amortized;
        holds_when = written.cost.holds_when;
        owner = written.owner;
        origin = written.cost.origin;
        written_in = written.written_in;
        substitution = written.substitution;
        goal_kind = Written_clause;
        accounts = [];
      })
    (Callees.list_clauses context.lookups context.definition ~substitution:Types.no_substitution)

let parameter_mode (body : Mir.body) local : Language.Mode.t =
  match body.locals.(local).kind with
  | Source { mode; _ } -> mode
  | Lent mode -> mode
  | Temporary -> Read

let instrument_body walker (body : Mir.body) ~entry =
  let origin =
    match body.code.statements with first :: _ -> first.origin | [] -> walker.context.origin
  in
  let instrumented = instrument_block walker body.code in
  let end_goals = return_goals walker ~origin ~returned:body.code.value in
  {
    body with
    code =
      {
        instrumented with
        statements = entry () @ pay walker ~origin @ instrumented.statements @ end_goals;
      };
  }

type lambda_site = { function_type : Types.function_type; site : Source.origin }

let list_lambda_sites (code : Mir.t) =
  let sites = ref [] in
  let visit (body : Mir.body) =
    Mir.iter_run_block
      (fun (statement : Mir.statement) ->
        match statement.kind with
        | Basic (Call { call; _ } | Lend { call; _ }) ->
            List.iter
              (fun (argument : Mir.argument) ->
                match argument.function_ with
                | Some
                    (Lambda_expression
                       { body = lambda; type_ = Types.Function function_type; origin }) ->
                    sites := (lambda, { function_type; site = origin }) :: !sites
                | _ -> ())
              call.arguments
        | Basic
            (Assign
               {
                 target = { root = Local local; projections = [] };
                 value = Lambda { body = lambda; _ };
               }) -> (
            match body.locals.(local).type_ with
            | Types.Function function_type ->
                sites := (lambda, { function_type; site = statement.origin }) :: !sites
            | _ -> ())
        | _ -> ())
      body.code
  in
  visit code.body;
  Array.iter visit code.lambdas;
  List.rev !sites

let resource_of_stated : Types.resource -> Core.resource = function
  | Metric metric -> Metric metric
  | Calls { capability; method_ = None } -> Calls (Capability capability)
  | Calls { capability; method_ = Some name } -> Calls (Capability_method (capability, name))

let shape_of_stated : Types.cost_bound -> shape = function
  | Order_of -> Order (Fixed Term.one)
  | No_more_than limit -> At_most (Fixed (Term.Integer limit))
  | Exactly_cost limit -> Exactly (Fixed (Term.Integer limit))

let lambda_clauses walker ~lambda (function_type : Types.function_type) ~origin =
  let owner = Model.Lambda_of { definition = walker.context.definition; body = lambda } in
  let make ~resource ~shape ~holds_when ~goal_kind ~is_amortized =
    make_clause walker ~resource ~shape ~holds_when ~owner ~origin ~goal_kind ~is_amortized
  in
  let stated =
    List.fold_left
      (fun clauses (cost : Types.cost) ->
        let resource = resource_of_stated cost.resource and shape = shape_of_stated cost.bound in
        if
          List.exists
            (fun (known : clause) ->
              known.resource = resource && known.shape = shape
              && known.is_amortized = cost.amortized)
            clauses
        then clauses
        else
          clauses
          @ [
              make ~resource ~shape ~holds_when:[] ~goal_kind:Written_clause
                ~is_amortized:cost.amortized;
            ])
      [] function_type.costs
  in
  let defaults =
    List.fold_left
      (fun clauses (enclosing : clause) ->
        let shape =
          match enclosing.shape with
          | Order _ -> Order (Fixed Term.one)
          | At_most _ | Exactly _ -> Exactly (Fixed Term.zero)
        in
        match enclosing.resource with
        | Calls _ -> clauses
        | Metric _
          when List.exists
                 (fun (known : clause) -> known.resource = enclosing.resource)
                 (stated @ clauses) ->
            clauses
        | Metric _ ->
            clauses
            @ [
                make ~resource:enclosing.resource ~shape ~holds_when:enclosing.holds_when
                  ~goal_kind:Default_lambda_clause ~is_amortized:false;
              ])
      [] walker.region.clauses
  in
  stated @ defaults

let make_boundary walker (body : Mir.body) ~origin =
  let mutated =
    List.filter (fun local -> parameter_mode body local = Mut) (body.parameters @ body.captures)
  in
  let consumed = List.filter (fun local -> parameter_mode body local = Own) body.parameters in
  let parts =
    List.map
      (fun local ->
        {
          value = Some (use_local body local origin);
          provider = None;
          type_ = body.locals.(local).type_;
        })
      (mutated @ consumed)
    @ provider_parts walker
  in
  let charge, _, _ = measure_parts walker ~origin parts in
  if Model.list_terms charge = [] then (None, [])
  else
    let boundary =
      {
        entry = declare_measurement walker ~origin parts;
        exit = declare_measurement walker ~origin parts;
        mutated;
      }
    in
    (Some boundary, assign_measurement walker ~origin boundary.entry parts)

let instrument_lambda walker ~lambda { function_type; site } (body : Mir.body) =
  match lambda_clauses walker ~lambda function_type ~origin:site with
  | [] -> body
  | clauses ->
      let lambda_walker =
        {
          walker with
          body;
          region = { clauses; kind = Lambda_region; enclosing = None };
          entry_values = [];
          boundary = None;
          provided = [];
          capabilities = list_capabilities function_type.uses;
        }
      in
      let boundary, measure_entry = make_boundary lambda_walker body ~origin:site in
      instrument_body { lambda_walker with boundary } body ~entry:(fun () -> measure_entry)

let seed_count =
  let modulus = Z.of_string "2305843009213693951" in
  Z.mul modulus (Z.mul modulus modulus)

let names_seed (formula : Mir.formula) =
  let names = ref false in
  Mir.iter_formula
    (fun (statement : Mir.statement) ->
      match statement.kind with
      | Basic (Call { call = { callee = { target = Function { path; _ }; _ }; _ }; _ })
        when Well_known.is Run_seed path ->
          names := true
      | _ -> ())
    formula;
  !names

let expected_check walker ~(owner : Model.owner) (expected : Mir.cost) =
  let origin = expected.origin in
  let failure =
    [
      Ghosts.assert_ ~origin ~check:Expected_bound_averages ~holds_when:expected.holds_when
        ~arguments:[] (Term.Boolean false);
    ]
  in
  let atom_read atom : Mir.rvalue = Specification (Ghost (Context.find_atom walker.context atom)) in
  let replace (formula : Mir.formula) : Written.extra -> Mir.rvalue option = function
    | Callee_cost_term { callee = Function { path; _ }; _ } ->
        Some (atom_read (Own_bound { clause = owner; callee = path }))
    | Callee_cost_term { metric; callee = Trait_method { trait; name; self_type; _ } } ->
        Some
          (atom_read
             (Bound_method
                { self_type; method_ = Path.Method { owner = trait.trait; name }; metric }))
    | Callee_cost_term { metric; callee = Capability_method { capability; name } } ->
        Some (atom_read (Provider_method { capability; method_ = name; metric }))
    | Callback_cost_term
        { metric; function_value = Use { place = { root = Local local; projections = [] }; _ } } ->
        Option.map
          (fun parameter -> atom_read (Function_value { parameter; metric }))
          (List.find_index (Int.equal local) formula.parameters)
    | Callee_cost_term { callee = Intrinsic _ | Indirect _; _ }
    | Callback_cost_term _ | Result_value | Visited_value ->
        None
  in
  let plain_clauses =
    List.filter
      (fun clause ->
        clause.resource = expected.resource
        && clause.is_amortized = expected.amortized
        && match clause.shape with Order (Written_budget _) -> true | _ -> false)
      walker.region.clauses
  in
  let plain_growth clause =
    match clause.shape with Order (Written_budget formula) -> Some formula | _ -> None
  in
  let plain =
    match
      List.find_opt
        (fun clause -> Option.fold ~none:false ~some:names_seed (plain_growth clause))
        plain_clauses
    with
    | Some clause -> Some clause
    | None -> List.nth_opt plain_clauses 0
  in
  match (expected.bound, Option.bind plain plain_growth) with
  | Order_of averaged, Some growth -> (
      let total = Ghosts.declare_counter walker.context.ghosts ~origin in
      let summed =
        Option.bind
          (Written.substitute growth (replace growth))
          (fun growth ->
            Written.extend growth ~type_:Types.Integer (fun ~compute value ->
                compute Types.Integer (Specification (Seed_total value))))
      in
      let compared =
        Option.bind
          (Written.substitute averaged (replace averaged))
          (fun averaged ->
            Written.extend averaged ~type_:Types.bool (fun ~compute value ->
                let scaled =
                  compute Types.Integer
                    (Operation
                       {
                         operation = Multiply;
                         type_arguments = [ Type Types.Integer ];
                         operands =
                           [
                             value; Immediate { value = Integer seed_count; type_ = Types.Integer };
                           ];
                       })
                in
                let read_total = compute Types.Integer (Specification (Ghost total)) in
                compute Types.bool
                  (Compare { comparison = Less_equal; left = read_total; right = scaled })))
      in
      match (summed, compared) with
      | Some summed, Some compared ->
          [
            ({
               kind = Basic (Ghost_assign { ghost = total; value = summed; arguments = [] });
               origin;
             }
              : Mir.statement);
            {
              kind =
                Basic
                  (Ghost_assert
                     {
                       condition = { compared with holds_when = expected.holds_when };
                       by_bit_vector = false;
                       arguments = [];
                       reason = Generated { origin; check = Expected_bound_averages };
                     });
              origin;
            };
          ]
      | _ -> failure)
  | _ -> failure

let definition_capabilities (lookups : Context.lookups) definition =
  match Interface.Impls.read_signature lookups.interface definition with
  | Some signature -> list_capabilities signature.uses
  | None -> []

let instrument (lookups : Context.lookups) ~definition (code : Mir.t) =
  let written = Callees.list_clauses lookups definition ~substitution:Types.no_substitution in
  let lambda_sites = list_lambda_sites code in
  let origin =
    match
      ( written,
        List.find_opt (fun (_, { function_type; _ }) -> function_type.costs <> []) lambda_sites )
    with
    | first :: _, _ -> Some first.cost.origin
    | [], Some (_, { site; _ }) -> Some site
    | [], None -> None
  in
  match origin with
  | None -> code
  | Some origin ->
      let ghosts = Ghosts.create code in
      let context = Context.create lookups ~definition ~ghosts ~origin in
      let walker =
        {
          context;
          definition_body = code.body;
          lambdas = code.lambdas;
          body = code.body;
          region =
            { clauses = definition_clauses context; kind = Definition_region; enclosing = None };
          provided = [];
          entry_values = List.map (declare_entry_value context code.body) code.body.parameters;
          boundary = None;
          capabilities = definition_capabilities lookups definition;
        }
      in
      let boundary, measure_entry =
        match written with [] -> (None, []) | _ :: _ -> make_boundary walker code.body ~origin
      in
      let walker = { walker with boundary } in
      let lambdas =
        Array.mapi
          (fun lambda (body : Mir.body) ->
            match List.assoc_opt lambda lambda_sites with
            | Some site -> instrument_lambda walker ~lambda site body
            | None -> body)
          code.lambdas
      in
      let expected_checks =
        match written with
        | first :: _ ->
            List.concat_map
              (expected_check walker ~owner:first.owner)
              (Callees.list_expected lookups definition)
        | [] -> []
      in
      let body =
        instrument_body walker code.body ~entry:(fun () ->
            context.entry @ expected_checks @ measure_entry)
      in
      Ghosts.finish ghosts { code with body; lambdas }
