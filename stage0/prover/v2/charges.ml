type passed = {
  position : int;
  mode : Language.Mode.t;
  type_ : Types.ty;
  declared_type : Types.ty;
  term : Logic.term;
}

type call_amount = {
  call : Catalog.Prover.quoted;
  callee : Path.t;
  states_cost : bool;
  counts_potential : bool;
  counter : Costs.counter;
  amount : Logic.term;
}

type promise = {
  counter : Costs.counter;
  clause : Mir.cost;
  written_in : Env.source;
  inherited : bool;
}

type tracker = {
  theory : Theory.t;
  call_targets : (Logic.term * Core.local) list;
  bounded_counters : Costs.counter list;
  blocked_holders : string list;
  call_amounts : call_amount list ref;
}

let list_call_amounts tracker = List.rev !(tracker.call_amounts)
let theory tracker = tracker.theory

let is_plain (env : Env.t) ty =
  Interface.Impls.is_plain env.lookups.interface ~list_bounds:env.bounds ty

let list_promises (env : Env.t) (source : Env.source) locals (costs : Mir.cost list) ~inherited
    ~counts_provider_potential =
  List.filter_map
    (fun (cost : Mir.cost) ->
      match Costs.find_resource cost ~locals with
      | None -> Env.raise_unsupported (Env.locate env source cost.origin) Calls_target
      | Some resource ->
          let counting = Costs.classify_counting cost in
          let counter =
            {
              Costs.resource;
              counting;
              amortized =
                (cost.amortized
                || counts_provider_potential && counting = Units
                   && match resource with Metric _ -> true | Calls _ -> false);
            }
          in
          Some { counter; clause = cost; written_in = source; inherited })
    costs

let list_loop_counters (env : Env.t) locals (body : Mir.body) =
  let counters = ref [] in
  let note (loop : Mir.loop) =
    List.iter
      (function
        | Mir.Cost cost -> (
            match
              Conditions.find_obligation_condition
                (Conditions.decide env ~substitution:Types.no_substitution cost.holds_when)
            with
            | None -> ()
            | Some condition -> (
                match Costs.find_resource cost ~locals with
                | Some resource ->
                    counters :=
                      ( {
                          Costs.resource;
                          counting = Costs.classify_counting cost;
                          amortized = false;
                        },
                        condition )
                      :: !counters
                | None -> Env.raise_unsupported Whole_definition Calls_target))
        | Invariant _ | Decreases _ -> ())
      loop.clauses
  in
  let rec visit (block : Mir.block) =
    List.iter
      (fun (statement : Mir.statement) ->
        (match statement.kind with
        | While { loop; _ } | For { loop; _ } -> note loop
        | Basic _ | Choose _ | Assert_by_bit_vector _ | Fork _ | Provide _ | Resume _ | Yield _
        | Jump _ ->
            ());
        List.iter visit (Mir.list_nested_blocks statement))
      block.statements
  in
  visit body.code;
  List.rev !counters

