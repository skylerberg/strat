type call_amount = {
  call : Catalog.Prover.quoted;
  callee : Path.t;
  states_cost : bool;
  counter : Costs.counter;
  charge : Cost_bounds.Cost_expression.t;
}

type private_state = { mutable call_amounts : call_amount list }

let private_state = Private_state.make_key (fun () -> { call_amounts = [] })
let list_call_amounts query = List.rev (Query.read_private_state query private_state).call_amounts

let is_plain (environment : State.environment) ty =
  Interface.Impls.is_plain environment.lookups.interface ~list_bounds:environment.bounds ty

let may_hold_potential (environment : State.environment) (query : Query.t) ty =
  try Potentials.has_potential environment query ty with Facts.Unsupported _ -> true

let declare_bounded_amount (symbolic_state : State.symbolic_state) bound =
  let amount = Facts.declare_fresh symbolic_state "spent" Logic.Int in
  Facts.assume symbolic_state Logic.(less_equal (int 0) amount &&& less_equal amount bound);
  amount

let compute_amount_within (symbolic_state : State.symbolic_state) (counter : Costs.counter) bound =
  match counter.counting with
  | Units -> bound
  | At_most | Exactly -> declare_bounded_amount symbolic_state bound

let make_may_be_target (symbolic_state : State.symbolic_state) term ty target =
  if term = target then Logic.Boolean true
  else
    match Cost_promises.find_call_target symbolic_state.query target with
    | Some local -> (
        match (ty, Encoding.find_local_type symbolic_state (Core_local local)) with
        | Types.Function _, Some target_type when Encoding.sort_of ty = Encoding.sort_of target_type
          ->
            Logic.equal term target
        | _ -> Logic.Boolean false)
    | None -> Logic.Boolean false

let lambda_captures_target (query : Query.t) lambda target =
  match
    (Counters.find_lambda_captures query lambda, Cost_promises.find_call_target query target)
  with
  | Some captured, Some local -> List.mem local captured
  | _ -> false

let make_reach_formula (symbolic_state : State.symbolic_state) (values : State.passed list) term =
  Logic.disjunction
    (List.map
       (fun (passed : State.passed) ->
         if lambda_captures_target symbolic_state.query passed.term term then Logic.Boolean true
         else make_may_be_target symbolic_state passed.term passed.type_ term)
       values)

type capability_reach = Not_reached | Reached_directly | Reached_through_providers

let join_reach first second =
  match (first, second) with
  | Reached_through_providers, _ | _, Reached_through_providers -> Reached_through_providers
  | Reached_directly, _ | _, Reached_directly -> Reached_directly
  | Not_reached, Not_reached -> Not_reached

let list_providers (enclosing : Mir.provided list list) =
  let rec list = function
    | [] -> []
    | block :: outer ->
        List.map
          (fun provider -> (provider, outer))
          (List.concat_map (fun (provided : Mir.provided) -> provided.provides) block)
        @ list outer
  in
  list enclosing

let find_capability_reach (symbolic_state : State.symbolic_state) ~(uses : Types.capability_set)
    capability =
  let rec reach enclosing uses =
    let providers = list_providers enclosing in
    let find_provider used =
      List.find_opt
        (fun ((provider : Mir.provided_capability), _) -> Path.equal provider.capability used)
        providers
    in
    let reach_through ((provider : Mir.provided_capability), outer) =
      match
        Interface.Definition.find_impl_interface symbolic_state.environment.lookups.interface
          provider.impl
      with
      | Some impl ->
          if
            reach outer (Types.substitute_capabilities provider.arguments impl.impl_uses)
            = Not_reached
          then Not_reached
          else Reached_through_providers
      | None -> Facts.raise_bug "the provided `%s` has no interface" (Path.show provider.impl)
    in
    List.fold_left
      (fun reached (used : Types.capability) ->
        join_reach reached
          (match used with
          | Built_in _ ->
              if used = Types.make_capability capability then Reached_directly else Not_reached
          | Capability path -> (
              match find_provider path with
              | Some provider -> reach_through provider
              | None -> if Path.equal path capability then Reached_directly else Not_reached)
          | Capability_parameter _ | Capability_projection _ | Capability_variable _ ->
              List.fold_left
                (fun reached provider -> join_reach reached (reach_through provider))
                (match find_provider capability with
                | Some _ -> Not_reached
                | None -> Reached_directly)
                providers
          | Capability_error _ -> Facts.raise_bug "the prover reads a capability with an error"
          | Capability_unless _ | Capability_unless_values _ ->
              Facts.raise_bug "a capability's base has a condition"))
      Not_reached
      (List.map Types.find_base (Types.list_capabilities uses))
  in
  reach symbolic_state.provided uses

let compute_capability_amount (symbolic_state : State.symbolic_state) ~uses capability counter
    ~direct =
  match find_capability_reach symbolic_state ~uses capability with
  | Not_reached -> Costs.zero
  | Reached_through_providers -> Counters.declare_unknown_amount symbolic_state counter
  | Reached_directly -> direct ()

let passes_lambda_assuming_recursive_costs (query : Query.t) (values : State.passed list) =
  List.exists
    (fun (passed : State.passed) -> Counters.assumes_recursive_costs query passed.term)
    values

