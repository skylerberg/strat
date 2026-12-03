type budget =
  | Written_budget of Mir.formula
  | Fixed of Term.t
  | Loop_potential of { formula : Mir.formula; entry : int; exit : int option; scale : int option }
  | Remaining of { count : int; iterations : int; scale : int }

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
  mutable atoms : int list;
}

type part = Value of Mir.operand | Provider of Path.t

type loop_frame = {
  parts : part list;
  entry_potential : (Model.monomial * int) list;
  measured : (Model.monomial * int) list;
  iterations : int;
  broke : int;
  is_in_cycle : bool;
  defined_at_entry : Mir.Bound.t;
  at_body : Mir.Bound.t;
  range_start : Mir.operand option;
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
  bound : Mir.Bound.t;
}

type selection = Charged of Model.charge | Fails of Catalog.Ghost.generated_check
type invocation = { call : Mir.call; values : Term.t list; result : Term.t option }
type call_site = After_call | After_pull of loop_frame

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
  Ghosts.assert_ ~origin ~check ~holds_when:clause.holds_when (Term.Boolean false)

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

let list_charged_atoms (context : Context.t) charge =
  let atoms =
    List.filter_map
      (fun ((atom : Model.atom), ghost) ->
        match atom with Provider_potential _ -> None | _ -> Some ghost)
      context.atoms
  in
  List.filter
    (fun ghost -> List.mem ghost atoms)
    (List.concat_map (fun (_, term) -> Term.list_ghosts term) (Model.list_terms charge))

let add_atoms clause atoms = clause.atoms <- List.sort_uniq Int.compare (atoms @ clause.atoms)

let apply walker clause ~origin selection =
  match selection with
  | Charged charge when names_a_constant_chosen_later walker.context charge ->
      [ fail ~origin clause Cycle_of_constants ]
  | Charged charge ->
      add_atoms clause (list_charged_atoms walker.context charge);
      let terms = Model.list_terms charge in
      Context.list_choices walker.context ~origin
        (List.sort_uniq Int.compare
           (List.concat_map (fun (_, term) -> Term.list_ghosts term) terms))
      @ List.map
          (fun (monomial, coefficient) ->
            Context.note_literals walker.context coefficient;
            Ghosts.add_to ~origin (account walker.context clause monomial) coefficient)
          terms
  | Fails check -> [ fail ~origin clause check ]

let emit walker ~origin selections =
  List.concat_map (fun (clause, selection) -> apply walker clause ~origin selection) selections

let select_region walker select =
  List.map (fun clause -> (clause, select clause)) walker.region.clauses

let charge_region walker ~origin select = emit walker ~origin (select_region walker select)

let map_selection transform = function
  | Charged charge -> Charged (Model.map_coefficients transform charge)
  | Fails check -> Fails check

let list_selection_priors = function
  | Charged charge ->
      List.concat_map (fun (_, term) -> Term.list_priors term) (Model.list_terms charge)
  | Fails _ -> []

let charge_steps walker ~origin ~metric amount =
  charge_region walker ~origin (fun clause ->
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
  Ghosts.choose ~origin ghost
    ~condition:(Term.Compare (Greater_equal, Term.counter ghost, Term.zero))
    ~witness:Term.zero ~check:Assertion

let list_capabilities (uses : Types.capability_set) =
  List.filter_map
    (function Types.Capability path -> Some path | _ -> None)
    (Types.list_capabilities uses)

let measure walker ~read parts =
  List.fold_left
    (fun total part ->
      Model.plus total
        (match part with
        | Value operand ->
            Potentials.potential_of walker.context
              (Mir.extract_operand_type operand)
              (read (Term.Read operand))
        | Provider capability ->
            Model.of_term Model.exact
              (read (Term.counter (provider_ghost walker.context capability)))))
    Model.nothing parts

let find_coefficient charge monomial =
  match
    List.find_opt
      (fun (known, _) -> Model.compare_monomials known monomial = 0)
      (Model.list_terms charge)
  with
  | Some (_, term) -> term
  | None -> Term.zero

let ghost_charge ghosts =
  List.fold_left
    (fun total (monomial, ghost) -> Model.plus total (Model.of_term monomial (Term.counter ghost)))
    Model.nothing ghosts

let is_same_prior (left : Term.t) (right : Term.t) =
  match (left, right) with
  | Read left, Read right -> Term.is_same_read left right
  | Ghost left, Ghost right -> left.ghost = right.ghost
  | (Read _ | Ghost _), _ -> false
  | _ ->
      Compiler_bug.raise_bug ~stage:"cost_bounds"
        "a value from before a call is neither an operand nor a ghost"

let is_unchanged_by_calls : Term.t -> bool = function
  | Read (Immediate _ | Use { place = { root = Constant _ | Literal _; _ }; _ }) -> true
  | _ -> false

let snapshot_priors walker ~origin selections =
  let priors =
    List.fold_left
      (fun known prior ->
        if is_unchanged_by_calls prior || List.exists (is_same_prior prior) known then known
        else known @ [ prior ])
      []
      (List.concat_map (fun (_, selection) -> list_selection_priors selection) selections)
  in
  let snapshots =
    List.map
      (fun prior ->
        (prior, Ghosts.declare_snapshot walker.context.ghosts ~type_:(Term.type_of prior)))
      priors
  in
  let resolve prior =
    if is_unchanged_by_calls prior then prior
    else
      match List.find_opt (fun (known, _) -> is_same_prior known prior) snapshots with
      | Some (_, ghost) -> Term.Ghost { ghost; type_ = Term.type_of prior }
      | None ->
          Compiler_bug.raise_bug ~stage:"cost_bounds" "a charge's earlier value has no snapshot"
  in
  ( List.map (fun (prior, ghost) -> Ghosts.assign ~origin ghost prior) snapshots,
    List.map
      (fun (clause, selection) -> (clause, map_selection (Term.map_priors resolve) selection))
      selections )

let resolve_site ~site walker ~origin selections =
  match site with
  | After_call -> snapshot_priors walker ~origin selections
  | After_pull _ ->
      ( [],
        List.map
          (fun (clause, selection) ->
            ( clause,
              if list_selection_priors selection = [] then selection
              else Fails Callee_cost_undefined ))
          selections )

let evaluate_written walker ~path ~substitution formula ~base ~resolve_extra =
  let defined = Context.define_clause_function walker.context ~path ~substitution formula in
  let extras = List.map resolve_extra defined.extras in
  if List.exists Option.is_none extras then None
  else Some (Written.evaluate defined ~base ~extras:(List.map Option.get extras))

let find_held_local (body : Mir.body) held =
  let sources = ref [] in
  Mir.iter_run_statements
    (fun (statement : Mir.statement) ->
      match statement.kind with
      | Basic (Assign { target = { root = Local target; projections = [] }; value })
        when target = held ->
          let source =
            match value with
            | Operand
                ( Use { place = { root = Local source; projections = [] }; _ }
                | Borrow { place = { root = Local source; projections = [] }; _ }
                | Take { place = { root = Local source; projections = [] }; _ } ) ->
                Some source
            | _ -> None
          in
          sources := source :: !sources
      | _ -> ())
    body.statements;
  match !sources with [ source ] -> source | _ -> None

let rec find_definition_parameter walker local =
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
      | Temporary | Lent _ ->
          Option.bind (find_held_local walker.body local) (find_definition_parameter walker))

let function_value_charge walker metric (operand : Mir.operand) =
  match operand with
  | Use { place = { root = Local local; projections = [] }; _ }
  | Borrow { place = { root = Local local; projections = [] }; _ }
  | Take { place = { root = Local local; projections = [] }; _ } ->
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
    atoms = [];
  }

let rec function_walker walker =
  match (walker.region.kind, walker.region.enclosing) with
  | Loop_region _, Some enclosing -> function_walker { walker with region = enclosing }
  | _ -> walker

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
          | At_most _ -> At_most (Fixed Term.zero)
          | Exactly _ -> Exactly (Fixed Term.zero)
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

let passed_function_charge walker metric (argument : Mir.argument) =
  match argument.function_ with
  | Some (Lambda_expression { body; type_ = Types.Function function_type; origin }) -> (
      let definition_walker = function_walker walker in
      let is_defined_here clause =
        match (clause.goal_kind, definition_walker.region.kind) with
        | Written_clause, _ | Default_lambda_clause, Definition_region -> true
        | Default_lambda_clause, (Lambda_region | Loop_region _) | Default_loop_clause, _ -> false
      in
      match
        List.find_opt
          (fun clause ->
            clause.resource = Core.Metric metric
            && (not clause.is_amortized) && is_defined_here clause)
          (lambda_clauses definition_walker ~lambda:body function_type ~origin)
      with
      | Some { shape = At_most (Fixed limit) | Exactly (Fixed limit); _ } ->
          Some (Model.of_term Model.exact limit)
      | Some _ | None ->
          Some
            (Model.domination_constant (Lambda_of { definition = walker.context.definition; body }))
      )
  | Some (Lambda_expression { body; _ }) ->
      Some (Model.domination_constant (Lambda_of { definition = walker.context.definition; body }))
  | Some (Function_reference { path; _ }) ->
      Times.of_named walker.context
        (Callees.resolve_named walker.context.lookups path
           { type_arguments = []; capability_arguments = [] }
           ~fixed:Types.no_substitution)
        metric
  | None -> function_value_charge walker metric argument.value