let collect_blocked_holders theory substitution (promises : promise list) (body : Mir.body option) =
  let env = Theory.env theory in
  let amortized_metrics =
    List.filter_map
      (fun (promise : promise) ->
        match (promise.counter.amortized, promise.counter.resource) with
        | true, Metric metric -> Some metric
        | _ -> None)
      promises
  in
  match (amortized_metrics, body) with
  | [], _ | _, None -> []
  | metrics, Some body ->
      let blocked = ref [] in
      let add_held types =
        let held = List.filter (Potentials.may_hold_potential theory) types in
        let reached = List.concat_map (Costs.list_reached_types env) held in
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
              | Language.Mode.Mut | Own ->
                  Some
                    (Encoding.substitute_declared_type env substitution
                       (Mir.extract_operand_type arg.value))
              | Read -> None)
            call.arguments
        in
        let all_types = match result_ty_opt with Some ty -> ty :: arg_types | None -> arg_types in
        let blocks =
          match callee.target with
          | Definition def ->
              let has_amortized_or_method_cost metric =
                let has_mc =
                  metric = Language.Metric.Time && Method_costs.has_method_cost env def
                in
                let has_cap = Option.is_some def.capability_method in
                let clause_lists =
                  match def.contract with
                  | Some contract -> Contracts.list_clause_sets contract
                  | None -> []
                in
                let metric_costs =
                  List.concat_map
                    (fun (clauses : Contracts.clauses) ->
                      List.filter
                        (fun (cost : Mir.cost) -> cost.resource = Metric metric)
                        clauses.costs)
                    clause_lists
                in
                has_mc
                || has_cap
                   && List.exists
                        (fun (cost : Mir.cost) ->
                          match cost.bound with Order_of _ -> true | _ -> false)
                        metric_costs
                || List.exists (fun (cost : Mir.cost) -> cost.amortized) metric_costs
                || (metric_costs = [] && not has_mc)
              in
              List.exists has_amortized_or_method_cost metrics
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
              let info = Intrinsic_signatures.classify_cost operation in
              List.exists
                (function
                  | Language.Metric.Time -> (
                      match info.time with
                      | Constant_time -> false
                      | Linear_in _ | Unbounded_time -> true)
                  | Allocations | Allocated_bytes -> info.allocations <> No_allocations)
                metrics
        in
        if blocks then add_held all_types
      in
      let rec visit (block : Mir.block) =
        List.iter
          (fun (statement : Mir.statement) ->
            (match statement.kind with
            | Basic (Call { destination; call }) ->
                let result_ty =
                  Option.map
                    (fun place ->
                      Encoding.substitute_declared_type env substitution
                        (Encoding.compute_place_type env substitution body.locals place))
                    destination
                in
                check_call ~lends:None call result_ty
            | Basic (Lend { part; call }) ->
                let lends =
                  match body.locals.(part).kind with
                  | Lent mode -> Some mode
                  | Source { mode; _ } -> Some mode
                  | Temporary -> Some Read
                in
                let part_ty =
                  Encoding.substitute_declared_type env substitution body.locals.(part).type_
                in
                check_call ~lends call (Some part_ty)
            | Basic (Assign { value = Copy operand; _ }) when List.mem Language.Metric.Time metrics
              ->
                let declared =
                  Encoding.substitute_declared_type env substitution
                    (Mir.extract_operand_type operand)
                in
                let erased = Types.erase_views declared in
                if
                  (not (is_plain env erased))
                  && Option.is_none (Potentials.find_buffer theory erased)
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
            List.iter visit (Mir.list_nested_blocks statement))
          block.statements
      in
      visit body.code;
      List.sort_uniq String.compare !blocked

let create_tracker theory ~substitution ~locals ~(promises : promise list) ~body =
  let call_targets =
    List.filter_map
      (fun (promise : promise) ->
        match (promise.clause.resource, promise.counter.resource) with
        | Calls (Function_parameter local), Calls (Through term) -> Some (term, local)
        | _ -> None)
      promises
  in
  let bounded_counters =
    List.fold_left
      (fun acc (promise : promise) ->
        if promise.counter.counting = Units && not (List.mem promise.counter acc) then
          promise.counter :: acc
        else acc)
      [] promises
  in
  let _ = locals in
  let blocked_holders = collect_blocked_holders theory substitution promises body in
  { theory; call_targets; bounded_counters; blocked_holders; call_amounts = ref [] }

let declare_bounded_amount theory bound =
  let amount = Logic.Symbol (Symbols.fresh (Theory.symbols theory) "spent" Logic.Int) in
  (Vc.assume Logic.(less_equal (int 0) amount &&& less_equal amount bound), amount)

let declare_unknown_amount theory (counter : Costs.counter) =
  let amount = Logic.Symbol (Symbols.fresh (Theory.symbols theory) "spent" Logic.Int) in
  (Vc.assume (Logic.less_equal (Costs.least_amount counter.resource) amount), amount)

let compute_amount_within theory (counter : Costs.counter) bound =
  match counter.counting with
  | Units -> ([], bound)
  | At_most | Exactly -> declare_bounded_amount theory bound

let compute_promised_amount theory (counter : Costs.counter) (bound : Mir.bound) ~evaluate
    ~is_recursive_call ~exact_target ~is_converted =
  match (bound, counter.counting) with
  | Order_of amount, Units ->
      let amount = evaluate amount in
      let term =
        if is_recursive_call then
          let hypothesis = Logic.at_least_zero (Costs.bound amount) in
          if counter.resource = Metric Time then Logic.add hypothesis (Logic.int 1) else hypothesis
        else Costs.units (if is_converted then amount else Costs.reduce_constants amount)
      in
      ([], term)
  | (At_most amount | Exactly amount), Units -> ([], Logic.at_least_zero (evaluate amount))
  | At_most amount, (At_most | Exactly) -> declare_bounded_amount theory (evaluate amount)
  | Exactly amount, (At_most | Exactly) ->
      let amount = evaluate amount in
      if exact_target then ([], amount) else declare_bounded_amount theory amount
  | Order_of _, _ -> declare_unknown_amount theory counter

let make_may_be_target tracker (store : Store.t) term ty target =
  if term = target then Logic.Boolean true
  else
    match List.assoc_opt target tracker.call_targets with
    | Some local -> (
        match (ty, Locals.find_opt (Core_local local) store.types) with
        | Types.Function _, Some target_type when Encoding.sort_of ty = Encoding.sort_of target_type
          ->
            Logic.equal term target
        | _ -> Logic.Boolean false)
    | None -> Logic.Boolean false

let lambda_captures_target tracker lambda target =
  match
    (Theory.find_lambda_captures tracker.theory lambda, List.assoc_opt target tracker.call_targets)
  with
  | Some captured, Some local -> List.mem local captured
  | _ -> false

let make_reach_formula tracker store (values : passed list) term =
  Logic.disjunction
    (List.map
       (fun (passed : passed) ->
         if lambda_captures_target tracker passed.term term then Logic.Boolean true
         else make_may_be_target tracker store passed.term passed.type_ term)
       values)

type capability_reach = Not_reached | Reached_directly | Reached_through_providers

let join_reach first second =
  match (first, second) with
  | Reached_through_providers, _ | _, Reached_through_providers -> Reached_through_providers
  | Reached_directly, _ | _, Reached_directly -> Reached_directly
  | Not_reached, Not_reached -> Not_reached

let list_providers (enclosing : Mir.provided list list) =
  let rec collect = function
    | [] -> []
    | block :: outer ->
        List.map
          (fun provider -> (provider, outer))
          (List.concat_map (fun (provided : Mir.provided) -> provided.provides) block)
        @ collect outer
  in
  collect enclosing

let find_capability_reach (env : Env.t) (store : Store.t) ~(uses : Types.capability_set) capability
    =
  let rec reach enclosing uses =
    let providers = list_providers enclosing in
    let find_provider used =
      List.find_opt
        (fun ((provider : Core.provided), _) -> Path.equal provider.capability used)
        providers
    in
    let reach_through ((provider : Core.provided), outer) =
      match Interface.Definition.find_impl_interface env.lookups.interface provider.impl with
      | Some impl ->
          if
            reach outer (Types.substitute_capabilities provider.arguments impl.impl_uses)
            = Not_reached
          then Not_reached
          else Reached_through_providers
      | None -> Env.raise_bug "the provided `%s` has no interface" (Path.show provider.impl)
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
          | Capability_error _ -> Env.raise_bug "the prover reads a capability with an error"
          | Capability_unless _ | Capability_unless_values _ ->
              Env.raise_bug "a capability's base has a condition"))
      Not_reached
      (List.map Types.find_base (Types.list_capabilities uses))
  in
  reach store.provided_blocks uses

