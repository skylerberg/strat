type promise = {
  counter : Costs.counter;
  clause : Mir.cost;
  written_in : Env.source;
  inherited : bool;
}

type call_kind =
  | Contract_call of {
      source : Env.source;
      origin : Core.origin;
      definition : Callee.definition;
      contract : Contracts.contract;
      changed : (int * Logic.term) list;
      result : Logic.term;
      result_type : Types.ty;
      final : Logic.term option;
      is_recursive : bool;
      eval_clause : Contracts.clauses -> Mir.formula -> Logic.term;
    }
  | Without_contract

let is_plain (env : Env.t) ty =
  Interface.Impls.is_plain env.lookups.interface ~list_bounds:env.bounds ty

let list_promises (env : Env.t) (source : Env.source) locals (costs : Mir.cost list) ~inherited
    ~counts_provider_potential =
  List.filter_map
    (fun (clause : Mir.cost) ->
      match Conditions.decide env ~substitution:Types.no_substitution clause.holds_when with
      | Elsewhere _ -> None
      | Always | In_run _ ->
          Option.map
            (fun resource ->
              let amortized =
                clause.amortized
                || counts_provider_potential
                   && match clause.bound with Order_of _ -> true | _ -> false
              in
              let counter : Costs.counter =
                { resource; counting = Costs.classify_counting clause; amortized }
              in
              { counter; clause; written_in = source; inherited })
            (Costs.find_resource clause ~locals))
    costs

let list_loop_counters (env : Env.t) locals (body : Mir.body) =
  let rec visit acc (block : Mir.block) =
    List.fold_left
      (fun acc (stmt : Mir.statement) ->
        let acc =
          match stmt.kind with
          | While { loop; _ } | For { loop; _ } ->
              List.fold_left
                (fun acc -> function
                  | Mir.Cost clause -> (
                      match
                        ( Conditions.decide env ~substitution:Types.no_substitution clause.holds_when,
                          Costs.find_resource clause ~locals )
                      with
                      | (Always | In_run _), Some resource ->
                          let counter : Costs.counter =
                            {
                              resource;
                              counting = Costs.classify_counting clause;
                              amortized = clause.amortized;
                            }
                          in
                          (counter, clause.holds_when) :: acc
                      | _ -> acc)
                  | Mir.Invariant _ | Decreases _ -> acc)
                acc loop.clauses
          | _ -> acc
        in
        List.fold_left visit acc (Mir.list_nested_blocks stmt))
      acc block.statements
  in
  List.rev (visit [] body.code)