let resolve_callee_extra walker ~(invocation : invocation) ~(formula : Mir.formula) ~substitution =
  function
  | Written.Result_value -> Option.map (Model.of_term Model.exact) invocation.result
  | Visited_value -> None
  | Callee_cost_term { metric; callee } ->
      Times.of_term walker.context metric callee ~substitution ~provided:(provided_named walker)
  | Callback_cost_term { metric; function_value } -> (
      match function_value with
      | Use { place = { root = Local local; projections = [] }; _ } -> (
          match List.find_index (Int.equal local) formula.parameters with
          | Some position ->
              Option.bind
                (List.nth_opt invocation.call.arguments position)
                (passed_function_charge walker metric)
          | None -> None)
      | _ -> None)

let growth_value charge = Model.exact_value charge

let refund_potential clause ~is_amortized ~before_after charge =
  match (clause.resource, before_after) with
  | Metric Time, Some change when is_amortized -> Model.plus charge (Model.negate change)
  | Metric Time, _ | (Metric (Allocations | Allocated_bytes) | Calls _), _ -> charge

let evaluate_at walker (candidate : Callees.clause) invocation formula =
  evaluate_written walker ~path:candidate.written_in ~substitution:candidate.substitution formula
    ~base:invocation.values
    ~resolve_extra:
      (resolve_callee_extra walker ~invocation ~formula ~substitution:candidate.substitution)

let charge_at_most walker clause bound =
  match clause.shape with
  | Order _ | At_most _ -> Charged bound
  | Exactly _ -> (
      match Model.exact_value bound with
      | Some limit ->
          Charged
            (Model.of_term Model.exact (Term.counter (Context.choose_charge walker.context limit)))
      | None -> Fails No_constant_charges)

let charge_of_bound walker (clause : clause) (candidate : Callees.clause) invocation ~before_after =
  let evaluate = evaluate_at walker candidate invocation in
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
  | At_most limit, _ -> (
      match evaluate limit with
      | Some limit -> charge_at_most walker clause limit
      | None -> Fails Callee_cost_undefined)
  | Exactly limit, _ -> (
      match evaluate limit with Some limit -> Charged limit | None -> Fails Callee_cost_undefined)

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

let find_term_callee (context : Context.t) ~substitution callee =
  Callees.find_named_path context.lookups (Times.substitute_target substitution callee)

let callee_mentions_time_of walker clause path =
  match clause.shape with
  | Order (Written_budget formula | Loop_potential { formula; _ })
  | At_most (Written_budget formula | Loop_potential { formula; _ })
  | Exactly (Written_budget formula | Loop_potential { formula; _ }) ->
      List.exists
        (function
          | Written.Callee_cost_term { callee; _ } ->
              Option.equal Path.equal
                (find_term_callee walker.context ~substitution:clause.substitution callee)
                (Some path)
          | _ -> false)
        (Written.parameterize formula).extras
  | _ -> false

let charge_own_bound walker clause path =
  match metric_of clause with
  | Some metric ->
      Charged
        (Model.of_term Model.exact
           (Term.counter
              (Context.find_atom walker.context
                 (Own_bound { clause = clause.owner; callee = path; metric }))))
  | None -> Fails Call_has_no_bound

let order_factor = Term.integer 131072
let offset_at_depth depth = Term.integer (1 lsl max 0 (16 - depth))
let order_shape ~offset budget = Term.add (Term.multiply order_factor budget) offset

let shape_of_cycle_member growth =
  order_shape ~offset:(offset_at_depth 0) (Term.at_least_zero growth)

let select_by_bounds walker clause (named : Callees.named) invocation ~before_after =
  let candidates = list_candidates walker clause named in
  let charge candidate = charge_of_bound walker clause candidate invocation ~before_after in
  let growth (candidate : Callees.clause) =
    let formula =
      match candidate.cost.bound with
      | Order_of formula | At_most formula | Exactly formula -> formula
    in
    Option.bind (evaluate_at walker candidate invocation formula) growth_value
  in
  select_least candidates ~charge ~growth

let states_limit clause (candidate : Callees.clause) =
  matches_resource clause candidate
  && match candidate.cost.bound with At_most _ | Exactly _ -> true | Order_of _ -> false

let select_for_named walker clause (named : Callees.named) invocation ~before_after =
  if Context.is_in_cycle walker.context named.path then
    let limits = List.filter (states_limit clause) named.clauses in
    let order_clauses =
      List.filter
        (fun (candidate : Callees.clause) ->
          matches_resource clause candidate
          && match candidate.cost.bound with Order_of _ -> true | At_most _ | Exactly _ -> false)
        named.clauses
    in
    let matching =
      match
        List.find_opt
          (fun (candidate : Callees.clause) -> candidate.cost.amortized = clause.is_amortized)
          order_clauses
      with
      | Some candidate -> Some candidate
      | None -> List.nth_opt order_clauses 0
    in
    match (walker.region.kind, limits, matching) with
    | Lambda_region, _, _ -> Fails Cycle_of_constants
    | _, _ :: _, _ ->
        select_by_bounds walker clause { named with clauses = limits } invocation ~before_after
    | _, [], Some candidate -> (
        let growth =
          match candidate.cost.bound with
          | Order_of growth -> evaluate_at walker candidate invocation growth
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
    | _, [], None -> Fails Call_has_no_bound
  else if callee_mentions_time_of walker clause named.path then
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
                   (Own_bound { clause = clause.owner; callee = named.path; metric }))
            in
            Charged
              (refund_potential clause ~is_amortized:candidate.cost.amortized ~before_after
                 (Model.of_term Model.exact atom))
        | None -> Fails Call_has_no_bound)
    | None -> Fails Call_has_no_bound
  else select_by_bounds walker clause named invocation ~before_after

let read_result walker (place : Mir.place) ~origin : Mir.operand =
  match place with
  | { root = Local local; projections = [] } ->
      Use { place; type_ = walker.body.locals.(local).type_; origin }
  | _ -> Compiler_bug.raise_bug ~stage:"cost_bounds" "a call's destination is not a whole local"

let invocation_of walker (call : Mir.call) ~destination =
  {
    call;
    values =
      List.map
        (fun (argument : Mir.argument) ->
          let value = Term.Read (Ghosts.read_operand argument.value) in
          match argument.mode with Read -> value | Mut | Own -> Term.Prior value)
        call.arguments;
    result =
      Option.map (fun place -> Term.Read (read_result walker place ~origin:call.origin)) destination;
  }

let provider_part walker capability =
  match find_provided walker capability with
  | Some (_, value) -> Value (Ghosts.read_operand value)
  | None -> Provider capability

let boundary_parts walker (call : Mir.call) ~destination =
  let changed mode =
    List.filter_map
      (fun (argument : Mir.argument) ->
        if List.mem argument.mode mode then Some (Value (Ghosts.read_operand argument.value))
        else None)
      call.arguments
  in
  let providers = List.map (provider_part walker) (list_capabilities call.callee.uses) in
  ( changed [ Mut; Own ] @ providers,
    changed [ Mut ] @ providers
    @ Option.to_list
        (Option.map (fun place -> Value (read_result walker place ~origin:call.origin)) destination)
  )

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

let method_uses_capability (context : Context.t) ~owner ~name capability =
  match Interface.Impls.read_signature context.lookups.interface (Path.Method { owner; name }) with
  | Some signature -> uses_capability signature.uses capability
  | None -> false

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

let select_calls_bound walker clause (named : Callees.named) invocation ~receives =
  let candidates =
    List.filter
      (fun (candidate : Callees.clause) ->
        match candidate.cost.resource with Calls target -> receives target | Metric _ -> false)
      named.clauses
  in
  match candidates with
  | [] -> Fails Untracked_call
  | _ ->
      select_least candidates
        ~charge:(fun candidate ->
          charge_of_bound walker clause candidate invocation ~before_after:None)
        ~growth:(fun _ -> None)