let find_exact_amount (symbolic_state : State.symbolic_state) (counter : Costs.counter)
    (charge : Costs.charge) =
  if
    Cost_bounds.Cost_expression.coefficient_count charge.amount = 1
    && charge.spendable_parameters = []
  then Cost_bounds.Cost_expression.exact charge.amount
  else Counters.declare_unknown_amount symbolic_state counter

let make_callee_shape (query : Query.t) (after : State.symbolic_state) (counter : Costs.counter)
    (cost : Mir.cost) amount ~is_recursive_call ~is_exact_target : Cost_bounds.shape =
  match cost.bound with
  | Order_of _ ->
      let growth = Costs.reduce_constants amount in
      Asymptotic
        (if is_recursive_call then Cost_bounds.Cost_expression.of_exact growth
         else Potentials.read_cost_expression query growth)
  | Exactly _ when is_exact_target -> Exactly (Cost_bounds.Cost_expression.of_exact amount)
  | At_most _ | Exactly _ ->
      At_most (Cost_bounds.Cost_expression.of_exact (compute_amount_within after counter amount))

let convert_clause_resource (cost : Mir.cost) ~receiving : Cost_bounds.resource =
  match cost.resource with
  | Metric metric -> Costs.convert_metric metric
  | Calls (Function_parameter local) ->
      let rec find_position position = function
        | [] ->
            receiving := !receiving @ [ local ];
            position
        | listed :: rest -> if listed = local then position else find_position (position + 1) rest
      in
      Calls (Function_parameter (find_position 0 !receiving))
  | Calls (Capability capability) -> Calls (Capability capability)
  | Calls (Capability_method (capability, name)) -> Calls (Capability_method (capability, name))

let list_lent_parameters (after : State.symbolic_state) (values : State.passed list)
    ~capability_method =
  let explicit =
    List.fold_left
      (fun parameters (passed : State.passed) ->
        match passed.mode with
        | Language.Mode.Mut | Own ->
            List.fold_left
              (fun parameters ({ root; declared_root_type } : State.passed_root) ->
                if Locals.mem root after.old_locals then
                  let parameter =
                    Cost_bounds.Explicit
                      (Potentials.number_spendable_root after.query root
                         ~declared_type:declared_root_type)
                  in
                  if List.mem parameter parameters then parameters else parameters @ [ parameter ]
                else parameters)
              parameters passed.roots
        | Read -> parameters)
      [] values
  in
  match capability_method with
  | Some (capability, _) -> explicit @ [ Cost_bounds.Provider capability ]
  | None -> explicit

let read_clause_amount (at : State.symbolic_state) (cost : Mir.cost) =
  match cost.bound with
  | Order_of amount | At_most amount | Exactly amount ->
      snd (Validity.read_specification (State.without_obligations at) amount)

let charge_matching_costs (query : Query.t) (after : State.symbolic_state) (counter : Costs.counter)
    ~callee ~matching_state ~(costs : (int * Mir.cost) list) ~is_recursive_call ~values
    ~capability_method : Costs.charge =
  let own_bound_atom =
    match counter.resource with
    | Metric metric ->
        let atom = Logic.Symbol.Callee_cost { metric; callee } in
        if Cost_promises.is_own_bound_atom query atom then Some atom else None
    | Calls _ -> None
  in
  match own_bound_atom with
  | Some atom ->
      let has_plain_bound = List.exists (fun (_, (cost : Mir.cost)) -> not cost.amortized) costs in
      {
        amount = Cost_bounds.Cost_expression.of_exact (Logic.Symbol atom);
        spendable_parameters =
          (if (not counter.amortized) && not has_plain_bound then
             list_lent_parameters after values ~capability_method
           else []);
      }
  | None -> (
      let receiving = ref [] in
      let bounds =
        List.map
          (fun (clause, (cost : Mir.cost)) ->
            let is_exact_target =
              match (cost.resource, counter.resource) with
              | Calls (Capability _), Calls (Capability_method _) -> false
              | _ -> true
            in
            {
              Cost_bounds.reference = { owner = Named_function callee; clause };
              bound =
                {
                  resource = convert_clause_resource cost ~receiving;
                  kind = Costs.convert_kind ~amortized:cost.amortized;
                  shape =
                    make_callee_shape query after counter cost
                      (read_clause_amount matching_state cost)
                      ~is_recursive_call ~is_exact_target;
                  condition = cost.holds_when;
                };
            })
          costs
      in
      let counted = Cost_promises.convert_resource query counter.resource in
      let reaches : Cost_bounds.target_reach list =
        match (counted, counter.resource) with
        | Calls target, Calls (Through _) ->
            [
              {
                counted = target;
                reach =
                  Tracked
                    {
                      is_call_of_target = false;
                      receiving_targets =
                        List.mapi
                          (fun position _ -> Cost_bounds.Function_parameter position)
                          !receiving;
                    };
              };
            ]
        | Calls target, _ ->
            [
              {
                counted = target;
                reach = Tracked { is_call_of_target = false; receiving_targets = [ target ] };
              };
            ]
        | (Time | Allocations | Allocated_bytes), _ -> []
      in
      let is_in_cycle =
        is_recursive_call
        && List.for_all
             (fun (callee_bound : Cost_bounds.callee_bound) ->
               Cost_bounds.is_exact callee_bound.bound.shape)
             bounds
      in
      let call_charge =
        Cost_bounds.charge_call
          (Costs.convert_kind ~amortized:counter.amortized)
          counted
          {
            bounds;
            is_in_cycle;
            lent_or_transferred_parameters = list_lent_parameters after values ~capability_method;
            reaches;
          }
      in
      let call_step =
        if is_in_cycle && counter.resource = Metric Time then Logic.int 1 else Costs.zero
      in
      match call_charge.charge with
      | Some amount ->
          {
            amount =
              Cost_bounds.Cost_expression.plus amount
                (Cost_bounds.Cost_expression.of_exact call_step);
            spendable_parameters = call_charge.spendable_parameters;
          }
      | None -> Costs.make_exact_charge (Counters.declare_unknown_amount after counter))