let compute_capability_amount env theory store ~uses capability counter ~direct =
  match find_capability_reach env store ~uses capability with
  | Not_reached -> ([], Costs.zero)
  | Reached_through_providers -> declare_unknown_amount theory counter
  | Reached_directly -> direct ()

let passes_lambda_assuming_recursive_costs theory (values : passed list) =
  List.exists
    (fun (passed : passed) -> Theory.lambda_assumes_recursive_costs theory passed.term)
    values

let spend_operation tracker ~(after : Store.t) ?(note = fun _ _ -> ()) ~potential_change
    (charge_of : Costs.counter -> Vc.block * Costs.charge) =
  if after.costs.spent = [] then ([], after)
  else
    let change = Option.map Lazy.from_fun potential_change in
    let vc_acc = ref [] in
    let store =
      Store.spend after (fun counter ->
          let charge_vc, ({ amount; counted } : Costs.charge) = charge_of counter in
          vc_acc := !vc_acc @ charge_vc;
          let find_change () =
            match Option.map Lazy.force change with
            | change -> change
            | exception Env.Unsupported _ -> None
          in
          let extra_vc, amount =
            match (counted, counter.amortized) with
            | No_potential, false -> ([], amount)
            | (Potential_change | Potential_growth), true -> ([], amount)
            | No_potential, true -> (
                match find_change () with
                | Some change ->
                    ( [],
                      Logic.add amount
                        (Costs.count_whole_potential ~blocked_holders:tracker.blocked_holders change)
                    )
                | None -> declare_unknown_amount tracker.theory counter)
            | Potential_change, false -> (
                match find_change () with
                | Some change ->
                    ([], Logic.subtract amount (Costs.make_potential_credit tracker.theory change))
                | None -> declare_unknown_amount tracker.theory counter)
            | Potential_growth, false -> (
                match find_change () with
                | Some change ->
                    ( [],
                      Logic.subtract amount
                        (Costs.make_potential_credit tracker.theory (Logic.at_least_zero change)) )
                | None -> ([], amount))
          in
          vc_acc := !vc_acc @ extra_vc;
          note counter amount;
          amount)
    in
    (!vc_acc, store)

let make_step_cost (counter : Costs.counter) =
  match counter.resource with
  | Metric Time -> Logic.int 1
  | Metric (Allocations | Allocated_bytes) | Calls _ -> Costs.zero

let spend_step (store : Store.t) = Store.spend store make_step_cost

let is_indirect (env : Env.t) (ty : Types.ty) variant =
  match (ty, variant) with
  | Types.Named { path; _ }, Some variant -> (
      match Interface.Definition.find_interface env.lookups.interface path with
      | Some (Interface.Environment.Type_interface { shape = Sum variants; _ }) ->
          List.exists
            (fun (written : Types.variant) -> written.variant_name = variant && written.indirect)
            variants
      | _ -> false)
  | _ -> false

let spend_construction tracker (store : Store.t) (ty : Types.ty) variant =
  if store.costs.spent = [] then store
  else
    let env = Theory.env tracker.theory in
    Store.spend store (fun (counter : Costs.counter) ->
        match counter.resource with
        | Metric (Allocations | Allocated_bytes) when not (is_indirect env ty variant) -> Costs.zero
        | Metric Allocations -> Logic.int 1
        | Metric Allocated_bytes when counter.counting = Units -> Logic.int 1
        | Metric Allocated_bytes -> Logic.Symbol (Logic.Symbol.Block_bytes { type_ = ty; variant })
        | Metric Time | Calls _ -> Costs.zero)