let select_calls walker clause (target : Core.calls_target) invocation =
  let call = invocation.call in
  let direct = if is_call_of_target walker target call then Term.one else Term.zero in
  let is_through_unknown_value =
    match (target, call.callee.target) with
    | Function_parameter _, Indirect operand -> (
        match operand with
        | Use { place = { root = Local local; projections = [] }; _ }
        | Borrow { place = { root = Local local; projections = [] }; _ }
        | Take { place = { root = Local local; projections = [] }; _ } ->
            Option.is_none (find_definition_parameter walker local)
        | Use _ | Borrow _ | Take _ | Immediate _ -> true)
    | _ -> false
  in
  let reach =
    match (target, Callees.resolve walker.context.lookups call.callee.target) with
    | Function_parameter _, _ when is_through_unknown_value -> Fails Unknown_function_value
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
                      select_calls_bound walker clause named invocation ~receives:(function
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
        let provider_uses_capability used =
          match find_provided walker used with
          | Some (provided, _) -> impl_uses_capability walker.context provided.impl capability
          | None -> false
        in
        let reaches_through_callee =
          match resolved with
          | Provider_method { capability = called; name } when not (Path.equal called capability)
            -> (
              match find_provided walker called with
              | Some (provided, _) -> impl_uses_capability walker.context provided.impl capability
              | None -> method_uses_capability walker.context ~owner:called ~name capability)
          | _ -> false
        in
        let reaches_through_provider =
          List.exists
            (fun used -> (not (Path.equal used capability)) && provider_uses_capability used)
            (list_capabilities call.callee.uses)
        in
        if reaches_through_callee || reaches_through_provider then Fails Untracked_call
        else if not (uses_capability call.callee.uses capability) then Charged Model.nothing
        else
          match (find_provided walker capability, resolved) with
          | Some (provided, _), _ ->
              if impl_uses_capability walker.context provided.impl capability then
                Fails Untracked_call
              else Charged Model.nothing
          | None, Named named ->
              select_calls_bound walker clause named invocation ~receives:(function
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

let fixes_cost : Types.cost_bound -> bool = function
  | Exactly_cost _ -> true
  | No_more_than limit -> Z.equal limit Z.zero
  | Order_of -> false

let select_indirect walker clause operand =
  let is_equality = match clause.shape with Exactly _ -> true | Order _ | At_most _ -> false in
  match (metric_of clause, Mir.extract_operand_type operand) with
  | Some metric, Types.Function function_type -> (
      match
        List.find_opt
          (fun (cost : Types.cost) ->
            cost.resource = Metric metric && not (cost.amortized || cost.expected))
          function_type.costs
      with
      | Some { bound = (Exactly_cost limit | No_more_than limit) as bound; _ }
        when fixes_cost bound || not is_equality ->
          Charged (Model.of_term Model.exact (Term.Integer limit))
      | (Some _ | None) when is_equality -> Fails Upper_bound_only
      | Some _ | None -> (
          match function_value_charge walker metric operand with
          | Some charge -> Charged charge
          | None -> Fails Unknown_function_value))
  | None, _ -> Charged Model.nothing
  | Some _, _ -> Fails Unknown_function_value

let read_storage operation element value =
  Term.Intrinsic
    {
      operation = Buffer operation;
      type_arguments = [ Type element ];
      arguments = [ value ];
      type_ = Types.make_builtin UInt64;
    }

let select_intrinsic clause operation (values : Term.t list) =
  let cost = Intrinsic.classify_cost operation in
  match metric_of clause with
  | Some Time -> (
      match cost.time with
      | Constant_time -> Charged Model.nothing
      | Linear_in position -> (
          match List.nth_opt values position with
          | Some value -> (
              match Term.type_of value with
              | Types.Named { arguments = [ Type element ]; _ } ->
                  Charged (Model.of_term Model.exact (read_storage Storage_length element value))
              | _ -> Fails Unbounded_intrinsic)
          | None -> Fails Unbounded_intrinsic)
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
  if Types.equal (Types.strip_view (Mir.extract_operand_type argument.value)) self_type then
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

let copies_plainly walker ty = Types.is_view ty || is_plain walker ty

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

type collection_block = Heap_block of { capacity : Term.t } | Inline_block
type collection = { element : Types.ty; length : Term.t; block : collection_block }

let call_well_known method_ ~type_arguments value =
  Term.Function_call
    {
      path = Well_known.make_method_path method_;
      instantiation = { type_arguments; capability_arguments = [] };
      arguments = [ value ];
      type_ = Types.make_builtin UInt64;
    }

let find_collection (copied_type : Types.ty) value =
  match Types.strip_view copied_type with
  | Named { path; arguments = [ Type element ] }
    when Well_known.find_builtin_type path = Some Storage ->
      Some
        {
          element;
          length = read_storage Storage_length element value;
          block = Heap_block { capacity = read_storage Storage_capacity element value };
        }
  | Named { path; arguments = [ Type element; Value (Known size) ] }
    when Well_known.find_builtin_type path = Some Array ->
      Some { element; length = Term.Integer size; block = Inline_block }
  | Named { path; arguments = [ Type element ] as type_arguments } when Well_known.is List path ->
      Some
        {
          element;
          length = call_well_known List_length ~type_arguments value;
          block = Heap_block { capacity = call_well_known List_capacity ~type_arguments value };
        }
  | Named { path; arguments = [] } when Well_known.is String path ->
      Some
        {
          element = Types.make_builtin UInt8;
          length = call_well_known String_length ~type_arguments:[] value;
          block = Heap_block { capacity = call_well_known String_capacity ~type_arguments:[] value };
        }
  | _ -> None

let select_collection_copy walker clause collection =
  let element_copy metric =
    if copies_plainly walker collection.element then Some Model.nothing
    else
      Times.of_term walker.context metric (copy_target collection.element)
        ~substitution:Types.no_substitution ~provided:(provided_named walker)
  in
  let per_element per_element = Model.scale collection.length per_element in
  let exact term = Model.of_term Model.exact term in
  match metric_of clause with
  | None -> Charged Model.nothing
  | Some metric -> (
      match (element_copy metric, metric, collection.block, clause.shape) with
      | None, _, _, _ -> Fails Call_has_no_bound
      | Some copy, Time, _, _ ->
          charge_at_most walker clause
            (Model.plus (exact Term.one) (per_element (Model.plus (exact Term.one) copy)))
      | Some copy, Allocations, Heap_block _, _ ->
          charge_at_most walker clause (Model.plus (exact Term.one) (per_element copy))
      | Some copy, (Allocations | Allocated_bytes), Inline_block, _ ->
          charge_at_most walker clause (per_element copy)
      | Some copy, Allocated_bytes, Heap_block { capacity }, Order _ ->
          Charged (Model.plus (exact capacity) (per_element copy))
      | Some _, Allocated_bytes, Heap_block _, (At_most _ | Exactly _) -> Fails Unknown_block_size)

let rec select_call_at ~expanding walker clause invocation ~before_after =
  match Callees.resolve walker.context.lookups invocation.call.callee.target with
  | Named named -> select_for_named walker clause named invocation ~before_after
  | By_fields { derived = Some path; _ } when callee_mentions_time_of walker clause path ->
      charge_own_bound walker clause path
  | By_fields { trait; name; self_type; _ } ->
      select_by_fields ~expanding walker clause invocation ~trait ~name ~self_type
  | Bound_method { self_type; declared } -> (
      match List.filter (states_limit clause) declared.clauses with
      | [] ->
          select_atom walker clause (fun metric ->
              Bound_method { self_type; method_ = declared.path; metric })
      | limits ->
          select_by_bounds walker clause { declared with clauses = limits } invocation ~before_after
      )
  | Provider_method { capability; name } -> (
      match provided_named walker capability name with
      | Some named -> select_for_named walker clause named invocation ~before_after
      | None ->
          select_atom walker clause (fun metric ->
              Provider_method { capability; method_ = name; metric }))
  | Function_value operand -> select_indirect walker clause operand
  | Intrinsic operation -> select_intrinsic clause operation invocation.values

and select_by_fields ~expanding walker clause invocation ~trait ~name ~self_type =
  let call = invocation.call in
  let is_copy = Well_known.is Copyable trait.trait in
  let step =
    match metric_of clause with
    | Some Time -> Model.of_term Model.exact Term.one
    | _ -> Model.nothing
  in
  let written_default ~variant (field : Types.field) =
    match self_type with
    | Named { path; _ } when Well_known.is Default trait.trait -> (
        match Mir.read_defaults walker.context.lookups.mir path with
        | Some { form = defaults; _ } ->
            List.find_opt
              (fun (default : Mir.code Mir.default) ->
                default.variant = variant && String.equal default.name field.field_name)
              defaults
        | None -> None)
    | _ -> None
  in
  let default_charge (default : Mir.code Mir.default) =
    let body = default.value.tree.body in
    let evaluating =
      { walker with body; lambdas = default.value.tree.lambdas; bound = Mir.Bound.at_entry body }
    in
    match
      select_pure_items
        (list_pure_charges evaluating ~is_conditional:false
           { statements = body.statements; value = None })
        ~start:Model.nothing clause
    with
    | Charged charge
      when List.exists (fun (_, term) -> Term.reads (fun _ -> true) term) (Model.list_terms charge)
      ->
        Fails Call_has_no_bound
    | selection -> selection
  in
  let field_charge ~variant projection project_term (field : Types.field) =
    match written_default ~variant field with
    | Some default -> default_charge default
    | None -> (
        let projected =
          List.map (project_argument ~self_type projection field.field_type) call.arguments
        in
        let values =
          List.map2
            (fun (_, is_projected) value ->
              if is_projected then project_term value field else value)
            projected invocation.values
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
        match (is_copy, projected, values) with
        | true, [ (argument, _) ], [ value ] ->
            select_copy ~expanding:(self_type :: expanding) walker clause ~origin:call.origin
              ~copied_type:field.field_type argument.value value
        | true, _, _ -> Fails Call_has_no_bound
        | false, _, _ ->
            select_call_at ~expanding:(self_type :: expanding) walker clause
              { call = field_call; values; result = None }
              ~before_after:None)
  in
  let charge_fields ~start ~variant projection project_term fields =
    List.fold_left
      (fun total field ->
        match (total, field_charge ~variant (projection field) project_term field) with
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
  let self_value =
    List.find_map
      (fun ((argument : Mir.argument), value) ->
        if Types.equal (Types.strip_view (Mir.extract_operand_type argument.value)) self_type then
          Some value
        else None)
      (List.combine call.arguments invocation.values)
  in
  if List.exists (Types.equal self_type) expanding then Fails Call_has_no_bound
  else
    match if is_copy then Option.bind self_value (find_collection self_type) else None with
    | Some collection -> select_collection_copy walker clause collection
    | None -> (
        match Types.find_builtin self_type with
        | Some builtin when Language.Builtin_type.is_scalar builtin -> Charged step
        | Some _ -> Fails Call_has_no_bound
        | None -> (
            match self_type with
            | Named { path; _ } when not (Context.has_readable_fields walker.context path) ->
                Fails Call_has_no_bound
            | Named { path; arguments } -> (
                match Interface.Definition.find_interface walker.context.lookups.interface path with
                | Some (Type_interface type_interface) -> (
                    match (type_interface.shape, self_value) with
                    | Record _, _ -> (
                        match Types.instantiate_fields type_interface arguments with
                        | Some fields ->
                            charge_fields ~start:(Charged step) ~variant:None
                              (fun (field : Types.field) -> Mir.Field field.field_name)
                              (fun value (field : Types.field) ->
                                Term.Field
                                  { value; field = field.field_name; type_ = field.field_type })
                              fields
                        | None -> Fails Call_has_no_bound)
                    | Sum _, Some self_value -> (
                        match Types.instantiate_variants type_interface arguments with
                        | Some variants ->
                            List.fold_right
                              (fun (variant : Types.variant) otherwise ->
                                let charge =
                                  charge_fields ~start:(variant_start variant)
                                    ~variant:(Some variant.variant_name)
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
                                              { value = self_value; variant = variant.variant_name })
                                         charge otherwise))
                              variants (Charged step)
                        | None -> Fails Call_has_no_bound)
                    | (Sum _ | Todo_type | Builtin_type _), _ -> Fails Call_has_no_bound)
                | Some _ | None -> Fails Call_has_no_bound)
            | _ -> Fails Call_has_no_bound))

and select_copy ~expanding walker clause ~origin ~copied_type (operand : Mir.operand) value =
  match operand with
  | Use { place = { root = Literal { value = literal; _ }; projections = [] }; _ }
  | Borrow { place = { root = Literal { value = literal; _ }; projections = [] }; _ } ->
      select_literal_copy clause literal
  | _ when copies_plainly walker copied_type -> Charged Model.nothing
  | _ -> (
      match (find_collection copied_type value, clause.resource) with
      | _, Calls _ -> Charged Model.nothing
      | Some collection, Metric _ -> select_collection_copy walker clause collection
      | None, Metric _ ->
          select_call_at ~expanding walker clause
            {
              call =
                {
                  callee = { target = copy_target copied_type; uses = Types.no_capabilities };
                  arguments =
                    [ { mode = Read; value = operand; function_ = None; is_lent_capture = false } ];
                  origin;
                };
              values = [ value ];
              result = None;
            }
            ~before_after:None)

and named_callee walker (call : Mir.call) =
  match Callees.resolve walker.context.lookups call.callee.target with
  | Named named -> Some named
  | Provider_method { capability; name } -> provided_named walker capability name
  | Bound_method _ | By_fields _ | Function_value _ | Intrinsic _ -> None

and potential_change ~site walker (call : Mir.call) ~destination =
  let change =
    match site with
    | After_call ->
        let before, after = boundary_parts walker call ~destination in
        Model.plus
          (measure walker ~read:Fun.id after)
          (Model.negate (measure walker ~read:(fun term -> Term.Prior term) before))
    | After_pull frame ->
        Model.plus
          (measure walker ~read:Fun.id frame.parts)
          (Model.negate (ghost_charge frame.measured))
  in
  if Model.list_terms change = [] then None else Some change

and select_invocation walker clause invocation ~before_after =
  match clause.resource with
  | Metric _ -> select_call_at ~expanding:[] walker clause invocation ~before_after
  | Calls target -> select_calls walker clause target invocation

and reprovide walker ~origin (call : Mir.call) =
  let called =
    match call.callee.target with Capability_method { capability; _ } -> [ capability ] | _ -> []
  in
  List.filter_map
    (fun capability ->
      match find_provided walker capability with
      | Some _ -> None
      | None -> Some (rechoose_provider walker ~origin capability))
    (List.sort_uniq Path.compare (called @ list_capabilities call.callee.uses))

and charge_call ~site walker (call : Mir.call) ~destination =
  let origin = call.origin in
  let invocation = invocation_of walker call ~destination in
  let before_after =
    match named_callee walker call with
    | Some _ -> potential_change ~site walker call ~destination
    | None -> None
  in
  let snapshots, selections =
    resolve_site ~site walker ~origin
      (select_region walker (fun clause -> select_invocation walker clause invocation ~before_after))
  in
  (snapshots, reprovide walker ~origin call @ emit walker ~origin selections)

and read_value operand = Term.Read (Ghosts.read_operand operand)

and call_charge walker (call : Mir.call) ~destination clause =
  map_selection (Term.map_priors Fun.id)
    (select_invocation walker clause (invocation_of walker call ~destination) ~before_after:None)

and operand_local : Mir.operand -> int option = function
  | Use { place = { root = Local local; _ }; _ }
  | Borrow { place = { root = Local local; _ }; _ }
  | Take { place = { root = Local local; _ }; _ } ->
      Some local
  | Use _ | Borrow _ | Take _ | Immediate _ -> None

and copy_result_type walker (target : Mir.place) (operand : Mir.operand) =
  match target with
  | { root = Local local; projections = [] } -> walker.body.locals.(local).type_
  | _ -> Types.strip_view (Mir.extract_operand_type operand)

and rvalue_charge walker ~origin ~(target : Mir.place) (rvalue : Mir.rvalue) =
  match rvalue with
  | Construct { variant; type_; _ } when is_indirect_variant walker.context type_ variant ->
      Some select_block_allocation
  | Operation { operation; operands; _ } ->
      Some (fun clause -> select_intrinsic clause (Scalar operation) (List.map read_value operands))
  | Copy operand ->
      Some
        (fun clause ->
          select_copy ~expanding:[] walker clause ~origin
            ~copied_type:(copy_result_type walker target operand)
            operand (read_value operand))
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
  | Basic (Call { call; destination }) -> [ (call_charge walker call ~destination, is_conditional) ]
  | Basic (Lend { call; part }) ->
      [ (call_charge walker call ~destination:(Some (make_place part)), is_conditional) ]
  | Basic (Assign { target; value }) ->
      List.map
        (fun select -> (select, is_conditional))
        (Option.to_list (rvalue_charge walker ~origin:statement.origin ~target value))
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
         (Mir.list_changed_places
            ~list_modified:(fun _ _ -> None)
            (List.concat_map (fun (block : Mir.block) -> block.statements) blocks))
  in
  let items = List.concat_map (list_pure_charges walker ~is_conditional:false) blocks in
  let size = Term.subtract (read_value stop) (read_value start) in
  let count = Term.at_least_zero (if inclusive then Term.add size Term.one else size) in
  let varies =
    Term.reads (fun operand ->
        match operand_local operand with Some local -> List.mem local assigned | None -> false)
  in
  fun clause ->
    let step =
      match metric_of clause with
      | Some Time -> Model.of_term Model.exact Term.one
      | _ -> Model.nothing
    in
    match select_pure_items items ~start:step clause with
    | Charged charge when List.exists (fun (_, term) -> varies term) (Model.list_terms charge) ->
        Fails Quantifier_cost_varies
    | Charged charge -> Charged (Model.scale count charge)
    | Fails check -> Fails check

and select_pure_items items ~start clause =
  List.fold_left
    (fun total (select, is_conditional) ->
      match (total, select clause) with
      | Fails _, _ -> total
      | _, Fails check -> Fails check
      | Charged sum, Charged charge ->
          if
            is_conditional
            && Model.list_terms charge <> []
            && match clause.shape with Exactly _ -> true | Order _ | At_most _ -> false
          then Fails Exact_charges_equal
          else Charged (Model.plus sum charge))
    (Charged start) items

let charge_rvalue walker ~origin ~target (rvalue : Mir.rvalue) =
  match rvalue_charge walker ~origin ~target rvalue with
  | Some select -> charge_region walker ~origin select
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

type visited_value = No_visited | Visited_at_head | Empty_visited

let read_formula_arguments walker (formula : Mir.formula) ~read =
  let values =
    List.map
      (fun parameter ->
        match formula.locals.(parameter).kind with
        | Source { local = source; _ } -> Option.bind (find_source_local walker.body source) read
        | Temporary | Lent _ -> None)
      formula.parameters
  in
  if List.exists Option.is_none values then None else Some (List.map Option.get values)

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

let visited_term (formula : Mir.formula) = function
  | No_visited -> None
  | Visited_at_head -> Some (Term.Visited (find_visited_type formula))
  | Empty_visited -> (
      match find_visited_type formula with
      | Named { arguments = [ Type element ]; _ } -> Some (Term.Empty_sequence element)
      | _ -> None)

let evaluate_clause walker clause (formula : Mir.formula) ~base ~result ~visited =
  let defined =
    Context.define_clause_function walker.context ~path:clause.written_in
      ~substitution:clause.substitution formula
  in
  let extras =
    List.map
      (function
        | Written.Result_value -> Option.map (Model.of_term Model.exact) result
        | Visited_value -> Option.map (Model.of_term Model.exact) (visited_term formula visited)
        | Callee_cost_term { metric; callee } -> (
            match find_term_callee walker.context ~substitution:clause.substitution callee with
            | Some path ->
                Some
                  (Model.of_term Model.exact
                     (Term.counter
                        (Context.find_atom walker.context
                           (Own_bound { clause = clause.owner; callee = path; metric }))))
            | None ->
                Times.of_term walker.context metric callee ~substitution:clause.substitution
                  ~provided:(provided_named walker))
        | Callback_cost_term { metric; function_value } ->
            callback_atom walker clause formula metric function_value)
      defined.extras
  in
  if List.exists Option.is_none extras then None
  else Model.exact_value (Written.evaluate defined ~base ~extras:(List.map Option.get extras))

let budget_of clause =
  match clause.shape with Order budget | At_most budget | Exactly budget -> budget

let budget_at_return walker clause ~returned =
  let limit =
    match budget_of clause with
    | Fixed term -> Some term
    | Written_budget formula ->
        evaluate_clause walker clause formula ~base:walker.entry_values
          ~result:(Option.map read_value returned) ~visited:No_visited
    | Loop_potential _ | Remaining _ ->
        Compiler_bug.raise_bug ~stage:"cost_bounds" "a loop's clause evaluated at a return"
  in
  match clause.shape with
  | Order _ -> Option.map Term.at_least_zero limit
  | At_most _ | Exactly _ -> limit

let read_bound walker ~(origin : Source.origin) is_bound local =
  if is_bound local then Some (Term.Read (use_local walker.body local origin)) else None

let is_bound_at_head (frame : loop_frame) local = Mir.Bound.is_bound frame.at_body local

let potential_where walker clause (formula : Mir.formula) ~read ~visited =
  Option.bind (read_formula_arguments walker formula ~read) (fun base ->
      evaluate_clause walker clause formula ~base ~result:None ~visited)

let scaled clause term =
  match budget_of clause with
  | Loop_potential { scale = Some scale; _ } | Remaining { scale; _ } ->
      Term.multiply term (Term.counter scale)
  | Loop_potential { scale = None; _ } | Fixed _ | Written_budget _ -> term

let scaled_potential walker clause formula ~read ~visited =
  Option.map (scaled clause) (potential_where walker clause formula ~read ~visited)

let head_potential walker clause (frame : loop_frame) (formula : Mir.formula) =
  scaled_potential walker clause formula ~visited:Visited_at_head
    ~read:(read_bound walker ~origin:formula.origin (is_bound_at_head frame))

let defined_potential walker clause (frame : loop_frame) (formula : Mir.formula) =
  scaled_potential walker clause formula ~visited:No_visited
    ~read:(read_bound walker ~origin:formula.origin (Mir.Bound.is_bound frame.defined_at_entry))

let entry_potential walker clause (frame : loop_frame) (formula : Mir.formula) =
  scaled_potential walker clause formula ~visited:Empty_visited ~read:(fun local ->
      match
        read_bound walker ~origin:formula.origin (Mir.Bound.is_bound frame.defined_at_entry) local
      with
      | Some value -> Some value
      | None -> (
          match frame.range_start with
          | Some start when Mir.Bound.is_bound frame.at_body local -> Some (read_value start)
          | Some _ | None -> None))

let entry_value clause =
  match budget_of clause with
  | Loop_potential { entry; _ } -> Term.counter entry
  | Remaining { count; _ } -> scaled clause (Term.counter count)
  | Fixed term -> term
  | Written_budget _ ->
      Compiler_bug.raise_bug ~stage:"cost_bounds" "a definition's clause read as a loop's"

let exit_value clause =
  match budget_of clause with
  | Loop_potential { exit = Some ghost; _ } -> Term.counter ghost
  | Loop_potential { exit = None; _ } | Remaining _ -> Term.zero
  | Fixed term -> term
  | Written_budget _ ->
      Compiler_bug.raise_bug ~stage:"cost_bounds" "a definition's clause read as a loop's"

let is_refundable clause =
  match budget_of clause with
  | Loop_potential { exit = Some _; _ } -> true
  | Loop_potential { exit = None; _ } | Remaining _ | Fixed _ | Written_budget _ -> false

let unspent clause ~potential =
  if is_refundable clause then Term.subtract (entry_value clause) potential
  else Term.subtract (Term.at_least_zero (entry_value clause)) (Term.at_least_zero potential)

let available_at_head walker clause (frame : loop_frame) =
  match budget_of clause with
  | Remaining { iterations; _ } -> Some (scaled clause (Term.counter iterations))
  | Loop_potential { formula; _ } ->
      Option.map
        (fun potential -> unspent clause ~potential)
        (head_potential walker clause frame formula)
  | Fixed _ -> Some (unspent clause ~potential:(exit_value clause))
  | Written_budget _ ->
      Compiler_bug.raise_bug ~stage:"cost_bounds" "a definition's clause read as a loop's"

let available_at_exit clause =
  match budget_of clause with
  | Remaining { iterations; _ } -> scaled clause (Term.counter iterations)
  | Loop_potential _ | Fixed _ | Written_budget _ -> unspent clause ~potential:(exit_value clause)

let rec loop_depth region =
  match (region.kind, region.enclosing) with
  | Loop_region _, Some enclosing -> 1 + loop_depth enclosing
  | Loop_region _, None -> 1
  | (Definition_region | Lambda_region), _ -> 0

let budget_scale walker ~is_cycle_member =
  if is_cycle_member then Term.one else Term.counter (Context.find_scale walker.context)

let goal_statements clause ~origin ~adjustment ~available ~scale ~offset =
  let coefficient monomial ghost =
    Term.add (Term.counter ghost) (find_coefficient adjustment monomial)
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
  let assert_ check term =
    Ghosts.assert_ ~origin ~check:(check_of check) ~holds_when:clause.holds_when term
  in
  match (available, clause.shape) with
  | None, _ -> [ fail ~origin clause Callee_cost_undefined ]
  | Some available, Order _ ->
      let bound = Term.multiply scale (order_shape ~offset available) in
      [
        assert_ All_charges_fit
          (Term.Compare (Less_equal, Term.add constant_part (Term.at_least_zero exact_part), bound));
      ]
  | Some available, At_most _ ->
      [
        assert_ No_constant_charges (Term.Compare (Less_equal, constant_part, Term.zero));
        assert_ Exact_charges_fit (Term.Compare (Less_equal, exact_part, available));
      ]
  | Some available, Exactly _ ->
      [
        assert_ No_constant_charges (Term.Compare (Less_equal, constant_part, Term.zero));
        assert_ Exact_charges_equal (Term.Compare (Equal, exact_part, available));
      ]

let loop_owner walker (loop : Mir.loop) =
  Model.Loop_of { definition = walker.context.definition; loop = loop.node }

let potential_clause walker (loop : Mir.loop) ~resource ~shape_of ~holds_when ~origin ~goal_kind
    ~(formula : Mir.formula) ~scale =
  let ghosts = walker.context.ghosts in
  let entry = Ghosts.declare_counter ghosts ~origin in
  let with_exit exit = shape_of (Loop_potential { formula; entry; exit; scale }) in
  let clause =
    make_clause walker ~resource ~shape:(with_exit None) ~holds_when ~owner:(loop_owner walker loop)
      ~origin ~goal_kind ~is_amortized:true
  in
  let is_refundable =
    Option.is_some
      (potential_where walker clause formula ~visited:No_visited
         ~read:(read_bound walker ~origin:formula.origin (Mir.Bound.is_bound walker.bound)))
  in
  if is_refundable then
    { clause with shape = with_exit (Some (Ghosts.declare_counter ghosts ~origin)) }
  else clause

let written_loop_clause walker (loop : Mir.loop) (cost : Mir.cost) =
  let formula, shape_of =
    match cost.bound with
    | Order_of formula -> (formula, fun budget -> Order budget)
    | At_most formula -> (formula, fun budget -> At_most budget)
    | Exactly formula -> (formula, fun budget -> Exactly budget)
  in
  potential_clause walker loop ~resource:cost.resource ~shape_of ~holds_when:cost.holds_when
    ~origin:cost.origin ~goal_kind:Written_clause ~formula ~scale:None

let find_measure walker (loop : Mir.loop) (enclosing : clause) =
  match
    List.find_map (function Mir.Decreases measures -> Some measures | _ -> None) loop.clauses
  with
  | Some [ (measure : Mir.formula) ]
    when (measure.type_ = Types.Integer || Types.is_integer_type measure.type_)
         && Context.decide walker.context ~assuming:enclosing.holds_when measure.holds_when ->
      Some measure
  | Some _ | None -> None

let is_order_shape = function Order _ -> true | At_most _ | Exactly _ -> false

let default_loop_clause walker (loop : Mir.loop) (enclosing : clause) ~count ~iterations =
  let ghosts = walker.context.ghosts in
  let make shape =
    Some
      (make_clause walker ~resource:enclosing.resource ~shape ~holds_when:enclosing.holds_when
         ~owner:(loop_owner walker loop) ~origin:loop.origin ~goal_kind:Default_loop_clause
         ~is_amortized:true)
  in
  match (enclosing.shape, count) with
  | At_most _, _ -> make (At_most (Fixed Term.zero))
  | Exactly _, _ -> make (Exactly (Fixed Term.zero))
  | Order _, Some count ->
      make
        (Order
           (Remaining
              { count; iterations; scale = Ghosts.declare_counter ghosts ~origin:loop.origin }))
  | Order _, None -> (
      match find_measure walker loop enclosing with
      | Some formula ->
          Some
            (potential_clause walker loop ~resource:enclosing.resource
               ~shape_of:(fun budget -> Order budget)
               ~holds_when:enclosing.holds_when ~origin:loop.origin ~goal_kind:Default_loop_clause
               ~formula
               ~scale:(Some (Ghosts.declare_counter ghosts ~origin:loop.origin)))
      | None -> None)

let list_loop_clauses walker (loop : Mir.loop) ~count ~iterations =
  let written =
    List.filter_map
      (function
        | Mir.Cost (cost : Mir.cost) -> Some (written_loop_clause walker loop cost)
        | Invariant _ | Decreases _ -> None)
      loop.clauses
  in
  List.fold_left
    (fun (clauses, missing) (enclosing : clause) ->
      let is_stated =
        List.exists
          (fun (clause : clause) ->
            clause.resource = enclosing.resource
            && (clause.goal_kind = Written_clause
               || is_order_shape clause.shape = is_order_shape enclosing.shape))
          clauses
      in
      if is_stated then (clauses, missing)
      else
        match default_loop_clause walker loop enclosing ~count ~iterations with
        | Some clause -> (clauses @ [ clause ], missing)
        | None -> (clauses, missing @ [ enclosing ]))
    (written, []) walker.region.clauses

let provider_parts walker =
  List.filter_map
    (fun capability ->
      match find_provided walker capability with
      | Some _ -> None
      | None -> Some (Provider capability))
    walker.capabilities

let list_changed_locals (blocks : Mir.block list) =
  List.filter_map
    (fun (changed : Mir.changed) ->
      match changed.place.root with Local local -> Some local | Constant _ | Literal _ -> None)
    (Mir.list_changed_places
       ~list_modified:(fun _ _ -> None)
       (List.concat_map (fun (block : Mir.block) -> block.statements) blocks))

let changed_parts walker (blocks : Mir.block list) ~cursor ~origin =
  List.filter_map
    (fun local ->
      let type_ = walker.body.locals.(local).type_ in
      if Mir.Bound.is_bound walker.bound local && Potentials.holds_potential walker.context type_
      then Some (Value (use_local walker.body local origin))
      else None)
    (List.sort_uniq Int.compare (Option.to_list cursor @ list_changed_locals blocks))
  @ provider_parts walker

let declare_measurement walker ~origin parts =
  List.map
    (fun (monomial, _) -> (monomial, Ghosts.declare_counter walker.context.ghosts ~origin))
    (Model.list_terms (measure walker ~read:Fun.id parts))

let assign_measurement walker ~origin ghosts parts =
  let charge = measure walker ~read:Fun.id parts in
  List.map
    (fun (monomial, ghost) -> Ghosts.assign ~origin ghost (find_coefficient charge monomial))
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

let paid_at_exit clause =
  match budget_of clause with
  | Remaining _ -> entry_value clause
  | Loop_potential _ | Fixed _ | Written_budget _ -> unspent clause ~potential:(exit_value clause)

let loop_charge clause (frame : loop_frame) ~offset =
  let paid = paid_at_exit clause in
  let shaped =
    match clause.shape with
    | Order _ when frame.is_in_cycle ->
        Model.of_term (Model.of_constant Cycle_factor)
          (order_shape ~offset (Term.at_least_zero paid))
    | Order _ ->
        Model.plus
          (Model.of_term (Model.of_constant (Factor clause.owner)) (Term.at_least_zero paid))
          (Model.of_term (Model.of_constant (Offset clause.owner)) Term.one)
    | At_most _ | Exactly _ -> Model.of_term Model.exact paid
  in
  Charged (Model.plus shaped (Model.negate (loop_adjustment frame)))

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
          | None -> apply enclosing_walker clause ~origin (Fails Loop_needs_cost_clause)
          | Some loop_clause ->
              apply enclosing_walker clause ~origin
                (loop_charge loop_clause frame ~offset:(offset_at_depth (loop_depth walker.region))))
        enclosing.clauses

let list_refunds walker =
  List.filter_map
    (fun clause ->
      match budget_of clause with
      | Loop_potential { formula; exit = Some ghost; _ } -> Some (clause, formula, ghost)
      | Loop_potential { exit = None; _ } | Remaining _ | Fixed _ | Written_budget _ -> None)
    walker.region.clauses

let refund_on_leaving clause potential =
  match budget_of clause with
  | Loop_potential { scale = Some scale; _ } -> Term.subtract potential (Term.counter scale)
  | Loop_potential { scale = None; _ } | Remaining _ | Fixed _ | Written_budget _ -> potential

let assign_refunds walker ~origin (frame : loop_frame) ~refund_of =
  assign_measurement walker ~origin frame.measured frame.parts
  @ List.filter_map
      (fun (clause, formula, ghost) ->
        Option.map
          (fun potential -> Ghosts.assign ~origin ghost (refund_of clause potential))
          (defined_potential walker clause frame formula))
      (list_refunds walker)

let remeasure walker ~origin frame =
  assign_refunds walker ~origin frame ~refund_of:(fun _ potential -> potential)

let remeasure_on_leaving walker ~origin frame =
  assign_refunds walker ~origin frame ~refund_of:refund_on_leaving

let head_goals walker ~origin (frame : loop_frame) =
  let scale = budget_scale walker ~is_cycle_member:frame.is_in_cycle
  and offset = offset_at_depth (loop_depth walker.region) in
  List.concat_map
    (fun clause ->
      goal_statements clause ~origin ~adjustment:(loop_adjustment frame)
        ~available:(available_at_head walker clause frame)
        ~scale ~offset)
    walker.region.clauses

let exit_goals walker ~origin (frame : loop_frame) =
  let scale = budget_scale walker ~is_cycle_member:frame.is_in_cycle
  and offset = offset_at_depth (loop_depth walker.region) in
  List.concat_map
    (fun clause ->
      goal_statements clause ~origin ~adjustment:(loop_adjustment frame)
        ~available:(Some (available_at_exit clause))
        ~scale ~offset)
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

let twin clause = { clause with accounts = []; atoms = [] }

let transfer walker ~origin ~factor twins targets =
  List.concat
    (List.map2
       (fun twin_clause target ->
         add_atoms target twin_clause.atoms;
         List.map
           (fun (monomial, ghost) ->
             Ghosts.add_to ~origin
               (account walker.context target monomial)
               (Term.multiply factor (Term.counter ghost)))
           twin_clause.accounts)
       twins targets)

let zero_accounts ~origin clauses =
  List.concat_map
    (fun clause ->
      List.map (fun (_, ghost) -> Ghosts.assign ~origin ghost Term.zero) clause.accounts)
    clauses

let measured_invariants walker ~origin (frame : loop_frame) =
  let charge = measure walker ~read:Fun.id frame.parts in
  let holds term = Ghosts.invariant ~origin ~check:Loop_clause_holds ~holds_when:[] term in
  List.map
    (fun (monomial, ghost) ->
      holds (Term.Compare (Equal, Term.counter ghost, find_coefficient charge monomial)))
    frame.measured
  @ List.filter_map
      (fun (clause, formula, ghost) ->
        Option.map
          (fun potential -> holds (Term.Compare (Equal, Term.counter ghost, potential)))
          (defined_potential walker clause frame formula))
      (list_refunds walker)

let goal_invariants walker ~origin (frame : loop_frame) =
  List.filter_map
    (fun (goal : Mir.statement) ->
      match goal.kind with
      | Basic (Ghost_assert { condition; arguments; reason; _ }) ->
          Some (Mir.Invariant { clause = condition; arguments; reason })
      | _ -> None)
    (head_goals walker ~origin frame)

let assign_scales ~origin clauses =
  List.filter_map
    (fun clause ->
      match budget_of clause with
      | Loop_potential { scale = Some scale; _ } | Remaining { scale; _ } ->
          Some
            (Ghosts.assign ~origin scale
               (Term.add Term.one (Term.sum (List.map Term.counter clause.atoms))))
      | Loop_potential { scale = None; _ } | Fixed _ | Written_budget _ -> None)
    clauses

let assign_entry_values walker ~origin (frame : loop_frame) =
  assign_scales ~origin walker.region.clauses
  @ List.concat_map
      (fun clause ->
        match budget_of clause with
        | Loop_potential { formula; entry; exit; _ } -> (
            match entry_potential walker clause frame formula with
            | Some potential ->
                Context.note_literals walker.context potential;
                Ghosts.assign ~origin entry potential
                :: Option.to_list
                     (Option.map
                        (fun ghost -> Ghosts.assign ~origin ghost (Term.counter entry))
                        exit)
            | None -> [ fail ~origin clause Callee_cost_undefined ])
        | Remaining _ | Fixed _ | Written_budget _ -> [])
      walker.region.clauses

let enter_loop walker ~(loop : Mir.loop) ~blocks ~cursor ~at_body ~range_start ~count =
  let origin = loop.origin in
  let ghosts = walker.context.ghosts in
  let iterations = Ghosts.declare_counter ghosts ~origin in
  let broke = Ghosts.declare_counter ghosts ~origin in
  let clauses, missing = list_loop_clauses walker loop ~count ~iterations in
  let parts = changed_parts walker blocks ~cursor ~origin in
  let frame =
    {
      parts;
      entry_potential = declare_measurement walker ~origin parts;
      measured = declare_measurement walker ~origin parts;
      iterations;
      broke;
      is_in_cycle = contains_cycle_call walker blocks;
      defined_at_entry = walker.bound;
      at_body;
      range_start;
    }
  in
  ( { walker with region = { clauses; kind = Loop_region frame; enclosing = Some walker.region } },
    frame,
    missing )

let start_iteration inner ~origin (frame : loop_frame) =
  pay inner ~origin @ [ Ghosts.add_to ~origin frame.iterations Term.one ]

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
  | Fork { fork; branches } -> rebuilt (Fork { fork; branches = List.map inside branches })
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

let defined_check ~origin ~keeps_visited (formula : Mir.formula) =
  Written.substitute formula (function
    | Callee_cost_term _ | Callback_cost_term _ ->
        Some (Mir.Operand (Immediate { value = Integer Z.one; type_ = Types.Integer }))
    | Visited_value -> if keeps_visited then Some (Mir.Specification Visited) else None
    | Result_value -> None)
  |> Fun.flip Option.bind (fun substituted ->
      Written.extend substituted ~type_:Types.bool (fun ~compute value ->
          compute Types.bool (Compare { comparison = Equal; left = value; right = value })))
  |> Option.map (fun (checked : Mir.formula) ->
      (checked, Mir.Generated { origin; check = Assertion }))

let defined_invariants ~origin (loop : Mir.loop) =
  List.filter_map
    (fun (clause : Mir.loop_clause) ->
      match clause with
      | Cost { bound = Order_of amount | At_most amount | Exactly amount; _ } ->
          Option.map
            (fun (checked, reason) -> Mir.Invariant { clause = checked; arguments = []; reason })
            (defined_check ~origin ~keeps_visited:true amount)
      | Invariant _ | Decreases _ -> None)
    loop.clauses

let finish_loop walker inner ~(statement : Mir.statement) ~(loop : Mir.loop) (frame : loop_frame)
    ~missing ~before_loop ~rebuilt =
  let origin = loop.origin in
  let loop =
    {
      loop with
      clauses =
        loop.clauses @ defined_invariants ~origin loop
        @ measured_invariants inner ~origin frame
        @ goal_invariants inner ~origin frame;
    }
  in
  let exit_goals = insert_exit_goals ~goals:(exit_goals inner ~origin frame) ~is_nested:false in
  let kind : Mir.statement_kind = rebuilt ~exit_goals loop in
  List.map (fun clause -> fail ~origin clause Loop_needs_cost_clause) missing
  @ zero_accounts ~origin inner.region.clauses
  @ [
      Ghosts.assign ~origin frame.iterations Term.zero; Ghosts.assign ~origin frame.broke Term.zero;
    ]
  @ before_loop
  @ assign_measurement walker ~origin frame.entry_potential frame.parts
  @ assign_measurement walker ~origin frame.measured frame.parts
  @ assign_entry_values inner ~origin frame
  @ [ { statement with kind } ]
  @ charge_loop_exit inner ~origin frame

let rec instrument_block walker (block : Mir.block) : Mir.block =
  { block with statements = instrument_statements walker block.statements }

and instrument_statements walker statements =
  let _, instrumented =
    List.fold_left
      (fun (walker, instrumented) (statement : Mir.statement) ->
        let instrumented =
          match statement.kind with
          | Jump jump -> instrument_jump walker instrumented statement jump
          | _ -> List.rev_append (instrument_statement walker statement) instrumented
        in
        ({ walker with bound = Mir.Bound.after walker.bound statement }, instrumented))
      (walker, []) statements
  in
  List.rev instrumented

and instrument_jump walker instrumented (statement : Mir.statement) (jump : Mir.jump) =
  let origin = statement.origin in
  let leave (frame_walker, frame) = (frame, remeasure_on_leaving frame_walker ~origin frame) in
  let remeasured, at_jump =
    match (jump, walker.region.kind) with
    | Return returned, _ ->
        let loops = enclosing_loops walker in
        ( List.map leave loops,
          List.concat_map (fun (at_loop, frame) -> charge_loop_exit at_loop ~origin frame) loops
          @ return_goals (function_walker walker) ~origin ~returned )
    | Break, Loop_region frame ->
        ([ leave (walker, frame) ], [ Ghosts.assign ~origin frame.broke Term.one ])
    | Continue, Loop_region frame -> ([ (frame, remeasure walker ~origin frame) ], [])
    | (Break | Continue), (Definition_region | Lambda_region)
    | (Cancel _ | Unreachable | Written_unreachable | Todo), _ ->
        ([], [])
  in
  let rec split_scope_ends ended = function
    | ({ kind = Basic (Dead _ | Loan_end _); _ } as scope_end : Mir.statement) :: earlier ->
        split_scope_ends (scope_end :: ended) earlier
    | earlier -> (ended, earlier)
  in
  let scope_ends, earlier = split_scope_ends [] instrumented in
  let ends_entry_local ((frame : loop_frame), _) (scope_end : Mir.statement) =
    match scope_end.kind with
    | Basic (Dead ended) -> List.exists (Mir.Bound.is_bound frame.defined_at_entry) ended
    | _ -> false
  in
  let rec place pending = function
    | [] -> List.concat_map snd pending
    | scope_end :: later ->
        let due, waiting =
          List.partition (fun leaving -> ends_entry_local leaving scope_end) pending
        in
        List.concat_map snd due @ (scope_end :: place waiting later)
  in
  List.rev_append (place remeasured scope_ends @ at_jump @ [ statement ]) earlier

and instrument_choice walker : Mir.choice -> Mir.choice =
  let after (block : Mir.block) walker =
    { walker with bound = Mir.Bound.after_statements walker.bound block.statements }
  in
  function
  | Conditional { condition; then_; else_ } ->
      let tested = after condition walker in
      Conditional
        {
          condition = instrument_block walker condition;
          then_ = instrument_block tested then_;
          else_ = instrument_block tested else_;
        }
  | Cases cases ->
      Cases
        (List.map
           (fun (case : Mir.case) ->
             let tested = after case.tests walker in
             let guarded =
               Option.fold ~none:tested ~some:(fun guard -> after guard tested) case.guard
             in
             {
               Mir.tests = instrument_block walker case.tests;
               guard = Option.map (instrument_block tested) case.guard;
               value = instrument_block guarded case.value;
             })
           cases)
  | Connective { connective; left; right } ->
      Connective
        {
          connective;
          left = instrument_block walker left;
          right = instrument_block (after left walker) right;
        }

and instrument_statement walker (statement : Mir.statement) : Mir.statement list =
  let origin = statement.origin in
  match statement.kind with
  | Basic (Assign { target; value }) -> charge_rvalue walker ~origin ~target value @ [ statement ]
  | Basic (Call { destination; call }) ->
      let before, after = charge_call ~site:After_call walker call ~destination in
      before @ [ statement ] @ after
  | Basic (Lend { part; call }) ->
      let before, after =
        charge_call ~site:After_call walker call ~destination:(Some (make_place part))
      in
      before @ [ statement ] @ after
  | Basic
      ( Live _ | Dead _ | Assert _ | Echo _ | Loan_start _ | Loan_end _ | Ghost_assert _
      | Ghost_assign _ | Ghost_choose _ | Proof _ | Evaluated_assert _ )
  | Assert_by_bit_vector _ | Yield _
  | Jump (Cancel _ | Unreachable | Written_unreachable | Todo) ->
      [ statement ]
  | Choose { target; choice } ->
      [ { statement with kind = Choose { target; choice = instrument_choice walker choice } } ]
  | Fork { fork; branches } ->
      wait_for_tasks walker ~origin
      @ [
          {
            statement with
            kind = Fork { fork; branches = List.map (instrument_block walker) branches };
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
  | Jump jump -> List.rev (instrument_jump walker [] statement jump)
  | While { loop; condition; body; failed; compared } ->
      instrument_while walker statement ~loop ~condition ~body ~failed ~compared
  | For { loop = { quantified = Some _; _ } as loop; iteration; part; elements; bindings; body } ->
      instrument_quantifier_loop walker statement ~loop ~iteration ~part ~elements ~bindings ~body
  | For { loop; iteration; part; elements; bindings; body } ->
      (if loop.schedule = Concurrent then wait_for_tasks walker ~origin else [])
      @ instrument_for walker statement ~loop ~iteration ~part ~elements ~bindings ~body

and return_goals walker ~origin ~returned =
  let exit_measurement =
    match walker.boundary with
    | Some boundary ->
        let parts =
          List.map (fun local -> Value (use_local walker.body local origin)) boundary.mutated
          @ Option.to_list
              (Option.map (fun operand -> Value (Ghosts.read_operand operand)) returned)
          @ provider_parts walker
        in
        assign_measurement walker ~origin boundary.exit parts
    | None -> []
  in
  let adjustment_for clause =
    match (walker.boundary, clause.resource) with
    | Some boundary, Metric Time when clause.is_amortized ->
        Model.plus (ghost_charge boundary.exit) (Model.negate (ghost_charge boundary.entry))
    | _ -> Model.nothing
  in
  exit_measurement
  @ List.concat_map
      (fun clause ->
        goal_statements clause ~origin ~adjustment:(adjustment_for clause)
          ~available:(budget_at_return walker clause ~returned)
          ~scale:
            (budget_scale walker
               ~is_cycle_member:
                 (match walker.region.kind with
                 | Definition_region -> Context.is_in_cycle walker.context walker.context.definition
                 | Lambda_region | Loop_region _ -> false))
          ~offset:(offset_at_depth 0))
      walker.region.clauses

and instrument_while walker statement ~loop ~condition ~body ~failed ~compared =
  let origin = loop.origin in
  let inner, frame, missing =
    enter_loop walker ~loop ~blocks:[ condition; body ] ~cursor:None ~at_body:walker.bound
      ~range_start:None ~count:None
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
  let body =
    instrument_block
      { inner with bound = Mir.Bound.after_statements inner.bound condition.statements }
      body
  in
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
    @ instrument_statements walker failed
  in
  finish_loop walker inner ~statement ~loop frame ~missing ~before_loop:[]
    ~rebuilt:(fun ~exit_goals loop ->
      While { loop; condition = exit_goals condition; body = exit_goals body; failed; compared })

and wait_for_tasks walker ~origin =
  charge_region walker ~origin (fun clause ->
      if metric_of clause = Some Time then Fails Waits_for_tasks else Charged Model.nothing)

and instrument_quantifier_loop walker statement ~loop ~iteration ~part ~elements ~bindings ~body =
  match iteration with
  | Pull _ -> [ statement ]
  | Range { start; stop; inclusive } -> (
      let charges =
        charge_region walker ~origin:loop.origin
          (quantifier_charge walker ~start ~stop ~inclusive ~parameter:part
             ~blocks:[ bindings; body ])
      in
      match elements with
      | Some (elements : Mir.elements) ->
          let counted = instrument_block walker elements.count in
          [
            {
              statement with
              kind =
                For
                  {
                    loop;
                    iteration;
                    part;
                    elements =
                      Some
                        {
                          elements with
                          count = { counted with statements = counted.statements @ charges };
                        };
                    bindings;
                    body;
                  };
            };
          ]
      | None -> charges @ [ statement ])

and instrument_for walker statement ~loop ~iteration ~part ~elements ~bindings ~body =
  let origin = loop.origin in
  let count = Ghosts.declare_counter walker.context.ghosts ~origin in
  let range_size =
    match iteration with
    | Mir.Range { start; stop; inclusive } ->
        let size = Term.subtract (read_value stop) (read_value start) in
        Some (Term.at_least_zero (if inclusive then Term.add size Term.one else size))
    | Pull _ -> None
  in
  let counting, elements =
    match elements with
    | Some (elements : Mir.elements) ->
        let counted = instrument_block walker elements.count in
        let size =
          match range_size with
          | Some size -> Some size
          | None -> Option.map read_value counted.value
        in
        Option.iter (Context.note_literals walker.context) size;
        let captured = Option.to_list (Option.map (Ghosts.assign ~origin count) size) in
        ( [],
          Some { elements with count = { counted with statements = counted.statements @ captured } }
        )
    | None ->
        Option.iter (Context.note_literals walker.context) range_size;
        (Option.to_list (Option.map (Ghosts.assign ~origin count) range_size), None)
  in
  let is_counted =
    match (iteration, elements) with Range _, _ | Pull _, Some _ -> true | Pull _, None -> false
  in
  let cursor =
    match iteration with
    | Pull { cursor = { root = Local local; projections = [] }; _ } -> Some local
    | Pull _ | Range _ -> None
  in
  let range_start = match iteration with Range { start; _ } -> Some start | Pull _ -> None in
  let counted =
    Option.fold ~none:walker.bound
      ~some:(fun (elements : Mir.elements) ->
        Mir.Bound.after_statements walker.bound elements.count.statements)
      elements
  in
  let at_body = Mir.Bound.at_for_body counted ~part ~bindings in
  let inner, frame, missing =
    enter_loop walker ~loop ~blocks:[ bindings; body ] ~cursor ~at_body ~range_start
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
             origin = next_origin;
           }
            : Mir.call)
    | Range _ -> None
  in
  let charge_next walker =
    match next_call with
    | Some call ->
        let before, after = charge_call ~site:(After_pull frame) walker call ~destination:None in
        before @ after
    | None -> []
  in
  let final_next =
    charge_next { walker with region = { walker.region with clauses = next_twins } }
  in
  let body = instrument_block { inner with bound = at_body } body in
  let bound =
    charge_region inner ~origin
      (select_pure_items
         (list_pure_charges inner ~is_conditional:false bindings)
         ~start:Model.nothing)
  in
  let body =
    {
      body with
      statements =
        start_iteration inner ~origin frame
        @ charge_next inner @ bound @ body.statements @ remeasure inner ~origin frame;
    }
  in
  let after_loop =
    zero_accounts ~origin next_twins @ final_next
    @ transfer walker ~origin
        ~factor:(Term.subtract Term.one (Term.counter frame.broke))
        next_twins walker.region.clauses
  in
  finish_loop walker inner ~statement ~loop frame ~missing ~before_loop:counting
    ~rebuilt:(fun ~exit_goals loop ->
      For { loop; iteration; part; elements; bindings; body = exit_goals body })
  @ match next_call with Some _ -> after_loop | None -> []

let declare_entry_value (context : Context.t) (body : Mir.body) local =
  let info = body.locals.(local) in
  Term.Ghost
    {
      ghost =
        Ghosts.declare context.ghosts ~type_:info.type_
          ~initial:
            (Some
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
               });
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
        atoms = [];
      })
    (Callees.list_clauses context.lookups context.definition ~substitution:Types.no_substitution)