let compute_callee_amount ?(method_cost : (Language.Metric.t -> Logic.term) option)
    ?capability_method ?(is_recursive = false) ?callee ?(clauses : State.clauses list = [])
    ?bind_state (query : Query.t) (after : State.symbolic_state) ~uses ~(values : State.passed list)
    (counter : Costs.counter) : Costs.charge =
  let unknown () = Counters.declare_unknown_amount after counter in
  match (capability_method, counter.resource) with
  | Some (capability, name), Calls (Capability counted | Capability_method (counted, _)) ->
      Costs.make_exact_charge
        (compute_capability_amount after ~uses counted counter ~direct:(fun () ->
             match counter.resource with
             | _ when not (Path.equal counted capability) -> unknown ()
             | Calls (Capability_method (_, method_)) when method_ <> name -> Costs.zero
             | Calls _ | Metric _ -> Logic.int 1))
  | Some _, Calls (Through _) -> Costs.make_exact_charge Costs.zero
  | _ -> (
      if is_recursive && counter.counting = Units then Counters.note_recursive_cost_assumed query;
      let is_recursive_call =
        is_recursive && counter.counting = Units && Cost_promises.is_bounded query counter
      in
      let bind_state = Option.value bind_state ~default:(fun _ -> after) in
      let first_matching =
        let rec find_first offset = function
          | [] -> None
          | (clause_set : State.clauses) :: later -> (
              let matching_state = bind_state clause_set in
              match
                List.filter_map
                  (fun (index, (cost : Mir.cost)) ->
                    if Costs.is_same_resource cost ~locals:matching_state.locals counter then
                      Some (offset + index, cost)
                    else None)
                  (List.mapi (fun index cost -> (index, cost)) clause_set.costs)
              with
              | [] -> find_first (offset + List.length clause_set.costs) later
              | costs -> Some (matching_state, costs))
        in
        find_first 0 clauses
      in
      let charge_matching (matching_state, costs) =
        match callee with
        | Some callee ->
            charge_matching_costs query after counter ~callee ~matching_state ~costs
              ~is_recursive_call ~values ~capability_method
        | None -> Costs.make_exact_charge (unknown ())
      in
      if
        counter.counting = Units && (not is_recursive_call)
        && passes_lambda_assuming_recursive_costs query values
      then Costs.make_exact_charge (unknown ())
      else
        match counter.resource with
        | Calls (Capability capability | Capability_method (capability, _)) ->
            Costs.make_exact_charge
              (compute_capability_amount after ~uses capability counter ~direct:(fun () ->
                   match first_matching with
                   | Some matched -> find_exact_amount after counter (charge_matching matched)
                   | None -> unknown ()))
        | Calls (Through term) -> (
            match make_reach_formula after values term with
            | Logic.Boolean false -> Costs.make_exact_charge Costs.zero
            | reaches -> (
                let receiving_count =
                  List.length
                    (List.filter (fun (passed : State.passed) -> passed.term = term) values)
                in
                let captured =
                  List.exists
                    (fun (passed : State.passed) -> lambda_captures_target query passed.term term)
                    values
                in
                match first_matching with
                | Some ((_, costs) as matched)
                  when (not captured) && List.length costs >= receiving_count && receiving_count > 0
                  ->
                    charge_matching matched
                | Some _ | None ->
                    Costs.make_exact_charge (Costs.make_conditional_amount reaches (unknown ()))))
        | Metric metric -> (
            match (first_matching, method_cost, counter.counting) with
            | Some matched, _, _ -> charge_matching matched
            | None, Some compute_cost, Units when metric = Time ->
                let amount = Logic.add (compute_cost Time) (Logic.int 1) in
                { amount = Potentials.read_cost_expression query amount; spendable_parameters = [] }
            | None, Some compute_cost, _ when metric <> Time ->
                Costs.make_exact_charge (compute_amount_within after counter (compute_cost metric))
            | None, _, _ -> Costs.make_exact_charge (unknown ())))

let compute_intrinsic_amount (symbolic_state : State.symbolic_state) operation
    (values : State.passed list) (counter : Costs.counter) =
  let cost = Intrinsic.classify_cost operation in
  let unknown () = Counters.declare_unknown_amount symbolic_state counter in
  match counter.resource with
  | Metric Time -> (
      match (cost.time, counter.counting) with
      | Constant_time, _ -> Costs.zero
      | Linear_in position, Units -> (
          match
            Option.bind
              (List.find_opt (fun (passed : State.passed) -> passed.position = position) values)
              (fun passed ->
                Option.map
                  (fun element -> (element, passed.term))
                  (Encoding.find_storage_element passed.type_))
          with
          | Some (element, term) ->
              Models.make_sequence_length element
                (Intrinsics.make_buffer_model Storage element term)
          | None -> unknown ())
      | (Linear_in _ | Unbounded_time), _ -> unknown ())
  | Metric (Allocations | Allocated_bytes) -> (
      match cost.allocations with No_allocations -> Costs.zero | Unknown_allocations -> unknown ())
  | Calls _ -> Costs.zero