let collect_blocked_holders (env : Env.t) (symbols : Symbols.t) substitution
    (promises : promise list) (body : Mir.body option) =
  let metrics =
    List.filter_map
      (fun (promise : promise) ->
        match (promise.counter.amortized, promise.counter.resource) with
        | true, Metric metric -> Some metric
        | _ -> None)
      promises
  in
  match (metrics, body) with
  | [], _ | _, None -> []
  | metrics, Some body ->
      let blocked = ref [] in
      let add_held types =
        let reached =
          List.concat_map (Costs.list_reached_types env)
            (List.filter (Potentials.may_hold_potential env symbols) types)
        in
        if reached <> [] then blocked := Costs.whole_values :: (reached @ !blocked)
      in
      let check_call ~lends (call : Mir.call) result_ty_opt =
        let callee =
          Callee.resolve env substitution call.callee.target ~lends ~uses:call.callee.uses
        in
        let arg_types =
          List.filter_map
            (fun (arg : Mir.argument) ->
              match arg.mode with
              | Mut | Own ->
                  Some
                    (Encoding.substitute_declared_type env substitution
                       (Mir.extract_operand_type arg.value))
              | Read -> None)
            call.arguments
        in
        let blocks =
          match callee.target with
          | Definition def ->
              List.exists
                (fun metric ->
                  let has_method_cost =
                    metric = Language.Metric.Time && Method_costs.has_method_cost env def
                  in
                  let metric_costs =
                    List.concat_map
                      (fun (clauses : Contracts.clauses) ->
                        List.filter
                          (fun (cost : Mir.cost) -> cost.resource = Metric metric)
                          clauses.costs)
                      (Option.fold ~none:[] ~some:Contracts.list_clause_sets def.contract)
                  in
                  has_method_cost
                  || Option.is_some def.capability_method
                     && List.exists
                          (fun (cost : Mir.cost) ->
                            match cost.bound with Order_of _ -> true | _ -> false)
                          metric_costs
                  || List.exists (fun (cost : Mir.cost) -> cost.amortized) metric_costs
                  || (metric_costs = [] && not has_method_cost))
                metrics
          | Function_value -> (
              match call.callee.target with
              | Indirect operand -> (
                  match
                    Encoding.substitute_type env substitution (Mir.extract_operand_type operand)
                  with
                  | Types.Function fn_ty ->
                      List.exists
                        (fun metric ->
                          Costs.list_stated_bounds fn_ty.costs metric ~amortized:true <> [])
                        metrics
                  | _ -> false)
              | _ -> false)
          | Intrinsic { operation; _ } ->
              let info = Intrinsic.classify_cost operation in
              List.exists
                (function
                  | Language.Metric.Time -> info.time <> Constant_time
                  | Allocations | Allocated_bytes -> info.allocations <> No_allocations)
                metrics
        in
        if blocks then add_held (Option.to_list result_ty_opt @ arg_types)
      in
      let rec visit (block : Mir.block) =
        List.iter
          (fun (stmt : Mir.statement) ->
            (match stmt.kind with
            | Basic (Call { destination; call }) ->
                let result_ty =
                  Option.map
                    (fun place ->
                      Encoding.compute_declared_place_type env substitution body.locals place)
                    destination
                in
                check_call ~lends:None call result_ty
            | Basic (Lend { part; call }) ->
                let lends =
                  match body.locals.(part).kind with
                  | Lent mode | Source { mode; _ } -> Some mode
                  | Temporary -> Some Read
                in
                check_call ~lends call
                  (Some
                     (Encoding.substitute_declared_type env substitution body.locals.(part).type_))
            | Basic (Assign { value = Copy operand; _ }) when List.mem Language.Metric.Time metrics
              ->
                let declared =
                  Encoding.substitute_declared_type env substitution
                    (Mir.extract_operand_type operand)
                in
                let erased = Types.erase_views declared in
                if
                  (not (is_plain env erased))
                  && Option.is_none (Potentials.find_buffer env symbols erased)
                then add_held [ declared ]
            | Basic
                (Assign
                   {
                     value =
                       Operand
                         ( Use { place = { root = Literal { type_; _ }; projections = [] }; _ }
                         | Take { place = { root = Literal { type_; _ }; projections = [] }; _ } );
                     _;
                   })
              when List.mem Language.Metric.Time metrics ->
                let declared = Encoding.substitute_declared_type env substitution type_ in
                if not (is_plain env (Types.erase_views declared)) then add_held [ declared ]
            | _ -> ());
            List.iter visit (Mir.list_nested_blocks stmt))
          block.statements
      in
      visit body.code;
      List.sort_uniq String.compare !blocked

let create_tracker ?(enclosing : State.cost_tracker option) (env : Env.t) (symbols : Symbols.t)
    ~substitution ~(promises : promise list) ~body : State.cost_tracker =
  let call_targets =
    List.filter_map
      (fun (promise : promise) ->
        match (promise.clause.resource, promise.counter.resource) with
        | Calls (Function_parameter local), Calls (Through term) -> Some (term, local)
        | _ -> None)
      promises
  and own_bounded =
    List.filter_map
      (fun (promise : promise) ->
        if promise.counter.counting = Units then Some promise.counter else None)
      promises
  in
  let bounded_counters, recursive_costs_assumed =
    match enclosing with
    | Some parent -> (own_bounded @ parent.bounded_counters, parent.recursive_costs_assumed)
    | None -> (own_bounded, ref 0)
  in
  {
    blocked_holders = collect_blocked_holders env symbols substitution promises body;
    call_targets;
    bounded_counters;
    call_amounts = [];
    recursive_costs_assumed;
  }

let list_call_amounts (tracker : State.cost_tracker) = List.rev tracker.call_amounts

let record_call_amount (tracker : State.cost_tracker) amount =
  tracker.call_amounts <- amount :: tracker.call_amounts

let count_recursive_costs_assumed (tracker : State.cost_tracker) =
  !(tracker.recursive_costs_assumed)

let note_recursive_cost_assumed (tracker : State.cost_tracker) =
  tracker.recursive_costs_assumed := !(tracker.recursive_costs_assumed) + 1

let is_bounded_counter (tracker : State.cost_tracker) counter =
  List.mem counter tracker.bounded_counters

let formula_mentions_result (formula : Mir.formula) =
  let mentions_result = ref false in
  Mir.iter_formula
    (fun (stmt : Mir.statement) ->
      match stmt.kind with
      | Basic (Assign { value = Specification Result; _ }) -> mentions_result := true
      | _ -> ())
    formula;
  !mentions_result

let check_promise_amounts (start : State.t) (promises : promise list) ~output =
  List.iter
    (fun (promise : promise) ->
      if not promise.inherited then
        let amount_formula =
          match promise.clause.bound with Order_of f | At_most f | Exactly f -> f
        in
        let result =
          if formula_mentions_result amount_formula then
            Option.map
              (fun ty -> Symbols.fresh (State.symbols start) "result" (Encoding.sort_of ty))
              output
          else None
        in
        let eval_state =
          State.in_spec ~source:promise.written_in ?result ~holds_when:promise.clause.holds_when
            start
        in
        ignore (State.eval_formula eval_state ~emit_checks:true amount_formula))
    promises