let spend_declared_potential tracker (store : Store.t) ty term =
  if store.costs.spent = [] then store
  else
    Store.spend store (fun (counter : Costs.counter) ->
        if counter.amortized then
          Costs.count_declared_potential ~blocked_holders:tracker.blocked_holders ~of_:ty
            (Potentials.compute_declared_potential tracker.theory ty term)
        else Costs.zero)

let compute_enclosing_change tracker ~(before : Store.t) ~(after : Store.t) (place : Mir.place)
    ~place_type ~read =
  let env = Theory.env tracker.theory in
  let measure_declared (at : Store.t) prefix =
    let ty = place_type at prefix in
    if Potentials.has_declared_potential env ty then
      Potentials.compute_declared_potential tracker.theory ty (read at prefix)
    else Costs.zero
  in
  snd
    (List.fold_left
       (fun (prefix, total) (projection : Mir.projection) ->
         let base = { place with Mir.projections = prefix } in
         ( prefix @ [ projection ],
           match projection with
           | Field _ | Variant_field _ ->
               Logic.add total
                 (Costs.count_declared_potential ~blocked_holders:tracker.blocked_holders
                    ~of_:(place_type after base)
                    (Logic.subtract (measure_declared after base) (measure_declared before base)))
           | Element _ | Range _ -> total ))
       ([], Costs.zero) place.Mir.projections)

let spend_enclosing_change tracker ~before ~(after : Store.t) alternatives ~place_type ~read =
  let parts =
    List.filter
      (fun (_, (place : Mir.place)) ->
        place.projections <> [] && match place.root with Local _ -> true | _ -> false)
      alternatives
  in
  if
    parts = []
    || not (List.exists (fun ((counter : Costs.counter), _) -> counter.amortized) after.costs.spent)
  then after
  else
    let change =
      lazy
        (List.fold_left
           (fun total (condition, place) ->
             Logic.add total
               (Costs.make_conditional_amount condition
                  (compute_enclosing_change tracker ~before ~after place ~place_type ~read)))
           Costs.zero parts)
    in
    Store.spend after (fun (counter : Costs.counter) ->
        if counter.amortized then Lazy.force change else Costs.zero)

let spend_forgotten tracker roots ~(before : Store.t) ~(after : Store.t) =
  if
    roots = []
    || not (List.exists (fun ((counter : Costs.counter), _) -> counter.amortized) after.costs.spent)
  then after
  else
    let measure (at : Store.t) =
      List.fold_left
        (fun total (root, ty) ->
          match
            match root with
            | Locals.Core_local Self -> at.self
            | root -> Locals.find_opt root at.locals
          with
          | Some term -> Logic.add total (Potentials.compute_potential tracker.theory ty term)
          | None -> total)
        Costs.zero roots
    in
    Store.spend after (fun (counter : Costs.counter) ->
        if counter.amortized then
          Costs.count_whole_potential ~blocked_holders:tracker.blocked_holders
            (Logic.subtract (Logic.at_least_zero (measure after)) (measure before))
        else Costs.zero)

let spend_provided (store : Store.t) potential =
  if store.costs.spent = [] then store
  else
    Store.spend store (fun (counter : Costs.counter) ->
        if counter.amortized || counter.counting <> Units then Costs.zero else Lazy.force potential)