let find_stated_callback_charge (costs : Types.cost list) (metric : Language.Metric.t) callee_term =
  match Costs.list_stated_bounds costs metric ~amortized:false with
  | Order_of :: _ ->
      Some (Cost_bounds.domination_constant { owner = Function_value callee_term; clause = 0 })
  | (No_more_than limit | Exactly_cost limit) :: _ ->
      Some (Cost_bounds.Cost_expression.of_exact (Logic.Integer limit))
  | [] -> None

let make_callback_cost (symbolic_state : State.symbolic_state) (metric : Language.Metric.t)
    (ty : Types.ty) term =
  let stated_by_type =
    match ty with
    | Types.Function { costs; _ } -> find_stated_callback_charge costs metric term
    | _ -> None
  in
  let stated_by_its_signature () =
    match term with
    | Logic.Symbol (Function_value { callee; _ }) ->
        Option.bind (Contracts.read_signature symbolic_state.environment callee)
          (fun (signature : Types.signature) ->
            find_stated_callback_charge signature.costs metric term)
    | _ -> None
  in
  match stated_by_type with
  | Some stated -> stated
  | None -> (
      match stated_by_its_signature () with
      | Some stated -> stated
      | None -> (
          match Counters.read_lambda_cost symbolic_state.query term metric with
          | Some lambda_cost -> lambda_cost
          | None ->
              let cost =
                Logic.Apply
                  (Logic.Symbol.Callback_cost { metric; sort = Encoding.sort_of ty }, [ term ])
              in
              Facts.add_theorem symbolic_state ~because:(Specifies cost)
                (Logic.less_equal (Costs.least_amount (Metric metric)) cost);
              Cost_bounds.Cost_expression.of_exact cost))

let read_callback_cost (symbolic_state : State.symbolic_state) (metric : Language.Metric.t)
    (ty : Types.ty) term =
  let charge = make_callback_cost symbolic_state metric ty term in
  if Cost_bounds.Cost_expression.coefficient_count charge = 1 then
    Cost_bounds.Cost_expression.exact charge
  else
    let cost = Facts.declare_fresh symbolic_state "time" Logic.Int in
    Facts.add_theorem symbolic_state ~because:(Specifies cost)
      (Logic.less_equal (Costs.least_amount (Metric metric)) cost);
    (match cost with
    | Logic.Symbol atom -> Potentials.record_callee_cost_value symbolic_state.query atom charge
    | _ -> ());
    cost

let compute_function_value_amount (symbolic_state : State.symbolic_state) ~location
    (function_type : Types.function_type) callee_term ~values (counter : Costs.counter) :
    Costs.charge =
  let unknown () = Counters.declare_unknown_amount symbolic_state counter in
  let compute_call_amount metric : Costs.charge =
    match
      ( counter.amortized,
        Costs.list_stated_bounds function_type.costs metric ~amortized:true,
        counter.counting )
    with
    | true, Order_of :: _, Units ->
        {
          amount =
            Cost_bounds.domination_constant { owner = Function_value callee_term; clause = 1 };
          spendable_parameters = [];
        }
    | _, _, (At_most | Exactly)
      when match Costs.list_stated_bounds function_type.costs metric ~amortized:false with
           | Exactly_cost _ :: _ -> true
           | _ -> false ->
        Costs.make_exact_charge
          (Cost_bounds.Cost_expression.exact
             (make_callback_cost symbolic_state metric (Types.Function function_type) callee_term))
    | _ -> (
        let callback_cost =
          make_callback_cost symbolic_state metric (Types.Function function_type) callee_term
        in
        if Cost_bounds.Cost_expression.coefficient_count callback_cost <> 1 then
          { amount = callback_cost; spendable_parameters = [] }
        else
          let exact = Cost_bounds.Cost_expression.exact callback_cost in
          match counter.counting with
          | Units | At_most ->
              Costs.make_exact_charge (compute_amount_within symbolic_state counter exact)
          | Exactly ->
              if exact <> Costs.zero then
                Obligations.oblige
                  ~holds_when:(Counters.read_condition symbolic_state counter)
                  symbolic_state location
                  (Upper_bound_in_exact_cost { metric; call = { at = location; callee = None } })
                  (Logic.equal exact Costs.zero);
              Costs.make_exact_charge exact)
  in
  match counter.resource with
  | _
    when counter.counting = Units
         && passes_lambda_assuming_recursive_costs symbolic_state.query values ->
      Costs.make_exact_charge (unknown ())
  | Metric metric -> compute_call_amount metric
  | Calls (Through term) ->
      Costs.make_exact_charge
        (if lambda_captures_target symbolic_state.query callee_term term then unknown ()
         else
           Costs.make_conditional_amount
             (make_may_be_target symbolic_state callee_term (Types.Function function_type) term)
             (Logic.int 1))
  | Calls (Capability capability | Capability_method (capability, _)) ->
      Costs.make_exact_charge
        (compute_capability_amount symbolic_state ~uses:function_type.uses capability counter
           ~direct:unknown)