let check_promise ?cited ~substitution (clause_entry_state : State.t) (promise : promise)
    ~(at : State.t) ~result ~final_result ~location =
  let holds_when = promise.clause.holds_when in
  match Conditions.decide at.env ~substitution holds_when with
  | Elsewhere _ -> ()
  | Always | In_run _ ->
      let spent = State.lookup_spent at promise.counter in
      let amount_formula =
        match promise.clause.bound with Order_of f | At_most f | Exactly f -> f
      in
      let substituted_holds_when = Types.substitute_condition substitution holds_when in
      let eval_state =
        State.in_spec ~source:promise.written_in ~substitution ?result ?final_result
          ~holds_when:substituted_holds_when
          { clause_entry_state with sink = at.sink; condition = at.condition }
      in
      let amount = State.eval_formula eval_state ~emit_checks:true amount_formula in
      let goal =
        match promise.counter.counting with
        | Units -> Logic.less_equal spent (Costs.bound amount)
        | Exactly -> Logic.equal spent amount
        | At_most -> Logic.less_equal spent amount
      in
      let counting : Catalog.Prover.counting =
        match promise.counter.counting with Units | At_most -> Upper_bound | Exactly -> Exact
      and clause = Env.quote promise.written_in promise.clause.origin in
      let obligation : Catalog.Prover.obligation =
        Cost_promise
          {
            unstated = [];
            promise =
              (if promise.inherited then
                 Inherited_promise
                   { counting; promiser = Contracts.find_promiser promise.written_in; clause }
               else Own_promise { counting; clause });
          }
      in
      State.assert_ at
        (Check.make ?cited ~holds_when:substituted_holds_when ~cost_comparison:(spent, amount)
           location obligation goal)

let with_tracker (state : State.t) f =
  if state.is_ghost || State.is_spec state || state.costs.spent = [] then state
  else match state.charges with Some tracker -> f tracker | None -> state

let find_call_target (tracker : State.cost_tracker) target =
  List.find_map
    (fun (term, local) -> if term = target then Some local else None)
    tracker.call_targets

let make_may_be_target (tracker : State.cost_tracker) (state : State.t) term ty target =
  if term = target then Logic.Boolean true
  else
    match
      Option.bind (find_call_target tracker target) (fun local ->
          Locals.find_opt (Locals.Core_local local) state.types)
    with
    | Some target_ty when Encoding.sort_of ty = Encoding.sort_of target_ty ->
        Logic.equal term target
    | _ -> Logic.Boolean false

let lambda_captures_target (tracker : State.cost_tracker) (state : State.t) lambda target =
  match (Tables.Term_table.find_opt state.lambda_costs lambda, find_call_target tracker target) with
  | Some record, Some local -> List.mem local record.captures
  | _ -> false

let passes_recursive_lambda (state : State.t) (values : State.passed_arg list) =
  List.exists
    (fun (arg : State.passed_arg) ->
      match Tables.Term_table.find_opt state.lambda_costs arg.term with
      | Some record -> record.assumes_recursive_costs
      | None -> false)
    values

let plain_charge amount : Costs.charge = { amount; counted = No_potential }

let declare_bounded_amount (state : State.t) bound =
  let amount = Symbols.fresh (State.symbols state) "cost.bounded" Logic.Int in
  State.assume_raw state Logic.(less_equal (int 0) amount &&& less_equal amount bound);
  amount

let declare_unknown_amount (state : State.t) (counter : Costs.counter) =
  let amount = Symbols.fresh (State.symbols state) "cost.unknown" Logic.Int in
  State.assume_raw state (Logic.less_equal (Costs.least_amount counter.resource) amount);
  amount

let bound_amount (state : State.t) (counter : Costs.counter) bound =
  if counter.counting = Exactly then declare_bounded_amount state bound else bound

let unknown_charge state counter =
  Costs.make_counted_charge counter (declare_unknown_amount state counter)

let eval_declared_potential (state : State.t) ty term =
  let potential, assumptions =
    Potentials.compute_declared_potential state.env ~eval_formula:(State.eval_theory_formula state)
      ty term
  in
  List.iter (State.assume_raw state) assumptions;
  potential

let spend_potential_delta (state : State.t) delta =
  if delta = Costs.zero then state
  else
    State.spend state (fun (counter : Costs.counter) ->
        match (counter.resource, counter.counting) with
        | Metric Time, Units when counter.amortized -> delta
        | _ -> Costs.zero)