let spend_copy ?literal tracker (store : Store.t) ~(declared : Types.ty) term =
  let env = Theory.env tracker.theory in
  let ty = Types.erase_views declared in
  let literal =
    match (literal, ty) with
    | Some (Language.Literal.Elements _), Types.Named { arguments = [ Types.Type element ]; _ }
      when not (is_plain env element) ->
        None
    | literal, _ -> literal
  in
  if
    store.costs.spent = []
    || (is_plain env ty && not (Potentials.may_hold_potential tracker.theory declared))
  then ([], store)
  else
    let declare_copy_cost_of metric copied =
      Method_costs.make_method_cost tracker.theory metric
        (Well_known.make_method_path Copyable_copy)
        ~trait_arguments:[] copied
    in
    let declare_copy_cost metric = declare_copy_cost_of metric ty in
    let compute_elements_cost metric =
      Option.map
        (fun ({ element; model_of; _ } : Potentials.buffer) ->
          let per_element =
            if
              is_plain env
                (Potentials.find_declared_element (Types.strip_view declared) ~erased:element)
            then Costs.least_amount (Metric metric)
            else declare_copy_cost_of metric element
          in
          Logic.multiply (Sequences.make_length tracker.theory element (model_of term)) per_element)
        (Potentials.find_buffer tracker.theory ty)
    in
    spend_operation tracker ~after:store
      ~potential_change:(Some (fun () -> Potentials.compute_potential tracker.theory declared term))
      (fun (counter : Costs.counter) ->
        let make_plain amount = ([], { Costs.amount; counted = No_potential }) in
        let make_unknown () =
          let vc, amt = declare_unknown_amount tracker.theory counter in
          (vc, Costs.make_counted_charge counter amt)
        in
        match (literal, counter.resource, counter.counting) with
        | None, Metric Time, Units -> (
            match compute_elements_cost Time with
            | Some cost -> make_plain (Logic.add cost (Logic.int 1))
            | None ->
                ( [],
                  {
                    Costs.amount = Logic.add (declare_copy_cost Time) (Logic.int 1);
                    counted = Potential_change;
                  } ))
        | Some _, Metric Time, Units ->
            ([], { Costs.amount = Logic.int 1; counted = Potential_change })
        | Some literal, Metric (Allocations | Allocated_bytes), Units
        | Some literal, Metric Allocations, _ ->
            make_plain
              (Logic.int
                 (match literal with Text "" | Elements [] -> 0 | Text _ | Elements _ -> 1))
        | Some (Text text), Metric Allocated_bytes, (At_most | Exactly) ->
            make_plain (Logic.int (String.length text))
        | Some (Elements _), Metric Allocated_bytes, (At_most | Exactly) -> make_unknown ()
        | Some _, Calls _, _ -> ([], Costs.make_counted_charge counter Costs.zero)
        | None, Metric Allocations, _ ->
            let cost =
              match compute_elements_cost Allocations with
              | Some cost -> Logic.add cost (Logic.int 1)
              | None -> declare_copy_cost Allocations
            in
            let vc, amt = compute_amount_within tracker.theory counter cost in
            (vc, { Costs.amount = amt; counted = No_potential })
        | None, Metric Allocated_bytes, _ ->
            let vc, amt =
              compute_amount_within tracker.theory counter (declare_copy_cost Allocated_bytes)
            in
            (vc, { Costs.amount = amt; counted = No_potential })
        | _, Metric Time, (At_most | Exactly) | None, Calls _, _ -> make_unknown ())

let spend_wait_for_tasks tracker (store : Store.t) =
  if store.costs.spent = [] then ([], store)
  else
    let vc_acc = ref [] in
    let store =
      Store.spend store (fun (counter : Costs.counter) ->
          match counter.resource with
          | Metric Time ->
              let vc, amt = declare_unknown_amount tracker.theory counter in
              vc_acc := !vc_acc @ vc;
              amt
          | Metric (Allocations | Allocated_bytes) | Calls _ -> Costs.zero)
    in
    (!vc_acc, store)