let is_indirect (environment : State.environment) (ty : Types.ty) variant =
  match (ty, variant) with
  | Types.Named { path; _ }, Some variant -> (
      match Interface.Definition.find_interface environment.lookups.interface path with
      | Some (Interface.Environment.Type_interface { shape = Sum variants; _ }) ->
          List.exists
            (fun (written : Types.variant) -> written.variant_name = variant && written.indirect)
            variants
      | _ -> false)
  | _ -> false

let compute_construction_amount (environment : State.environment) (ty : Types.ty) variant
    (counter : Costs.counter) =
  match counter.resource with
  | Metric (Allocations | Allocated_bytes) when not (is_indirect environment ty variant) ->
      Costs.zero
  | Metric Allocations -> Logic.int 1
  | Metric Allocated_bytes when counter.counting = Units -> Logic.int 1
  | Metric Allocated_bytes -> Logic.Symbol (Logic.Symbol.Block_bytes { type_ = ty; variant })
  | Metric Time | Calls _ -> Costs.zero

let make_static_state (symbolic_state : State.symbolic_state) source ~substitution =
  State.make_clause_state (State.enter_top_level symbolic_state) source ~substitution

let is_static ~has_own_generics (amount : Mir.formula) =
  if has_own_generics then Option.is_some (Contracts.find_integer_literal amount)
  else
    let reads_a_parameter = ref false in
    Mir.iter_formula_places
      (fun _ (place : Mir.place) ->
        match place.root with
        | Local local when List.mem local amount.parameters -> reads_a_parameter := true
        | Local _ | Constant _ | Literal _ -> ())
      amount;
    (not !reads_a_parameter)
    && not
         (Contracts.mentions_specification amount (function
           | Result | Entry _ | Visited | Final_result | Ghost _ -> true
           | Identical _ | Applied _ | Callee_cost _ | Map _ | Quantified _ | Ghost_call _
           | Ghost_sum _ ->
               false))

let find_static_bound (symbolic_state : State.symbolic_state) (metric : Language.Metric.t)
    (clauses : State.clauses) ~has_own_generics ~substitution =
  let counter = Costs.make_operand_counter metric in
  let substitution = Types.combine_substitutions substitution clauses.bindings in
  List.find_map
    (fun (cost : Mir.cost) ->
      if
        cost.amortized
        || (not (Costs.is_same_resource cost ~locals:Locals.empty counter))
        || not
             (Conditions.holds_here symbolic_state.environment symbolic_state.query ~substitution
                cost.holds_when)
      then None
      else
        match (counter.counting, cost.bound) with
        | (Units, Order_of amount | (At_most | Exactly), (At_most amount | Exactly amount))
          when is_static ~has_own_generics amount -> (
            try
              let bound =
                snd
                  (Validity.read_specification
                     (make_static_state symbolic_state clauses.callee ~substitution)
                     amount)
              in
              Some
                (match counter.counting with
                | Units -> Costs.reduce_constants bound
                | At_most | Exactly -> bound)
            with Facts.Unsupported _ -> None)
        | (Units | At_most | Exactly), (Order_of _ | At_most _ | Exactly _) -> None)
    clauses.costs

let rec drop_parameter_branches parameter_symbols (term : Logic.term) =
  if not (Logic.mentions parameter_symbols term) then Some term
  else
    match term with
    | Logic.Operation (((Add | Subtract | Multiply | Negate) as operation), arguments) ->
        let bounded = List.filter_map (drop_parameter_branches parameter_symbols) arguments in
        if List.length bounded = List.length arguments then
          Some (Logic.Operation (operation, bounded))
        else None
    | Logic.Operation (Ite, [ _; left; right ]) -> (
        match
          ( drop_parameter_branches parameter_symbols left,
            drop_parameter_branches parameter_symbols right )
        with
        | Some left, Some right -> Some (Logic.larger left right)
        | _ -> None)
    | _ -> None