let spend_operation (tracker : State.cost_tracker) ~(after : State.t) ?(note = fun _ _ -> ())
    ~potential_change (charge_of : Costs.counter -> Costs.charge) =
  if after.costs.spent = [] then after
  else
    let potential_change = Option.map Lazy.from_fun potential_change in
    let find_change () =
      match Option.map Lazy.force potential_change with
      | change -> change
      | exception Env.Unsupported _ -> None
    in
    State.spend after (fun (counter : Costs.counter) ->
        let charge = charge_of counter in
        let tracks_potential = counter.resource = Metric Time && counter.counting = Units in
        let amount =
          if not tracks_potential then charge.amount
          else
            match (charge.counted, counter.amortized) with
            | No_potential, false | (Potential_change | Potential_growth), true -> charge.amount
            | No_potential, true -> (
                match find_change () with
                | Some delta ->
                    Logic.add charge.amount
                      (Costs.count_whole_potential ~blocked_holders:tracker.blocked_holders delta)
                | None -> declare_unknown_amount after counter)
            | Potential_change, false -> (
                match find_change () with
                | Some delta -> Logic.subtract charge.amount (Costs.make_potential_credit delta)
                | None -> declare_unknown_amount after counter)
            | Potential_growth, false -> (
                match find_change () with
                | Some delta ->
                    Logic.subtract charge.amount
                      (Costs.make_potential_credit (Logic.at_least_zero delta))
                | None -> charge.amount)
        in
        note counter amount;
        amount)

let spend_step (state : State.t) =
  if state.is_ghost || State.is_spec state || state.costs.spent = [] then state
  else
    State.spend state (fun (counter : Costs.counter) ->
        match (counter.resource, counter.counting) with
        | Metric Time, Units -> Logic.int 1
        | _ -> Costs.zero)

let is_indirect (env : Env.t) (ty : Types.ty) variant =
  match (ty, variant) with
  | Types.Named { path; _ }, Some variant -> (
      match Interface.Definition.find_interface env.lookups.interface path with
      | Some (Interface.Environment.Type_interface { shape = Sum variants; _ }) ->
          List.exists (fun (v : Types.variant) -> v.variant_name = variant && v.indirect) variants
      | _ -> false)
  | _ -> false

let spend_construction (state : State.t) (ty : Types.ty) variant =
  with_tracker state (fun _ ->
      if not (is_indirect state.env ty variant) then state
      else
        State.spend state (fun (counter : Costs.counter) ->
            match counter.resource with
            | Metric Allocations -> Logic.int 1
            | Metric Allocated_bytes ->
                Logic.Apply (Logic.Symbol.Block_bytes { type_ = Types.erase_views ty; variant }, [])
            | Metric Time | Calls _ -> Costs.zero))

let spend_declared_potential (state : State.t) ty term =
  with_tracker state (fun tracker ->
      if not (Potentials.has_declared_potential state.env ty) then state
      else
        spend_potential_delta state
          (Costs.count_declared_potential ~blocked_holders:tracker.blocked_holders ~of_:ty
             (eval_declared_potential state ty term)))

let spend_enclosing_change ~before ~(after : State.t) alternatives ~place_type ~read =
  with_tracker after (fun tracker ->
      let parts =
        List.filter
          (fun (_, (place : Mir.place)) ->
            place.projections <> [] && match place.root with Local _ -> true | _ -> false)
          alternatives
      in
      if
        parts = []
        || not
             (List.exists
                (fun ((counter : Costs.counter), _) -> counter.amortized)
                after.costs.spent)
      then after
      else
        let measure at prefix =
          let ty = place_type at prefix in
          if Potentials.has_declared_potential after.env ty then
            eval_declared_potential after ty (read at prefix)
          else Costs.zero
        in
        let delta =
          List.fold_left
            (fun acc (guard, (place : Mir.place)) ->
              let place_delta =
                snd
                  (List.fold_left
                     (fun (prefix, total) (proj : Mir.projection) ->
                       let base = { place with projections = prefix } in
                       let total =
                         match proj with
                         | Field _ | Variant_field _ ->
                             let diff = Logic.subtract (measure after base) (measure before base) in
                             Logic.add total
                               (Costs.count_declared_potential
                                  ~blocked_holders:tracker.blocked_holders
                                  ~of_:(place_type after base) diff)
                         | Element _ | Range _ -> total
                       in
                       (prefix @ [ proj ], total))
                     ([], Costs.zero) place.projections)
              in
              Logic.add acc (Costs.make_conditional_amount guard place_delta))
            Costs.zero parts
        in
        spend_potential_delta after delta)