let parameter_mode (body : Mir.body) local : Language.Mode.t =
  match body.locals.(local).kind with
  | Source { mode; _ } -> mode
  | Lent mode -> mode
  | Temporary -> Read

let instrument_body walker (body : Mir.body) ~entry =
  let origin =
    match body.statements with first :: _ -> first.origin | [] -> walker.context.origin
  in
  let paid = pay walker ~origin in
  let walked = instrument_statements walker body.statements in
  Mir.with_statements body (entry () @ paid @ walked)

type lambda_site = { function_type : Types.function_type; site : Source.origin }

let list_lambda_sites (code : Mir.t) =
  let sites = ref [] in
  let visit (body : Mir.body) =
    Mir.iter_run_statements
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
      body.statements
  in
  visit code.body;
  Array.iter visit code.lambdas;
  List.rev !sites

let make_boundary walker (body : Mir.body) ~origin =
  let has_amortized_time =
    List.exists
      (fun clause -> clause.is_amortized && clause.resource = Core.Metric Time)
      walker.region.clauses
  in
  let mutated =
    List.filter (fun local -> parameter_mode body local = Mut) (body.parameters @ body.captures)
  in
  let consumed = List.filter (fun local -> parameter_mode body local = Own) body.parameters in
  let parts =
    List.map (fun local -> Value (use_local body local origin)) (mutated @ consumed)
    @ provider_parts walker
  in
  if (not has_amortized_time) || Model.list_terms (measure walker ~read:Fun.id parts) = [] then
    (None, [])
  else
    let boundary =
      {
        entry = declare_measurement walker ~origin parts;
        exit = declare_measurement walker ~origin parts;
        mutated;
      }
    in
    (Some boundary, assign_measurement walker ~origin boundary.entry parts)