let find_body_cost (symbolic_state : State.symbolic_state) (metric : Language.Metric.t) path
    (signature : Types.signature) ~substitution =
  let has_mut_parameter =
    (match signature.receiver with Some (Language.Mode.Mut, _) -> true | _ -> false)
    || List.exists
         (fun (parameter : Types.parameter_info) -> parameter.mode = Language.Mode.Mut)
         signature.parameters
  in
  match
    ( has_mut_parameter || symbolic_state.environment.lookups.list_recursion_group path <> [],
      signature.output,
      Contracts.find_source symbolic_state.environment.lookups path,
      Mir.read_code symbolic_state.environment.lookups.mir path )
  with
  | false, Types.Returns declared_output, Some (source, _, _), Some { form = code; _ } -> (
      let counter = Costs.make_operand_counter metric in
      let base = make_static_state symbolic_state source ~substitution in
      let result_type = Types.substitute_erased substitution declared_output in
      let start, parameter_symbols =
        List.fold_left
          (fun (inside, parameter_symbols) parameter ->
            match code.body.locals.(parameter) with
            | { kind = Source { local; _ }; type_; _ } ->
                let ty = Types.substitute_erased substitution type_ in
                let term = Encoding.arrive inside "parameter" ty in
                Validity.assume_valid inside ty term;
                let inside = State.bind inside (Core_local local) ty term
                and parameter_symbols =
                  match term with
                  | Logic.Symbol symbol -> symbol :: parameter_symbols
                  | _ -> parameter_symbols
                in
                (inside, parameter_symbols)
            | { kind = Temporary | Lent _; _ } -> (inside, parameter_symbols))
          (base, []) code.body.parameters
      in
      let start =
        State.set_costs ~conditional_counters:[] (State.snapshot_entry start)
          [ (counter, Cost_bounds.Path_cost.zero) ]
      in
      let find_spent () =
        match
          Lambdas.run_lambda_body
            (Ghost_state.enter ~obliges_witnesses:false start code)
            ~lambdas:code.lambdas code.body ~type_:result_type
        with
        | Some (finished, _) ->
            Option.bind (List.assoc_opt counter finished.spent)
              (fun (spent : Cost_bounds.Path_cost.t) ->
                let total =
                  Cost_bounds.Cost_expression.plus spent.charged
                    (Cost_bounds.Cost_expression.positive_part spent.step_potential_change)
                in
                match
                  ( spent.spendable_parameters,
                    List.map
                      (drop_parameter_branches parameter_symbols)
                      (Cost_bounds.Cost_expression.coefficients total) )
                with
                | [], Some exact :: monomial_coefficients
                  when List.for_all Option.is_some monomial_coefficients ->
                    Some
                      (Cost_bounds.Cost_expression.with_coefficients total
                         ((match counter.counting with
                          | Units -> Costs.reduce_constants exact
                          | At_most | Exactly -> exact)
                         :: List.filter_map Fun.id monomial_coefficients))
                | _ -> None)
        | None -> None
      in
      try find_spent () with Facts.Unsupported _ -> None)
  | _ -> None

let find_method_cost_bound (symbolic_state : State.symbolic_state) (metric : Language.Metric.t)
    (method_ : Path.t) ~trait_arguments self_type =
  let holds ty = may_hold_potential symbolic_state.environment symbolic_state.query ty in
  match method_ with
  | Method { owner = trait; name } -> (
      if Well_known.is Copyable trait then
        if is_plain symbolic_state.environment self_type && not (holds self_type) then
          Some (Cost_bounds.Cost_expression.of_exact (Costs.least_amount (Metric metric)))
        else None
      else
        let reference : Types.trait_reference = { trait; trait_arguments; associated = [] } in
        match Encoding.find_impl symbolic_state.environment reference self_type with
        | Some (impl, substitution) -> (
            let path = Path.Method { owner = impl; name } in
            match Contracts.read_signature symbolic_state.environment path with
            | Some (signature : Types.signature) -> (
                let impl_generics =
                  match
                    Interface.Definition.find_impl_interface
                      symbolic_state.environment.lookups.interface impl
                  with
                  | Some interface -> interface.impl_generics
                  | None -> []
                in
                let has_own_generics =
                  signature.capability_parameters <> []
                  || List.exists
                       (fun (generic : Types.generic) ->
                         not
                           (List.exists
                              (fun (impl_generic : Types.generic) ->
                                impl_generic.generic = generic.generic)
                              impl_generics))
                       signature.generics
                in
                let stated_bound =
                  Option.bind
                    (Contracts.find_method_contract symbolic_state.environment reference name
                       (Impl { impl; substitution }))
                    (fun contract ->
                      List.find_map
                        (fun (clauses : State.clauses) ->
                          find_static_bound symbolic_state metric clauses ~has_own_generics
                            ~substitution:
                              (if clauses.inherited then
                                 Contracts.make_trait_substitution
                                   symbolic_state.environment.lookups reference self_type
                               else substitution))
                        (Contracts.list_clause_sets contract))
                in
                match (stated_bound, impl) with
                | Some bound, _ -> Some (Cost_bounds.Cost_expression.of_exact bound)
                | None, Impl { trait = { path = trait; _ }; _ }
                  when (not has_own_generics)
                       && (Well_known.is Equal trait || Well_known.is Hash trait
                         || Well_known.is Ordered trait || Well_known.is Default trait) ->
                    find_body_cost symbolic_state metric path signature ~substitution
                | None, _ -> None)
            | None -> None)
        | None -> None)
  | _ -> None

let make_method_cost (symbolic_state : State.symbolic_state) (metric : Language.Metric.t)
    (method_ : Path.t) ~trait_arguments self_type =
  let symbol = Logic.Symbol.Method_cost { metric; method_; trait_arguments; self_type } in
  Facts.run_once_at_top_level symbolic_state (Method_cost_bound symbol) (fun top_level ->
      let least = Costs.least_amount (Metric metric) in
      Query.add_theorem top_level.query ~because:(Specifies (Logic.Symbol symbol))
        (Logic.less_equal least (Logic.Symbol symbol));
      match find_method_cost_bound top_level metric method_ ~trait_arguments self_type with
      | Some bound when Cost_bounds.Cost_expression.coefficient_count bound = 1 ->
          Query.add_theorem top_level.query ~because:Generalizes_an_execution
            (Logic.less_equal (Logic.Symbol symbol)
               (Logic.larger (Cost_bounds.Cost_expression.exact bound) least))
      | Some value -> Potentials.record_callee_cost_value top_level.query symbol value
      | None -> Counters.note_unbounded_method_cost top_level.query symbol method_ ~self_type);
  Logic.Symbol symbol