let spend_forgotten roots ~(before : State.t) ~(after : State.t) =
  with_tracker after (fun tracker ->
      let env = after.env and symbols = State.symbols after in
      let measure (at : State.t) =
        List.fold_left
          (fun acc (key, ty) ->
            match Locals.find_opt key at.locals with
            | Some term when Potentials.may_hold_potential env symbols ty ->
                Logic.add acc (Potentials.compute_potential env symbols ty term)
            | _ -> acc)
          Costs.zero roots
      in
      let delta = Logic.subtract (Logic.at_least_zero (measure after)) (measure before) in
      if delta = Costs.zero then after
      else
        let counted = Costs.count_whole_potential ~blocked_holders:tracker.blocked_holders delta in
        State.spend after (fun (counter : Costs.counter) ->
            if counter.amortized then counted else Costs.zero))

let spend_provided (state : State.t) potential =
  if state.is_ghost || State.is_spec state || state.costs.spent = [] then state
  else
    State.spend state (fun (counter : Costs.counter) ->
        if counter.amortized || counter.counting <> Units then Costs.zero else Lazy.force potential)

let spend_wait_for_tasks (state : State.t) =
  with_tracker state (fun _ ->
      State.spend state (fun (counter : Costs.counter) ->
          match counter.resource with
          | Metric Time -> declare_unknown_amount state counter
          | Metric (Allocations | Allocated_bytes) | Calls _ -> Costs.zero))

let spend_copy ?literal (state : State.t) ~(declared : Types.ty) term =
  with_tracker state (fun tracker ->
      let env = state.env and symbols = State.symbols state in
      let ty = Types.erase_views declared in
      let literal =
        match (literal, ty) with
        | Some (Language.Literal.Elements _), Types.Named { arguments = [ Types.Type elem ]; _ }
          when not (is_plain env elem) ->
            None
        | lit, _ -> lit
      in
      if is_plain env ty && not (Potentials.may_hold_potential env symbols declared) then state
      else
        let copy_cost metric copied =
          Method_costs.make_method_cost metric
            (Well_known.make_method_path Copyable_copy)
            ~trait_arguments:[] copied
        in
        let elements_cost metric =
          Option.map
            (fun ({ element; model_of; _ } : Potentials.buffer) ->
              let per =
                if
                  is_plain env
                    (Potentials.find_declared_element (Types.strip_view declared) ~erased:element)
                then Costs.least_amount (Metric metric)
                else copy_cost metric element
              in
              Logic.multiply (Sequences.make_length element (model_of term)) per)
            (Potentials.find_buffer env symbols ty)
        in
        spend_operation tracker ~after:state
          ~potential_change:
            (Some (fun () -> Potentials.compute_potential env symbols declared term))
          (fun (counter : Costs.counter) ->
            match (literal, counter.resource, counter.counting) with
            | None, Metric Time, Units -> (
                match elements_cost Time with
                | Some cost -> plain_charge (Logic.add cost (Logic.int 1))
                | None ->
                    {
                      amount = Logic.add (copy_cost Time ty) (Logic.int 1);
                      counted = Potential_change;
                    })
            | Some _, Metric Time, Units -> { amount = Logic.int 1; counted = Potential_change }
            | Some lit, Metric (Allocations | Allocated_bytes), Units
            | Some lit, Metric Allocations, _ ->
                plain_charge
                  (Logic.int
                     (match lit with Text "" | Elements [] -> 0 | Text _ | Elements _ -> 1))
            | Some (Text text), Metric Allocated_bytes, (At_most | Exactly) ->
                plain_charge (Logic.int (String.length text))
            | Some _, Calls _, _ -> Costs.make_counted_charge counter Costs.zero
            | None, Metric Allocations, _ ->
                let cost =
                  match elements_cost Allocations with
                  | Some c -> Logic.add c (Logic.int 1)
                  | None -> copy_cost Allocations ty
                in
                plain_charge (bound_amount state counter cost)
            | None, Metric Allocated_bytes, _ ->
                plain_charge (bound_amount state counter (copy_cost Allocated_bytes ty))
            | _ -> Costs.make_counted_charge counter (declare_unknown_amount state counter)))

let rec list_providers = function
  | [] -> []
  | block :: outer ->
      List.map
        (fun provider -> (provider, outer))
        (List.concat_map (fun (provided : Mir.provided) -> provided.provides) block)
      @ list_providers outer