let compute_callee_amount ?(method_cost : (Language.Metric.t -> Logic.term) option)
    ?capability_method ?(is_recursive = false) ?(clauses : Contracts.clauses list = [])
    ?(eval_clause = fun _ _ -> Costs.zero) ?(counts_provider_potential = false) tracker
    (after : Store.t) ~uses ~(values : passed list) (counter : Costs.counter) =
  let env = Theory.env tracker.theory in
  let make_counted (vc, amount) = (vc, Costs.make_counted_charge counter amount) in
  let unknown () = declare_unknown_amount tracker.theory counter in
  match (capability_method, counter.resource) with
  | Some (capability, name), Calls (Capability counted | Capability_method (counted, _)) ->
      make_counted
        (compute_capability_amount env tracker.theory after ~uses counted counter ~direct:(fun () ->
             match counter.resource with
             | _ when not (Path.equal counted capability) -> unknown ()
             | Calls (Capability_method (_, method_)) when method_ <> name -> ([], Costs.zero)
             | Calls _ | Metric _ -> ([], Logic.int 1)))
  | Some _, Calls (Through _) -> ([], Costs.make_counted_charge counter Costs.zero)
  | _ -> (
      if is_recursive && counter.counting = Units then
        Theory.note_recursive_cost_assumed tracker.theory;
      let is_recursive_call =
        is_recursive && counter.counting = Units && List.mem counter tracker.bounded_counters
      in
      let bind_locals (clause_set : Contracts.clauses) =
        List.fold_left
          (fun map (index, (param : Mir.parameter)) ->
            match List.find_opt (fun (p : passed) -> p.position = index) values with
            | Some p -> Locals.add (Locals.Core_local param.local) p.term map
            | None -> map)
          Locals.empty
          (List.mapi (fun i p -> (i, p)) clause_set.parameters)
      in
      let list_matching_costs (clause_set : Contracts.clauses) =
        let clause_locals = bind_locals clause_set in
        List.filter_map
          (fun (cost : Mir.cost) ->
            if Costs.is_same_resource cost ~locals:clause_locals counter then Some (clause_set, cost)
            else None)
          clause_set.costs
      in
      let compute_amount (clause_set, (cost : Mir.cost)) =
        let exact_target =
          match (cost.resource, counter.resource) with
          | Calls (Capability _), Calls (Capability_method _) -> false
          | _ -> true
        in
        let counts_potential =
          cost.amortized
          || (counts_provider_potential && match cost.bound with Order_of _ -> true | _ -> false)
        in
        let vc, amount =
          compute_promised_amount tracker.theory counter cost.bound
            ~evaluate:(eval_clause clause_set) ~is_recursive_call ~exact_target
            ~is_converted:(counts_potential <> counter.amortized)
        in
        ( vc,
          { Costs.amount; counted = (if counts_potential then Potential_change else No_potential) }
        )
      in
      let find_first_clauses () =
        let amortized_first = counter.amortized in
        List.find_map
          (fun clause_set ->
            match list_matching_costs clause_set with
            | [] -> None
            | costs ->
                let amortized, plain =
                  List.partition (fun (_, (cost : Mir.cost)) -> cost.amortized) costs
                in
                Some (if amortized_first then amortized @ plain else plain @ amortized))
          clauses
      in
      if
        counter.counting = Units && (not is_recursive_call)
        && passes_lambda_assuming_recursive_costs tracker.theory values
      then make_counted (unknown ())
      else
        match counter.resource with
        | Calls (Capability capability | Capability_method (capability, _)) ->
            make_counted
              (compute_capability_amount env tracker.theory after ~uses capability counter
                 ~direct:(fun () ->
                   match find_first_clauses () with
                   | Some (clause :: _) ->
                       let vc, charge = compute_amount clause in
                       (vc, charge.amount)
                   | Some [] | None -> unknown ()))
        | Calls (Through term) -> (
            match make_reach_formula tracker after values term with
            | Logic.Boolean false -> ([], Costs.make_counted_charge counter Costs.zero)
            | reaches ->
                let receiving =
                  List.filter_map
                    (fun (passed : passed) ->
                      if passed.term = term then Some passed.position else None)
                    values
                in
                let captured =
                  List.exists
                    (fun (passed : passed) -> lambda_captures_target tracker passed.term term)
                    values
                in
                make_counted
                  (match find_first_clauses () with
                  | Some clauses
                    when (not captured)
                         && List.length clauses >= List.length receiving
                         && receiving <> [] ->
                      List.fold_left
                        (fun (vc_acc, total) clause ->
                          let vc, charge = compute_amount clause in
                          (vc_acc @ vc, Logic.add total charge.amount))
                        ([], Costs.zero) clauses
                  | _ ->
                      let vc, amt = unknown () in
                      (vc, Costs.make_conditional_amount reaches amt)))
        | Metric _ -> (
            match find_first_clauses () with
            | Some (clause :: _) -> compute_amount clause
            | Some [] | None -> (
                match (method_cost, counter.resource, counter.counting) with
                | Some compute_cost, Metric Time, Units ->
                    ( [],
                      {
                        Costs.amount = Logic.add (compute_cost Time) (Logic.int 1);
                        counted = Potential_growth;
                      } )
                | Some compute_cost, Metric ((Allocations | Allocated_bytes) as metric), _ ->
                    let vc, amt =
                      compute_amount_within tracker.theory counter (compute_cost metric)
                    in
                    (vc, { Costs.amount = amt; counted = No_potential })
                | _ -> make_counted (unknown ()))))

let to_pot_args (values : passed list) =
  List.map (fun (p : passed) -> (p.position, p.mode, p.declared_type, p.term)) values

let spend_contract_call tracker ~before ~(after : Store.t) ~source ~origin (callee : Callee.t)
    (definition : Callee.definition) (contract : Contracts.contract) (values : passed list) ~changed
    ~result ~result_type ~final ~is_recursive ~eval_clause =
  let _ = before in
  if after.costs.spent = [] then ([], after)
  else
    let env = Theory.env tracker.theory in
    let compute_potential_change () =
      Logic.add
        (Potentials.compute_arguments_potential_change tracker.theory (to_pot_args values) ~changed)
        (match contract.result_kind with
        | `Lends -> (
            match final with
            | Some final ->
                Logic.subtract
                  (Potentials.compute_potential tracker.theory result_type result)
                  (Potentials.compute_potential tracker.theory result_type final)
            | None -> Costs.zero)
        | `Returns -> Potentials.compute_potential tracker.theory result_type result)
    in
    let declared_clauses = Contracts.list_clause_sets contract in
    let method_cost =
      lazy
        (if Method_costs.has_method_cost env definition then
           Some (fun metric -> Method_costs.compute_method_cost tracker.theory metric callee)
         else None)
    in
    let list_metric_costs metric =
      List.concat_map
        (fun (clauses : Contracts.clauses) ->
          List.filter (fun (cost : Mir.cost) -> cost.resource = Metric metric) clauses.costs)
        declared_clauses
    in
    let counts_provider_potential = Option.is_some definition.capability_method in
    let note_amount (counter : Costs.counter) amount =
      match counter.resource with
      | Metric metric when Env.is_home env source ->
          tracker.call_amounts :=
            {
              call = Env.quote source origin;
              callee = definition.path;
              states_cost =
                Option.is_some (Lazy.force method_cost) || list_metric_costs metric <> [];
              counts_potential =
                counts_provider_potential
                || (metric = Time && Option.is_some (Lazy.force method_cost))
                || List.exists (fun (cost : Mir.cost) -> cost.amortized) (list_metric_costs metric);
              counter;
              amount;
            }
            :: !(tracker.call_amounts)
      | Metric _ | Calls _ -> ()
    in
    spend_operation tracker ~after ~note:note_amount
      ~potential_change:(Some compute_potential_change) (fun counter ->
        compute_callee_amount ?method_cost:(Lazy.force method_cost)
          ?capability_method:definition.capability_method ~is_recursive ~clauses:declared_clauses
          ~eval_clause ~counts_provider_potential tracker after ~uses:callee.uses ~values counter)