let compute_method_cost (symbolic_state : State.symbolic_state) (metric : Language.Metric.t)
    (callee : Callee.t) =
  match callee.target with
  | Definition { trait_method = Some { trait; name; self_type; _ }; _ } ->
      make_method_cost symbolic_state metric
        (Path.Method { owner = trait.trait; name })
        ~trait_arguments:trait.trait_arguments self_type
  | Definition _ | Function_value | Intrinsic _ ->
      Facts.raise_unsupported Whole_definition (Metric_of_non_trait_method metric)

let find_order_clause (contract : State.contract option) (metric : Language.Metric.t) =
  Option.bind contract (fun contract ->
      let rec find_in offset = function
        | [] -> None
        | (clause_set : State.clauses) :: later -> (
            match
              List.find_index
                (fun (cost : Mir.cost) ->
                  cost.resource = Metric metric
                  && (match cost.bound with Order_of _ -> true | At_most _ | Exactly _ -> false)
                  && cost.holds_when = [] && not cost.expected)
                clause_set.costs
            with
            | Some index -> Some (offset + index)
            | None -> find_in (offset + List.length clause_set.costs) later)
      in
      find_in 0 (Contracts.list_clause_sets contract))

let record_callee_cost_value (query : Query.t) atom (definition : Callee.definition) metric =
  Option.iter
    (fun clause ->
      Potentials.record_callee_cost_value query atom
        (Cost_bounds.domination_constant { owner = Named_function definition.path; clause }))
    (find_order_clause definition.contract metric)

let compute_callee_cost (symbolic_state : State.symbolic_state) (metric : Language.Metric.t)
    (callee : Callee.t) =
  match callee.target with
  | Definition definition -> (
      let environment = symbolic_state.environment in
      if
        Path.equal definition.path environment.current
        || Path.equal definition.path environment.node
        || List.exists (Path.equal definition.path)
             (environment.lookups.list_recursion_group environment.node)
      then Facts.raise_unsupported Whole_definition (Callee_cost_in_recursion_cycle metric);
      match definition.trait_method with
      | Some ({ evidence; _ } : Callee.trait_method) ->
          let term = compute_method_cost symbolic_state metric callee in
          (match (evidence, term) with
          | Bound, _ -> ()
          | (Impl _ | Derived_for_view _), Logic.Symbol atom ->
              record_callee_cost_value symbolic_state.query atom definition metric
          | (Impl _ | Derived_for_view _), _ -> ());
          term
      | None ->
          let atom = Logic.Symbol.Callee_cost { metric; callee = definition.path } in
          Facts.add_theorem symbolic_state ~because:(Specifies (Logic.Symbol atom))
            (Logic.less_equal (Costs.least_amount (Metric metric)) (Logic.Symbol atom));
          record_callee_cost_value symbolic_state.query atom definition metric;
          Logic.Symbol atom)
  | Function_value | Intrinsic _ ->
      Facts.raise_unsupported Whole_definition (Metric_of_non_trait_method metric)

let has_method_cost (environment : State.environment) (definition : Callee.definition) =
  match definition.trait_method with
  | Some { evidence = Bound; _ } -> true
  | Some { evidence = Impl _ | Derived_for_view _; _ } -> (
      match Contracts.read_signature environment definition.path with
      | Some (signature : Types.signature) -> Types.terminates signature.uses
      | None -> true)
  | None -> false

let spend_copy ?literal (symbolic_state : State.symbolic_state) ~(declared : Types.ty) term =
  let ty = Types.erase_views declared in
  let literal =
    match (literal, ty) with
    | Some (Language.Literal.Elements _), Types.Named { arguments = [ Types.Type element ]; _ }
      when not (is_plain symbolic_state.environment element) ->
        None
    | literal, _ -> literal
  in
  if
    symbolic_state.spent = []
    || is_plain symbolic_state.environment ty
       && not (may_hold_potential symbolic_state.environment symbolic_state.query declared)
  then symbolic_state
  else
    let declare_copy_cost_of metric copied =
      make_method_cost symbolic_state metric
        (Well_known.make_method_path Copyable_copy)
        ~trait_arguments:[] copied
    in
    let declare_copy_cost metric = declare_copy_cost_of metric ty in
    let compute_elements_cost metric =
      Option.map
        (fun ({ element; model_of; _ } : Potentials.buffer) ->
          let per_element =
            if
              is_plain symbolic_state.environment
                (Potentials.find_declared_element (Types.strip_view declared) ~erased:element)
            then Costs.least_amount (Metric metric)
            else declare_copy_cost_of metric element
          in
          Logic.multiply (Models.make_sequence_length element (model_of term)) per_element)
        (Potentials.find_buffer symbolic_state.environment symbolic_state.query ty)
    in
    Counters.spend_charges symbolic_state (fun (counter : Costs.counter) ->
        let make_unknown () = Counters.declare_unknown_amount symbolic_state counter in
        {
          spendable_parameters = [];
          amount =
            (Potentials.read_cost_expression symbolic_state.query
            @@
            match (literal, counter.resource, counter.counting) with
            | None, Metric Time, Units -> (
                match compute_elements_cost Time with
                | Some cost -> Logic.add cost (Logic.int 1)
                | None -> Logic.add (declare_copy_cost Time) (Logic.int 1))
            | Some _, Metric Time, Units -> Logic.int 1
            | Some literal, Metric (Allocations | Allocated_bytes), Units
            | Some literal, Metric Allocations, _ ->
                Logic.int
                  (match literal with Text "" | Elements [] -> 0 | Text _ | Elements _ -> 1)
            | Some (Text text), Metric Allocated_bytes, (At_most | Exactly) ->
                Logic.int (String.length text)
            | Some (Elements _), Metric Allocated_bytes, (At_most | Exactly) -> make_unknown ()
            | Some _, Calls _, _ -> Costs.zero
            | None, Metric Allocations, _ ->
                let cost =
                  match compute_elements_cost Allocations with
                  | Some cost -> Logic.add cost (Logic.int 1)
                  | None -> declare_copy_cost Allocations
                in
                compute_amount_within symbolic_state counter cost
            | None, Metric Allocated_bytes, _ ->
                compute_amount_within symbolic_state counter (declare_copy_cost Allocated_bytes)
            | _, Metric Time, (At_most | Exactly) | None, Calls _, _ -> make_unknown ());
        })