let compute_capability_amount (state : State.t) ~uses capability counter ~direct =
  let env = state.env in
  let rec reach enclosing cap_set =
    let providers = list_providers enclosing in
    let find_provider used =
      List.find_opt
        (fun ((provided : Core.provided), _) -> Path.equal provided.capability used)
        providers
    in
    let reach_through ((provided : Core.provided), outer) =
      match Interface.Definition.find_impl_interface env.lookups.interface provided.impl with
      | Some impl ->
          if reach outer (Types.substitute_capabilities provided.arguments impl.impl_uses) = 0 then
            0
          else 2
      | None -> Env.raise_bug "the provided `%s` has no interface" (Path.show provided.impl)
    in
    List.fold_left
      (fun acc used ->
        max acc
          (match Types.find_base used with
          | Types.Built_in _ -> if used = Types.make_capability capability then 1 else 0
          | Types.Capability path -> (
              match find_provider path with
              | Some provider -> reach_through provider
              | None -> if Path.equal path capability then 1 else 0)
          | Capability_parameter _ | Capability_projection _ | Capability_variable _ ->
              List.fold_left
                (fun best provider -> max best (reach_through provider))
                (if Option.is_some (find_provider capability) then 0 else 1)
                providers
          | Capability_error _ | Capability_unless _ | Capability_unless_values _ -> 0))
      0 (Types.list_capabilities cap_set)
  in
  match reach state.provided_blocks uses with
  | 0 -> Costs.zero
  | 1 -> direct ()
  | _ -> declare_unknown_amount state counter

let find_matching_cost_clauses clauses (values : State.passed_arg list) (counter : Costs.counter) =
  List.find_map
    (fun (clause_set : Contracts.clauses) ->
      let clause_locals =
        List.fold_left
          (fun map (index, (param : Mir.parameter)) ->
            match List.find_opt (fun (arg : State.passed_arg) -> arg.position = index) values with
            | Some arg -> Locals.add (Locals.Core_local param.local) arg.term map
            | None -> map)
          Locals.empty
          (List.mapi (fun index param -> (index, param)) clause_set.parameters)
      in
      match
        List.filter_map
          (fun cost ->
            if Costs.is_same_resource cost ~locals:clause_locals counter then Some (clause_set, cost)
            else None)
          clause_set.costs
      with
      | [] -> None
      | matched ->
          let amort, plain =
            List.partition (fun (_, (cost : Mir.cost)) -> cost.amortized) matched
          in
          Some (if counter.amortized then amort @ plain else plain @ amort))
    clauses

let eval_cost_bound (state : State.t) ~eval_clause ~counts_provider_potential ~is_rec_call
    (counter : Costs.counter) (clause_set, (cost : Mir.cost)) : Costs.charge =
  let exact_target =
    match (cost.resource, counter.resource) with
    | Calls (Capability _), Calls (Capability_method _) -> false
    | _ -> true
  in
  let counts_pot =
    cost.amortized
    || (counts_provider_potential && match cost.bound with Order_of _ -> true | _ -> false)
  in
  let raw =
    match cost.bound with Order_of f | At_most f | Exactly f -> eval_clause clause_set f
  in
  let amount =
    match (cost.bound, counter.counting) with
    | Order_of _, Units when is_rec_call ->
        let hyp = Logic.at_least_zero (Costs.bound raw) in
        if counter.resource = Metric Time then Logic.add hyp (Logic.int 1) else hyp
    | Order_of _, Units ->
        let units =
          Costs.units (if counts_pot <> counter.amortized then raw else Costs.reduce_constants raw)
        in
        if exact_target then units else declare_bounded_amount state units
    | (At_most _ | Exactly _), Units -> Logic.at_least_zero raw
    | At_most _, (At_most | Exactly) -> declare_bounded_amount state raw
    | Exactly _, (At_most | Exactly) ->
        if exact_target then raw else declare_bounded_amount state raw
    | Order_of _, (At_most | Exactly) -> declare_unknown_amount state counter
  in
  { amount; counted = (if counts_pot then Potential_change else No_potential) }