let spend_call_without_contract tracker (store : Store.t) (callee : Callee.t) values =
  if store.costs.spent = [] then ([], store)
  else
    let capability_method =
      match callee.target with
      | Definition { capability_method; _ } -> capability_method
      | Function_value | Intrinsic _ -> None
    in
    spend_operation tracker ~after:store ~potential_change:None
      (compute_callee_amount ?capability_method tracker store ~uses:callee.uses ~values)

let spend_derived_equality tracker (store : Store.t) (callee : Callee.t) values ~result_type ~result
    =
  if store.costs.spent = [] then ([], store)
  else
    spend_operation tracker ~after:store
      ~potential_change:
        (Some
           (fun () ->
             Potentials.compute_call_potential_change tracker.theory (to_pot_args values)
               ~changed:[] ~result_type ~result))
      (compute_callee_amount
         ~method_cost:(fun metric -> Method_costs.compute_method_cost tracker.theory metric callee)
         tracker store ~uses:callee.uses ~values)

let spend_indirect_call tracker ~before ~(after : Store.t) ~location
    (function_type : Types.function_type) callee_term (values : passed list) ~changed ~result_type
    ~result =
  let _ = before in
  if after.costs.spent = [] then ([], after)
  else
    let env = Theory.env tracker.theory in
    let compute_function_value_amount (counter : Costs.counter) =
      let make_counted (vc, amount) = (vc, Costs.make_counted_charge counter amount) in
      let compute_call_amount metric =
        let make_cost () =
          Method_costs.make_callback_cost tracker.theory metric (Types.Function function_type)
            callee_term
        in
        let make_plain (vc, amount) = (vc, { Costs.amount; counted = No_potential }) in
        match
          ( counter.amortized,
            Costs.list_stated_bounds function_type.costs metric ~amortized:true,
            counter.counting )
        with
        | true, Order_of :: _, Units ->
            ([], { Costs.amount = Logic.int 1; counted = Potential_change })
        | _ -> (
            match
              ( Costs.list_stated_bounds function_type.costs metric ~amortized:false,
                counter.counting )
            with
            | Order_of :: _, Units -> make_plain ([], Logic.int 1)
            | Exactly_cost amount :: _, (At_most | Exactly) -> make_plain ([], Logic.Integer amount)
            | _, (Units | At_most) ->
                make_plain (compute_amount_within tracker.theory counter (make_cost ()))
            | _, Exactly ->
                let cost = make_cost () in
                let check_vc =
                  if cost = Costs.zero then []
                  else
                    let holds_when =
                      if Store.is_conditional_counter after counter then env.condition else []
                    in
                    Vc.assert_check
                      (Vc.make_check ~holds_when location
                         (Upper_bound_in_exact_cost
                            { metric; call = { at = location; callee = None } })
                         (Logic.equal cost Costs.zero))
                in
                make_plain (check_vc, cost))
      in
      match counter.resource with
      | _
        when counter.counting = Units
             && passes_lambda_assuming_recursive_costs tracker.theory values ->
          make_counted (declare_unknown_amount tracker.theory counter)
      | Metric metric -> compute_call_amount metric
      | Calls (Through term) ->
          make_counted
            (if lambda_captures_target tracker callee_term term then
               declare_unknown_amount tracker.theory counter
             else
               ( [],
                 Costs.make_conditional_amount
                   (make_may_be_target tracker after callee_term (Types.Function function_type) term)
                   (Logic.int 1) ))
      | Calls (Capability capability | Capability_method (capability, _)) ->
          make_counted
            (compute_capability_amount env tracker.theory after ~uses:function_type.uses capability
               counter ~direct:(fun () -> declare_unknown_amount tracker.theory counter))
    in
    spend_operation tracker ~after
      ~potential_change:
        (Some
           (fun () ->
             Potentials.compute_call_potential_change tracker.theory (to_pot_args values) ~changed
               ~result_type ~result))
      compute_function_value_amount