let instrument_lambda walker ~lambda site (body : Mir.body) =
  let lambda_walker =
    {
      walker with
      body;
      region = { clauses = []; kind = Lambda_region; enclosing = None };
      entry_values = [];
      boundary = None;
      provided = [];
      capabilities = [];
      bound = Mir.Bound.at_entry body;
    }
  in
  let lambda_walker, (boundary, measure_entry) =
    match site with
    | Some { function_type; site } ->
        let typed_walker =
          {
            lambda_walker with
            region =
              {
                lambda_walker.region with
                clauses = lambda_clauses walker ~lambda function_type ~origin:site;
              };
            capabilities = list_capabilities function_type.uses;
          }
        in
        (typed_walker, make_boundary typed_walker body ~origin:site)
    | None -> (lambda_walker, (None, []))
  in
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
        (Term.Boolean false);
    ]
  in
  let atom_read atom : Mir.rvalue = Specification (Ghost (Context.find_atom walker.context atom)) in
  let replace (formula : Mir.formula) : Written.extra -> Mir.rvalue option = function
    | Callee_cost_term { metric; callee } -> (
        match
          (find_term_callee walker.context ~substitution:Types.no_substitution callee, callee)
        with
        | Some path, _ -> Some (atom_read (Own_bound { clause = owner; callee = path; metric }))
        | None, Trait_method { trait; name; self_type; _ } ->
            Some
              (atom_read
                 (Bound_method
                    { self_type; method_ = Path.Method { owner = trait.trait; name }; metric }))
        | None, Capability_method { capability; name } ->
            Some (atom_read (Provider_method { capability; method_ = name; metric }))
        | None, (Function _ | Intrinsic _ | Indirect _) -> None)
    | Callback_cost_term
        { metric; function_value = Use { place = { root = Local local; projections = [] }; _ } } ->
        Option.map
          (fun parameter -> atom_read (Function_value { parameter; metric }))
          (List.find_index (Int.equal local) formula.parameters)
    | Callback_cost_term _ | Result_value | Visited_value -> None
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