let compute_callee_amount ?method_cost ?capability_method ?(is_recursive = false) ?(clauses = [])
    ?(eval_clause = fun _ _ -> Costs.zero) ?(counts_provider_potential = false)
    (tracker : State.cost_tracker) (after : State.t) ~uses ~(values : State.passed_arg list)
    (counter : Costs.counter) =
  let counted amount = Costs.make_counted_charge counter amount in
  let unknown () = declare_unknown_amount after counter in
  match (capability_method, counter.resource) with
  | Some (capability, name), Calls (Capability counted_cap | Capability_method (counted_cap, _)) ->
      counted
        (compute_capability_amount after ~uses counted_cap counter ~direct:(fun () ->
             match counter.resource with
             | _ when not (Path.equal counted_cap capability) -> unknown ()
             | Calls (Capability_method (_, method_name)) when method_name <> name -> Costs.zero
             | _ -> Logic.int 1))
  | Some _, Calls (Through _) -> counted Costs.zero
  | _ -> (
      if is_recursive && counter.counting = Units then note_recursive_cost_assumed tracker;
      let is_rec_call =
        is_recursive && counter.counting = Units && is_bounded_counter tracker counter
      in
      let eval_bound =
        eval_cost_bound after ~eval_clause ~counts_provider_potential ~is_rec_call counter
      in
      if counter.counting = Units && (not is_rec_call) && passes_recursive_lambda after values then
        counted (unknown ())
      else
        match counter.resource with
        | Calls (Capability cap | Capability_method (cap, _)) ->
            counted
              (compute_capability_amount after ~uses cap counter ~direct:(fun () ->
                   match find_matching_cost_clauses clauses values counter with
                   | Some (first :: _) -> (eval_bound first).amount
                   | Some [] | None -> unknown ()))
        | Calls (Through term) -> (
            let reaches =
              Logic.disjunction
                (List.filter_map
                   (fun (arg : State.passed_arg) ->
                     if lambda_captures_target tracker after arg.term term then
                       Some (Logic.Boolean true)
                     else
                       match make_may_be_target tracker after arg.term arg.type_ term with
                       | Logic.Boolean false -> None
                       | cond -> Some cond)
                   values)
            in
            match reaches with
            | Logic.Boolean false -> counted Costs.zero
            | reaches ->
                let receiving = List.filter (fun (arg : State.passed_arg) -> arg.term = term) values
                and captured =
                  List.exists
                    (fun (arg : State.passed_arg) ->
                      lambda_captures_target tracker after arg.term term)
                    values
                in
                counted
                  (match find_matching_cost_clauses clauses values counter with
                  | Some matched
                    when (not captured) && receiving <> []
                         && List.length matched >= List.length receiving ->
                      List.fold_left
                        (fun acc entry -> Logic.add acc (eval_bound entry).amount)
                        Costs.zero matched
                  | _ -> Costs.make_conditional_amount reaches (unknown ())))
        | Metric _ -> (
            match find_matching_cost_clauses clauses values counter with
            | Some (first :: _) -> eval_bound first
            | Some [] | None -> (
                match (method_cost, counter.resource, counter.counting) with
                | Some method_cost, Metric Time, Units ->
                    {
                      amount = Logic.add (method_cost Language.Metric.Time) (Logic.int 1);
                      counted = Potential_growth;
                    }
                | Some method_cost, Metric ((Allocations | Allocated_bytes) as metric), _ ->
                    plain_charge (bound_amount after counter (method_cost metric))
                | _ -> unknown_charge after counter)))

let to_pot_args (values : State.passed_arg list) =
  List.map
    (fun (arg : State.passed_arg) -> (arg.position, arg.mode, arg.declared_type, arg.term))
    values