let spend_wait_for_tasks (symbolic_state : State.symbolic_state) =
  Counters.spend symbolic_state (fun (counter : Costs.counter) ->
      match counter.resource with
      | Metric Time -> Counters.declare_unknown_amount symbolic_state counter
      | Metric (Allocations | Allocated_bytes) | Calls _ -> Costs.zero)

let spend_contract_call ~(before : State.symbolic_state) ~(after : State.symbolic_state)
    (site : Invocation.site) (callee : Callee.t) (definition : Callee.definition)
    (contract : State.contract) (values : State.passed list) ~is_recursive ~bind_state =
  let declared_clauses = Contracts.list_clause_sets contract in
  let method_cost =
    lazy
      (if has_method_cost before.environment definition then
         Some (fun metric -> compute_method_cost before metric callee)
       else None)
  in
  let states_metric_cost metric =
    List.exists
      (fun (clauses : State.clauses) ->
        List.exists (fun (cost : Mir.cost) -> cost.resource = Metric metric) clauses.costs)
      declared_clauses
  in
  let note_amount (counter : Costs.counter) (charge : Costs.charge) =
    match counter.resource with
    | Metric metric when Facts.is_home before ->
        let private_state = Query.read_private_state before.query private_state in
        private_state.call_amounts <-
          {
            call = Facts.quote before.source site.origin;
            callee = definition.path;
            states_cost = Option.is_some (Lazy.force method_cost) || states_metric_cost metric;
            counter;
            charge = charge.amount;
          }
          :: private_state.call_amounts
    | Metric _ | Calls _ -> ()
  in
  Counters.spend_charges after ~note:note_amount (fun counter ->
      compute_callee_amount ?method_cost:(Lazy.force method_cost)
        ?capability_method:definition.capability_method ~is_recursive ~callee:definition.path
        ~clauses:declared_clauses ~bind_state before.query after ~uses:callee.uses ~values counter)

let spend_call_without_a_contract (symbolic_state : State.symbolic_state) (callee : Callee.t) values
    =
  let capability_method =
    match callee.target with
    | Definition { capability_method; _ } -> capability_method
    | Function_value | Intrinsic _ -> None
  in
  Counters.spend_charges symbolic_state
    (compute_callee_amount ?capability_method symbolic_state.query symbolic_state ~uses:callee.uses
       ~values)

let spend_indirect_call ~(after : State.symbolic_state) ~location function_type called values =
  Counters.spend_charges after
    (compute_function_value_amount after ~location function_type called ~values)

let measure_intrinsic_change (symbolic_state : State.symbolic_state) (values : State.passed list)
    ~changed ~result_type ~result =
  let potential_of ty term = Potentials.compute_potential symbolic_state ty term in
  let sum = List.fold_left Cost_bounds.Cost_expression.plus Cost_bounds.Cost_expression.zero in
  ( sum
      (List.filter_map
         (fun (passed : State.passed) ->
           match passed.mode with
           | Language.Mode.Mut | Own -> Some (potential_of passed.type_ passed.term)
           | Read -> None)
         values),
    sum
      (potential_of result_type result
      :: List.filter_map
           (fun (passed : State.passed) ->
             match passed.mode with
             | Language.Mode.Mut ->
                 Option.map (potential_of passed.type_) (List.assoc_opt passed.position changed)
             | Own | Read -> None)
           values) )

let spend_intrinsic (symbolic_state : State.symbolic_state) operation values ~changed ~result_type
    ~result =
  let spent =
    Counters.spend symbolic_state (compute_intrinsic_amount symbolic_state operation values)
  in
  if Intrinsics.keeps_potential operation || not (Counters.counts_metric spent) then spent
  else
    match measure_intrinsic_change symbolic_state values ~changed ~result_type ~result with
    | before, after -> Counters.record_potential_change spent ~before ~after
    | exception Facts.Unsupported _ ->
        Counters.spend spent (fun (counter : Costs.counter) ->
            match counter.resource with
            | Metric _ -> Counters.declare_unknown_amount spent counter
            | Calls _ -> Costs.zero)