let names_own_constants walker clause (formula : Mir.formula) =
  List.exists
    (function
      | Written.Callee_cost_term { callee; _ } -> (
          match find_term_callee walker.context ~substitution:clause.substitution callee with
          | Some path ->
              Path.equal path walker.context.definition || Context.is_in_cycle walker.context path
          | None -> false)
      | Result_value | Visited_value | Callback_cost_term _ -> false)
    (Written.parameterize formula).extras

let list_clause_checks walker =
  List.concat_map
    (fun clause ->
      match budget_of clause with
      | Written_budget formula when Path.equal clause.written_in walker.context.definition ->
          (if names_own_constants walker clause formula then
             [ fail ~origin:clause.origin clause Cycle_of_constants ]
           else [])
          @ Option.to_list
              (Option.map
                 (fun (checked, reason) : Mir.statement ->
                   {
                     kind =
                       Basic
                         (Ghost_assert
                            { condition = checked; by_bit_vector = false; arguments = []; reason });
                     origin = clause.origin;
                   })
                 (defined_check ~origin:clause.origin ~keeps_visited:false formula))
      | Written_budget _ | Fixed _ | Loop_potential _ | Remaining _ -> [])
    walker.region.clauses

let find_loop_cost_origin (code : Mir.t) =
  let origin = ref None in
  Mir.iter_run_code
    (fun (statement : Mir.statement) ->
      match (statement.kind, !origin) with
      | (While { loop; _ } | For { loop; _ }), None ->
          origin :=
            List.find_map
              (function
                | Mir.Cost (cost : Mir.cost) -> Some cost.origin | Invariant _ | Decreases _ -> None)
              loop.clauses
      | _ -> ())
    code;
  !origin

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
    | [], None -> find_loop_cost_origin code
  in
  match origin with
  | None -> code
  | Some origin ->
      let ghosts = Ghosts.create code in
      let context = Context.create lookups ~definition ~ghosts ~origin in
      Context.note_code_literals context code;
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
          bound = Mir.Bound.at_entry code.body;
        }
      in
      let boundary, measure_entry =
        match written with [] -> (None, []) | _ :: _ -> make_boundary walker code.body ~origin
      in
      let walker = { walker with boundary } in
      let lambdas =
        Array.mapi
          (fun lambda (body : Mir.body) ->
            instrument_lambda walker ~lambda (List.assoc_opt lambda lambda_sites) body)
          code.lambdas
      in
      let clause_checks = list_clause_checks walker in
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
            Context.list_scale_entry context @ context.entry @ clause_checks @ expected_checks
            @ measure_entry)
      in
      Ghosts.finish ghosts { code with body; lambdas }