let spend_call (state : State.t) (callee : Callee.t) (values : State.passed_arg list)
    (kind : call_kind) =
  with_tracker state (fun tracker ->
      let env = state.env and symbols = State.symbols state in
      let method_cost_of (def : Callee.definition) =
        if Method_costs.has_method_cost env def then
          Some (fun metric -> Method_costs.compute_method_cost metric callee)
        else None
      in
      match kind with
      | Without_contract ->
          let method_cost, capability_method =
            match callee.target with
            | Definition def -> (method_cost_of def, def.capability_method)
            | Function_value | Intrinsic _ -> (None, None)
          in
          spend_operation tracker ~after:state ~potential_change:None
            (compute_callee_amount ?method_cost ?capability_method tracker state ~uses:callee.uses
               ~values)
      | Contract_call
          {
            source;
            origin;
            definition;
            contract;
            changed;
            result;
            result_type;
            final;
            is_recursive;
            eval_clause;
          } ->
          let clauses =
            List.map
              (fun (clause_set : Contracts.clauses) ->
                let substitution = definition.substitution_of clause_set in
                let costs =
                  List.filter
                    (fun (cost : Mir.cost) ->
                      Option.is_some
                        (State.decide_clause_condition state ~substitution cost.holds_when))
                    clause_set.costs
                in
                { clause_set with costs })
              (Contracts.list_clause_sets contract)
          and counts_provider_potential = Option.is_some definition.capability_method in
          let potential_change () =
            let args_change =
              Potentials.compute_arguments_potential_change env symbols (to_pot_args values)
                ~changed
            and output_pot =
              match (contract.result_kind, final) with
              | `Lends, Some final_val ->
                  Logic.subtract
                    (Potentials.compute_potential env symbols result_type result)
                    (Potentials.compute_potential env symbols result_type final_val)
              | `Lends, None -> Costs.zero
              | `Returns, _ -> Potentials.compute_potential env symbols result_type result
            in
            Logic.add args_change output_pot
          in
          spend_operation tracker ~after:state
            ~note:(fun counter amount ->
              let has_clause predicate =
                match counter.resource with
                | Metric metric ->
                    List.exists
                      (fun (clause_set : Contracts.clauses) ->
                        List.exists
                          (fun (cost : Mir.cost) -> cost.resource = Metric metric && predicate cost)
                          clause_set.costs)
                      clauses
                | Calls _ -> true
              in
              record_call_amount tracker
                {
                  call = Env.quote source origin;
                  callee = definition.path;
                  states_cost = has_clause (fun _ -> true);
                  counts_potential =
                    (match counter.resource with
                    | Calls _ -> false
                    | Metric _ ->
                        has_clause (fun cost ->
                            cost.amortized
                            || counts_provider_potential
                               && match cost.bound with Order_of _ -> true | _ -> false));
                  counter;
                  amount;
                })
            ~potential_change:(Some potential_change)
            (compute_callee_amount ?method_cost:(method_cost_of definition)
               ?capability_method:definition.capability_method ~is_recursive ~clauses ~eval_clause
               ~counts_provider_potential tracker state ~uses:callee.uses ~values))

let spend_indirect_call (after : State.t) ~location (function_type : Types.function_type)
    callee_term (values : State.passed_arg list) ~changed ~result_type ~result =
  with_tracker after (fun tracker ->
      let env = after.env and symbols = State.symbols after in
      spend_operation tracker ~after
        ~potential_change:
          (Some
             (fun () ->
               Potentials.compute_call_potential_change env symbols (to_pot_args values) ~changed
                 ~result_type ~result))
        (fun counter ->
          match counter.resource with
          | _ when counter.counting = Units && passes_recursive_lambda after values ->
              unknown_charge after counter
          | Metric metric -> (
              let make_cost () =
                Method_costs.make_callback_cost metric (Types.Function function_type) callee_term
              in
              match
                ( counter.amortized,
                  Costs.list_stated_bounds function_type.costs metric ~amortized:true,
                  counter.counting )
              with
              | true, Order_of :: _, Units -> { amount = Logic.int 1; counted = Potential_change }
              | _ -> (
                  match
                    ( Costs.list_stated_bounds function_type.costs metric ~amortized:false,
                      counter.counting )
                  with
                  | Order_of :: _, Units -> plain_charge (Logic.int 1)
                  | Exactly_cost amount :: _, (At_most | Exactly) ->
                      plain_charge (Logic.Integer amount)
                  | _, (Units | At_most) -> plain_charge (bound_amount after counter (make_cost ()))
                  | _, Exactly ->
                      let cost = make_cost () in
                      if cost <> Costs.zero then
                        State.assert_ after
                          (Check.make
                             ~holds_when:
                               (if State.is_conditional_counter after counter then env.condition
                                else [])
                             location
                             (Upper_bound_in_exact_cost
                                { metric; call = { at = location; callee = None } })
                             (Logic.equal cost Costs.zero));
                      plain_charge cost))
          | Calls (Through term) ->
              Costs.make_counted_charge counter
                (if lambda_captures_target tracker after callee_term term then
                   declare_unknown_amount after counter
                 else
                   Costs.make_conditional_amount
                     (make_may_be_target tracker after callee_term (Types.Function function_type)
                        term)
                     (Logic.int 1))
          | Calls (Capability cap | Capability_method (cap, _)) ->
              Costs.make_counted_charge counter
                (compute_capability_amount after ~uses:function_type.uses cap counter
                   ~direct:(fun () -> declare_unknown_amount after counter))))

let spend_intrinsic (state : State.t) operation (values : State.passed_arg list) ~changed
    ~result_type ~result =
  with_tracker state (fun tracker ->
      let env = state.env and symbols = State.symbols state in
      spend_operation tracker ~after:state
        ~potential_change:
          (Some
             (fun () ->
               if Potentials.keeps_potential operation then Costs.zero
               else
                 Potentials.compute_call_potential_change env symbols (to_pot_args values) ~changed
                   ~result_type ~result))
        (fun counter ->
          let cost = Intrinsic.classify_cost operation in
          match counter.resource with
          | Metric Time -> (
              match (cost.time, counter.counting) with
              | Constant_time, _ -> plain_charge Costs.zero
              | Linear_in pos, Units -> (
                  match
                    Option.bind
                      (List.find_opt (fun (arg : State.passed_arg) -> arg.position = pos) values)
                      (fun arg ->
                        Option.map
                          (fun elem -> (elem, arg.type_, arg.term))
                          (Encoding.find_storage_element arg.type_))
                  with
                  | Some (elem, storage_ty, term) ->
                      plain_charge
                        (Sequences.make_length elem
                           (Logic.Apply (Logic.Symbol.Model storage_ty, [ term ])))
                  | None -> unknown_charge state counter)
              | (Linear_in _ | Unbounded_time), _ -> unknown_charge state counter)
          | Metric (Allocations | Allocated_bytes) -> (
              match cost.allocations with
              | No_allocations -> plain_charge Costs.zero
              | Unknown_allocations -> unknown_charge state counter)
          | Calls _ -> Costs.make_counted_charge counter Costs.zero))