let spend_intrinsic tracker (store : Store.t) operation (values : passed list) ~changed ~result_type
    ~result =
  if store.costs.spent = [] then ([], store)
  else
    let compute_intrinsic_amount (counter : Costs.counter) =
      let cost = Intrinsic_signatures.classify_cost operation in
      let count amount = ([], { Costs.amount; counted = No_potential }) in
      let unknown () =
        let vc, amt = declare_unknown_amount tracker.theory counter in
        (vc, Costs.make_counted_charge counter amt)
      in
      match counter.resource with
      | Metric Time -> (
          match (cost.time, counter.counting) with
          | Constant_time, _ -> count Costs.zero
          | Linear_in position, Units -> (
              match
                Option.bind
                  (List.find_opt (fun (passed : passed) -> passed.position = position) values)
                  (fun passed ->
                    Option.map
                      (fun element -> (element, passed.type_, passed.term))
                      (Encoding.find_storage_element passed.type_))
              with
              | Some (element, storage_ty, term) ->
                  Theory.ensure_model_axioms tracker.theory storage_ty;
                  count
                    (Sequences.make_length tracker.theory element
                       (Logic.Apply (Logic.Symbol.Model storage_ty, [ term ])))
              | None -> unknown ())
          | (Linear_in _ | Unbounded_time), _ -> unknown ())
      | Metric (Allocations | Allocated_bytes) -> (
          match cost.allocations with
          | No_allocations -> count Costs.zero
          | Unknown_allocations -> unknown ())
      | Calls _ -> ([], Costs.make_counted_charge counter Costs.zero)
    in
    spend_operation tracker ~after:store
      ~potential_change:
        (Some
           (fun () ->
             if Potentials.keeps_potential operation then Costs.zero
             else
               Potentials.compute_call_potential_change tracker.theory (to_pot_args values) ~changed
                 ~result_type ~result))
      compute_intrinsic_amount

let formula_mentions_result (formula : Mir.formula) =
  let mentions_result = ref false in
  let rec visit (block : Mir.block) =
    List.iter
      (fun (statement : Mir.statement) ->
        (match statement.kind with
        | Basic (Assign { value = Specification Result; _ }) -> mentions_result := true
        | _ -> ());
        List.iter visit (Mir.list_nested_blocks statement))
      block.statements
  in
  visit formula.value;
  !mentions_result

let check_promise_amounts theory ~substitution (start : Store.t) (promises : promise list) ~output =
  List.concat_map
    (fun (promise : promise) ->
      if promise.inherited then []
      else
        match promise.clause.bound with
        | Order_of amount | At_most amount | Exactly amount -> (
            let env = Theory.env theory in
            let holds = Conditions.decide env ~substitution promise.clause.holds_when in
            match Conditions.find_obligation_condition holds with
            | None -> []
            | Some holds_when ->
                let res_vc, result =
                  match output with
                  | Some output_ty when formula_mentions_result amount ->
                      let sym =
                        Logic.Symbol
                          (Symbols.fresh (Theory.symbols theory) "result"
                             (Encoding.sort_of output_ty))
                      in
                      (Vc.assume (Theory.make_validity theory output_ty sym), Some sym)
                  | _ -> ([], None)
                in
                let spec_ctx =
                  Store.to_spec_context theory ~source:promise.written_in ~substitution ?result
                    ~holds_when start
                in
                let ev = Spec.eval spec_ctx amount in
                Vc.scope (res_vc @ Vc.assume_all ev.assumptions @ Vc.assert_all ev.checks)))
    promises

let check_promise ?cited theory ~substitution (store : Store.t) (promise : promise) ~(at : Store.t)
    ~result ~final_result ~location =
  let env = Theory.env theory in
  let holds = Conditions.decide env ~substitution promise.clause.holds_when in
  match Conditions.find_obligation_condition holds with
  | None -> []
  | Some holds_when ->
      let spent = Store.lookup_spent store promise.counter in
      let amount_formula =
        match promise.clause.bound with Order_of a | At_most a | Exactly a -> a
      in
      let spec_ctx =
        Store.to_spec_context theory ~source:promise.written_in ~substitution ?result ?final_result
          ~holds_when at
      in
      let ev = Spec.eval spec_ctx amount_formula in
      let amount = ev.term in
      let goal =
        match promise.counter.counting with
        | Units -> Logic.less_equal spent (Costs.bound amount)
        | Exactly -> Logic.equal spent amount
        | At_most -> Logic.less_equal spent amount
      in
      let unstated =
        List.filter
          (fun unbounded ->
            not (List.mem unbounded (Theory.list_unbounded_method_costs theory amount)))
          (Theory.list_unbounded_method_costs theory spent)
      in
      let goal = if unstated = [] then goal else Logic.Boolean false in
      let counting : Catalog.Prover.counting =
        match promise.counter.counting with Units | At_most -> Upper_bound | Exactly -> Exact
      and clause = Env.quote promise.written_in promise.clause.origin in
      let obligation : Catalog.Prover.obligation =
        Cost_promise
          {
            unstated;
            promise =
              (if promise.inherited then
                 Inherited_promise
                   { counting; promiser = Contracts.find_promiser promise.written_in; clause }
               else Own_promise { counting; clause });
          }
      in
      Vc.assume_all ev.assumptions
      @ Vc.assert_check
          (Vc.make_check ?cited ~holds_when
             ~can_be_required:(promise.counter.counting <> Units)
             location obligation goal)
