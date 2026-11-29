type call_amount = {
  call : Catalog.Prover.quoted;
  callee : Path.t;
  states_cost : bool;
  counts_potential : bool;
  counter : Costs.counter;
  amount : Logic.term;
}

type lambda_cost_record = {
  captures : Core.local list;
  assumes_recursive_costs : bool;
  bounds : (Language.Metric.t * Logic.term) list;
}

type lambda_costs = lambda_cost_record Tables.Term_table.t

let create_lambda_costs () : lambda_costs = Tables.Term_table.create 8

let note_lambda_cost (table : lambda_costs) term ~captures ~assumes_recursive_costs ~bounds =
  Tables.Term_table.replace table term { captures; assumes_recursive_costs; bounds }

let find_lambda_cost (table : lambda_costs) term metric =
  Option.bind (Tables.Term_table.find_opt table term) (fun r -> List.assoc_opt metric r.bounds)

type tracker = {
  runner : Spec.runner;
  lambda_costs : lambda_costs;
  blocked_holders : string list;
  call_targets : (Logic.term * Core.local) list;
  bounded_counters : Costs.counter list;
  mutable call_amounts : call_amount list;
  recursive_costs_assumed : int ref;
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

let list_call_amounts tracker = List.rev tracker.call_amounts
let runner tracker = tracker.runner
let count_recursive_costs_assumed tracker = !(tracker.recursive_costs_assumed)

let create_tracker ?enclosing (runner : Spec.runner) ~lambda_costs ~substitution ~locals
    ~(promises : Cost_promises.promise list) ~body =
  let call_targets =
    List.filter_map
      (fun (p : Cost_promises.promise) ->
        match (p.clause.resource, p.counter.resource) with
        | Calls (Function_parameter local), Calls (Through term) -> Some (term, local)
        | _ -> None)
      promises
  in
  let own_bounded =
    List.filter_map
      (fun (p : Cost_promises.promise) ->
        if p.counter.counting = Units then Some p.counter else None)
      promises
  in
  let bounded_counters, recursive_costs_assumed =
    match enclosing with
    | Some parent -> (own_bounded @ parent.bounded_counters, parent.recursive_costs_assumed)
    | None -> (own_bounded, ref 0)
  in
  ignore locals;
  {
    runner;
    lambda_costs;
    blocked_holders = Cost_promises.collect_blocked_holders runner substitution promises body;
    call_targets;
    bounded_counters;
    call_amounts = [];
    recursive_costs_assumed;
  }

let declare_bounded_amount vc symbols bound =
  let amount = Logic.Symbol (Symbols.fresh symbols "cost.within" Logic.Int) in
  Vc.emit_assume vc Logic.(less_equal (int 0) amount &&& less_equal amount bound);
  amount

let declare_unknown_amount vc symbols (counter : Costs.counter) =
  let amount = Logic.Symbol (Symbols.fresh symbols "cost.unknown" Logic.Int) in
  Vc.emit_assume vc (Logic.less_equal (Costs.least_amount counter.resource) amount);
  amount

let compute_amount_within vc symbols (counter : Costs.counter) bound =
  if counter.counting = Exactly then declare_bounded_amount vc symbols bound else bound

let eval_declared_potential vc tracker ty term =
  let eval_formula ~source ~substitution ~self ~locals ~result ~binders formula =
    let t, assumes, notes =
      Spec.eval_formula tracker.runner ~in_axiom:false ~source ~substitution ~self ~locals ~result
        ~binders formula
    in
    Vc.emit_notes vc notes;
    (t, assumes)
  in
  let pot, assumes =
    Potentials.compute_declared_potential tracker.runner.env ~eval_formula ty term
  in
  Vc.emit_assumes vc assumes;
  pot

let spend_potential_delta (store : Store.t) delta =
  if delta = Costs.zero then store
  else
    Store.spend store (fun (counter : Costs.counter) ->
        match (counter.resource, counter.counting) with
        | Metric Time, Units when counter.amortized -> delta
        | _ -> Costs.zero)

let make_potential_credit change =
  let sums, constant = Logic.linearize change in
  let credit part = Logic.Apply (Costs.credit_symbol, [ part ]) in
  Logic.add
    (Logic.combine_linear (List.map (fun (part, factor) -> (credit part, factor)) sums, Z.zero))
    (if Z.equal constant Z.zero then Costs.zero else credit (Logic.Integer constant))

let spend_operation vc tracker ~(after : Store.t) ?(note = fun _ _ -> ()) ~potential_change
    (charge_of : Costs.counter -> Costs.charge) =
  let symbols = tracker.runner.symbols in
  let potential_change = Option.map Lazy.from_fun potential_change in
  let find_change () =
    match Option.map Lazy.force potential_change with
    | change -> change
    | exception Env.Unsupported _ -> None
  in
  Store.spend after (fun (counter : Costs.counter) ->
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
              | None -> declare_unknown_amount vc symbols counter)
          | Potential_change, false -> (
              match find_change () with
              | Some delta -> Logic.subtract charge.amount (make_potential_credit delta)
              | None -> declare_unknown_amount vc symbols counter)
          | Potential_growth, false -> (
              match find_change () with
              | Some delta ->
                  Logic.subtract charge.amount (make_potential_credit (Logic.at_least_zero delta))
              | None -> charge.amount)
      in
      note counter amount;
      amount)

let spend_step (store : Store.t) =
  Store.spend store (fun (counter : Costs.counter) ->
      match (counter.resource, counter.counting) with
      | Metric Time, Units -> Logic.int 1
      | _ -> Costs.zero)

let is_indirect (env : Env.t) (ty : Types.ty) variant =
  match (ty, variant) with
  | Types.Named { path; _ }, Some variant -> (
      match Interface.Definition.find_interface env.lookups.interface path with
      | Some (Interface.Environment.Type_interface { shape = Sum variants; _ }) ->
          List.exists (fun (w : Types.variant) -> w.variant_name = variant && w.indirect) variants
      | _ -> false)
  | _ -> false

let spend_construction tracker (store : Store.t) (ty : Types.ty) variant =
  if store.costs.spent = [] || not (is_indirect tracker.runner.env ty variant) then store
  else
    Store.spend store (fun (counter : Costs.counter) ->
        match counter.resource with
        | Metric Allocations -> Logic.int 1
        | Metric Allocated_bytes ->
            Logic.Apply (Logic.Symbol.Block_bytes { type_ = Types.erase_views ty; variant }, [])
        | Metric Time | Calls _ -> Costs.zero)

let spend_declared_potential vc tracker (store : Store.t) ty term =
  if store.costs.spent = [] || not (Potentials.has_declared_potential tracker.runner.env ty) then
    store
  else
    let pot = eval_declared_potential vc tracker ty term in
    spend_potential_delta store
      (Costs.count_declared_potential ~blocked_holders:tracker.blocked_holders ~of_:ty pot)

let spend_enclosing_change vc tracker ~before ~(after : Store.t) alternatives ~place_type ~read =
  let parts =
    List.filter
      (fun (_, (p : Mir.place)) ->
        p.projections <> [] && match p.root with Local _ -> true | _ -> false)
      alternatives
  in
  if parts = [] || not (List.exists (fun ((c : Costs.counter), _) -> c.amortized) after.costs.spent)
  then after
  else
    let measure at prefix =
      let ty = place_type at prefix in
      if Potentials.has_declared_potential tracker.runner.env ty then
        eval_declared_potential vc tracker ty (read at prefix)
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
                   ( prefix @ [ proj ],
                     match proj with
                     | Field _ | Variant_field _ ->
                         let diff = Logic.subtract (measure after base) (measure before base) in
                         Logic.add total
                           (Costs.count_declared_potential ~blocked_holders:tracker.blocked_holders
                              ~of_:(place_type after base) diff)
                     | Element _ | Range _ -> total ))
                 ([], Costs.zero) place.projections)
          in
          Logic.add acc (Costs.make_conditional_amount guard place_delta))
        Costs.zero parts
    in
    spend_potential_delta after delta

let spend_forgotten tracker roots ~(before : Store.t) ~(after : Store.t) =
  if after.costs.spent = [] then after
  else
    let env = tracker.runner.env and symbols = tracker.runner.symbols in
    let measure (at : Store.t) =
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
      Store.spend after (fun (counter : Costs.counter) ->
          if counter.amortized then counted else Costs.zero)

let spend_provided (store : Store.t) potential =
  if store.costs.spent = [] then store
  else
    Store.spend store (fun (counter : Costs.counter) ->
        if counter.amortized || counter.counting <> Units then Costs.zero else Lazy.force potential)

let spend_copy ?literal vc tracker (store : Store.t) ~(declared : Types.ty) term =
  let env = tracker.runner.env and symbols = tracker.runner.symbols in
  let ty = Types.erase_views declared in
  let literal =
    match (literal, ty) with
    | Some (Language.Literal.Elements _), Types.Named { arguments = [ Types.Type elem ]; _ }
      when not (Cost_promises.is_plain env elem) ->
        None
    | lit, _ -> lit
  in
  if
    store.costs.spent = []
    || (Cost_promises.is_plain env ty && not (Potentials.may_hold_potential env symbols declared))
  then store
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
              Cost_promises.is_plain env
                (Potentials.find_declared_element (Types.strip_view declared) ~erased:element)
            then Costs.least_amount (Metric metric)
            else copy_cost metric element
          in
          Logic.multiply (Sequences.make_length element (model_of term)) per)
        (Potentials.find_buffer env symbols ty)
    in
    spend_operation vc tracker ~after:store
      ~potential_change:(Some (fun () -> Potentials.compute_potential env symbols declared term))
      (fun (counter : Costs.counter) ->
        let plain amount : Costs.charge = { amount; counted = No_potential } in
        let unknown () =
          Costs.make_counted_charge counter (declare_unknown_amount vc symbols counter)
        in
        match (literal, counter.resource, counter.counting) with
        | None, Metric Time, Units -> (
            match elements_cost Time with
            | Some cost -> plain (Logic.add cost (Logic.int 1))
            | None ->
                { amount = Logic.add (copy_cost Time ty) (Logic.int 1); counted = Potential_change }
            )
        | Some _, Metric Time, Units -> { amount = Logic.int 1; counted = Potential_change }
        | Some lit, Metric (Allocations | Allocated_bytes), Units | Some lit, Metric Allocations, _
          ->
            plain
              (Logic.int (match lit with Text "" | Elements [] -> 0 | Text _ | Elements _ -> 1))
        | Some (Text text), Metric Allocated_bytes, (At_most | Exactly) ->
            plain (Logic.int (String.length text))
        | Some (Elements _), Metric Allocated_bytes, (At_most | Exactly) -> unknown ()
        | Some _, Calls _, _ -> Costs.make_counted_charge counter Costs.zero
        | None, Metric Allocations, _ ->
            let cost =
              match elements_cost Allocations with
              | Some c -> Logic.add c (Logic.int 1)
              | None -> copy_cost Allocations ty
            in
            plain (compute_amount_within vc symbols counter cost)
        | None, Metric Allocated_bytes, _ ->
            plain (compute_amount_within vc symbols counter (copy_cost Allocated_bytes ty))
        | _, Metric Time, (At_most | Exactly) | None, Calls _, _ -> unknown ())

let spend_wait_for_tasks vc tracker (store : Store.t) =
  if store.costs.spent = [] then store
  else
    Store.spend store (fun (counter : Costs.counter) ->
        match counter.resource with
        | Metric Time -> declare_unknown_amount vc tracker.runner.symbols counter
        | Metric (Allocations | Allocated_bytes) | Calls _ -> Costs.zero)

let find_call_target tracker target =
  List.find_map (fun (c, local) -> if c = target then Some local else None) tracker.call_targets

let make_may_be_target tracker (store : Store.t) term ty target =
  if term = target then Logic.Boolean true
  else
    match
      Option.bind (find_call_target tracker target) (fun l ->
          Locals.find_opt (Locals.Core_local l) store.types)
    with
    | Some target_ty when Encoding.sort_of ty = Encoding.sort_of target_ty ->
        Logic.equal term target
    | _ -> Logic.Boolean false

let lambda_captures_target tracker lambda target =
  match
    (Tables.Term_table.find_opt tracker.lambda_costs lambda, find_call_target tracker target)
  with
  | Some record, Some local -> List.mem local record.captures
  | _ -> false

let passes_recursive_lambda tracker (values : Store.passed_arg list) =
  List.exists
    (fun (arg : Store.passed_arg) ->
      match Tables.Term_table.find_opt tracker.lambda_costs arg.term with
      | Some r -> r.assumes_recursive_costs
      | None -> false)
    values

let rec list_providers = function
  | [] -> []
  | block :: outer ->
      List.map
        (fun provider -> (provider, outer))
        (List.concat_map (fun (p : Mir.provided) -> p.provides) block)
      @ list_providers outer

let compute_capability_amount vc (env : Env.t) (store : Store.t) ~symbols ~uses capability counter
    ~direct =
  let rec reach enclosing cap_set =
    let providers = list_providers enclosing in
    let find_provider used =
      List.find_opt (fun ((p : Core.provided), _) -> Path.equal p.capability used) providers
    in
    let reach_through ((p : Core.provided), outer) =
      match Interface.Definition.find_impl_interface env.lookups.interface p.impl with
      | Some impl ->
          if reach outer (Types.substitute_capabilities p.arguments impl.impl_uses) = 0 then 0
          else 2
      | None -> Env.raise_bug "the provided `%s` has no interface" (Path.show p.impl)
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
                (fun best p -> max best (reach_through p))
                (if Option.is_some (find_provider capability) then 0 else 1)
                providers
          | Capability_error _ | Capability_unless _ | Capability_unless_values _ -> 0))
      0 (Types.list_capabilities cap_set)
  in
  match reach store.provided_blocks uses with
  | 0 -> Costs.zero
  | 1 -> direct ()
  | _ -> declare_unknown_amount vc symbols counter

let compute_callee_amount vc ?method_cost ?capability_method ?(is_recursive = false) ?(clauses = [])
    ?(eval_clause = fun _ _ -> Costs.zero) ?(counts_provider_potential = false) tracker
    (after : Store.t) ~uses ~(values : Store.passed_arg list) (counter : Costs.counter) =
  let symbols = tracker.runner.symbols in
  let counted amount = Costs.make_counted_charge counter amount in
  let unknown () = declare_unknown_amount vc symbols counter in
  match (capability_method, counter.resource) with
  | Some (capability, name), Calls (Capability counted_cap | Capability_method (counted_cap, _)) ->
      counted
        (compute_capability_amount vc tracker.runner.env after ~symbols ~uses counted_cap counter
           ~direct:(fun () ->
             match counter.resource with
             | _ when not (Path.equal counted_cap capability) -> unknown ()
             | Calls (Capability_method (_, m)) when m <> name -> Costs.zero
             | _ -> Logic.int 1))
  | Some _, Calls (Through _) -> counted Costs.zero
  | _ -> (
      if is_recursive && counter.counting = Units then
        tracker.recursive_costs_assumed := !(tracker.recursive_costs_assumed) + 1;
      let is_rec_call =
        is_recursive && counter.counting = Units && List.mem counter tracker.bounded_counters
      in
      let find_clauses () =
        List.find_map
          (fun (cs : Contracts.clauses) ->
            let clause_locals =
              List.fold_left
                (fun map (i, (p : Mir.parameter)) ->
                  match List.find_opt (fun (a : Store.passed_arg) -> a.position = i) values with
                  | Some a -> Locals.add (Locals.Core_local p.local) a.term map
                  | None -> map)
                Locals.empty
                (List.mapi (fun i p -> (i, p)) cs.parameters)
            in
            match
              List.filter_map
                (fun c ->
                  if Costs.is_same_resource c ~locals:clause_locals counter then Some (cs, c)
                  else None)
                cs.costs
            with
            | [] -> None
            | matched ->
                let amort, plain =
                  List.partition (fun (_, (c : Mir.cost)) -> c.amortized) matched
                in
                Some (if counter.amortized then amort @ plain else plain @ amort))
          clauses
      in
      let eval_bound (cs, (cost : Mir.cost)) : Costs.charge =
        let exact_target =
          match (cost.resource, counter.resource) with
          | Calls (Capability _), Calls (Capability_method _) -> false
          | _ -> true
        in
        let counts_pot =
          cost.amortized
          || (counts_provider_potential && match cost.bound with Order_of _ -> true | _ -> false)
        in
        let raw = match cost.bound with Order_of f | At_most f | Exactly f -> eval_clause cs f in
        let is_converted = counts_pot <> counter.amortized in
        let amount =
          match (cost.bound, counter.counting) with
          | Order_of _, Units ->
              if is_rec_call then
                let hyp = Logic.at_least_zero (Costs.bound raw) in
                if counter.resource = Metric Time then Logic.add hyp (Logic.int 1) else hyp
              else
                let u = Costs.units (if is_converted then raw else Costs.reduce_constants raw) in
                if exact_target then u else declare_bounded_amount vc symbols u
          | (At_most _ | Exactly _), Units -> Logic.at_least_zero raw
          | At_most _, (At_most | Exactly) -> declare_bounded_amount vc symbols raw
          | Exactly _, (At_most | Exactly) ->
              if exact_target then raw else declare_bounded_amount vc symbols raw
          | Order_of _, (At_most | Exactly) -> unknown ()
        in
        { amount; counted = (if counts_pot then Potential_change else No_potential) }
      in
      if counter.counting = Units && (not is_rec_call) && passes_recursive_lambda tracker values
      then counted (unknown ())
      else
        match counter.resource with
        | Calls (Capability cap | Capability_method (cap, _)) ->
            counted
              (compute_capability_amount vc tracker.runner.env after ~symbols ~uses cap counter
                 ~direct:(fun () ->
                   match find_clauses () with
                   | Some (c :: _) -> (eval_bound c).amount
                   | Some [] | None -> unknown ()))
        | Calls (Through term) -> (
            let reaches =
              Logic.disjunction
                (List.filter_map
                   (fun (a : Store.passed_arg) ->
                     if lambda_captures_target tracker a.term term then Some (Logic.Boolean true)
                     else
                       match make_may_be_target tracker after a.term a.type_ term with
                       | Logic.Boolean false -> None
                       | f -> Some f)
                   values)
            in
            match reaches with
            | Logic.Boolean false -> counted Costs.zero
            | reaches ->
                let receiving = List.filter (fun (a : Store.passed_arg) -> a.term = term) values in
                let captured =
                  List.exists
                    (fun (a : Store.passed_arg) -> lambda_captures_target tracker a.term term)
                    values
                in
                counted
                  (match find_clauses () with
                  | Some cs
                    when (not captured) && receiving <> []
                         && List.length cs >= List.length receiving ->
                      List.fold_left
                        (fun acc c -> Logic.add acc (eval_bound c).amount)
                        Costs.zero cs
                  | _ -> Costs.make_conditional_amount reaches (unknown ())))
        | Metric _ -> (
            match find_clauses () with
            | Some (c :: _) -> eval_bound c
            | Some [] | None -> (
                match (method_cost, counter.resource, counter.counting) with
                | Some mc, Metric Time, Units ->
                    {
                      amount = Logic.add (mc Language.Metric.Time) (Logic.int 1);
                      counted = Potential_growth;
                    }
                | Some mc, Metric ((Allocations | Allocated_bytes) as m), _ ->
                    {
                      amount = compute_amount_within vc symbols counter (mc m);
                      counted = No_potential;
                    }
                | _ -> counted (unknown ()))))

let to_pot_args (values : Store.passed_arg list) =
  List.map (fun (p : Store.passed_arg) -> (p.position, p.mode, p.declared_type, p.term)) values

let spend_call vc tracker (store : Store.t) (callee : Callee.t) (values : Store.passed_arg list)
    (kind : call_kind) =
  if store.costs.spent = [] then store
  else
    let env = tracker.runner.env and symbols = tracker.runner.symbols in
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
        spend_operation vc tracker ~after:store ~potential_change:None
          (compute_callee_amount vc ?method_cost ?capability_method tracker store ~uses:callee.uses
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
        let clauses = Contracts.list_clause_sets contract in
        let counts_provider_potential = Option.is_some definition.capability_method in
        let potential_change () =
          let args_change =
            Potentials.compute_arguments_potential_change env symbols (to_pot_args values) ~changed
          in
          let output_pot =
            match (contract.result_kind, final) with
            | `Lends, Some f ->
                Logic.subtract
                  (Potentials.compute_potential env symbols result_type result)
                  (Potentials.compute_potential env symbols result_type f)
            | `Lends, None -> Costs.zero
            | `Returns, _ -> Potentials.compute_potential env symbols result_type result
          in
          Logic.add args_change output_pot
        in
        spend_operation vc tracker ~after:store
          ~note:(fun counter amount ->
            let has_clause predicate =
              match counter.resource with
              | Metric m ->
                  List.exists
                    (fun (cs : Contracts.clauses) ->
                      List.exists
                        (fun (c : Mir.cost) -> c.resource = Metric m && predicate c)
                        cs.costs)
                    clauses
              | Calls _ -> true
            in
            tracker.call_amounts <-
              {
                call = Env.quote source origin;
                callee = definition.path;
                states_cost = has_clause (fun _ -> true);
                counts_potential =
                  (match counter.resource with
                  | Calls _ -> false
                  | Metric _ ->
                      has_clause (fun c ->
                          c.amortized
                          || counts_provider_potential
                             && match c.bound with Order_of _ -> true | _ -> false));
                counter;
                amount;
              }
              :: tracker.call_amounts)
          ~potential_change:(Some potential_change)
          (compute_callee_amount vc ?method_cost:(method_cost_of definition)
             ?capability_method:definition.capability_method ~is_recursive ~clauses ~eval_clause
             ~counts_provider_potential tracker store ~uses:callee.uses ~values)

let spend_indirect_call vc tracker (after : Store.t) ~location (function_type : Types.function_type)
    callee_term (values : Store.passed_arg list) ~changed ~result_type ~result =
  if after.costs.spent = [] then after
  else
    let env = tracker.runner.env and symbols = tracker.runner.symbols in
    spend_operation vc tracker ~after
      ~potential_change:
        (Some
           (fun () ->
             Potentials.compute_call_potential_change env symbols (to_pot_args values) ~changed
               ~result_type ~result))
      (fun counter ->
        let counted amount = Costs.make_counted_charge counter amount in
        let plain amount : Costs.charge = { amount; counted = No_potential } in
        match counter.resource with
        | _ when counter.counting = Units && passes_recursive_lambda tracker values ->
            counted (declare_unknown_amount vc symbols counter)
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
                | Order_of :: _, Units -> plain (Logic.int 1)
                | Exactly_cost amount :: _, (At_most | Exactly) -> plain (Logic.Integer amount)
                | _, (Units | At_most) ->
                    plain (compute_amount_within vc symbols counter (make_cost ()))
                | _, Exactly ->
                    let cost = make_cost () in
                    if cost <> Costs.zero then
                      Vc.emit_assert vc
                        (Vc.make_check
                           ~holds_when:
                             (if Store.is_conditional_counter after counter then env.condition
                              else [])
                           location
                           (Upper_bound_in_exact_cost
                              { metric; call = { at = location; callee = None } })
                           (Logic.equal cost Costs.zero));
                    plain cost))
        | Calls (Through term) ->
            counted
              (if lambda_captures_target tracker callee_term term then
                 declare_unknown_amount vc symbols counter
               else
                 Costs.make_conditional_amount
                   (make_may_be_target tracker after callee_term (Types.Function function_type) term)
                   (Logic.int 1))
        | Calls (Capability cap | Capability_method (cap, _)) ->
            counted
              (compute_capability_amount vc tracker.runner.env after ~symbols
                 ~uses:function_type.uses cap counter ~direct:(fun () ->
                   declare_unknown_amount vc symbols counter)))

let spend_intrinsic vc tracker (store : Store.t) operation (values : Store.passed_arg list) ~changed
    ~result_type ~result =
  if store.costs.spent = [] then store
  else
    let env = tracker.runner.env and symbols = tracker.runner.symbols in
    spend_operation vc tracker ~after:store
      ~potential_change:
        (Some
           (fun () ->
             if Potentials.keeps_potential operation then Costs.zero
             else
               Potentials.compute_call_potential_change env symbols (to_pot_args values) ~changed
                 ~result_type ~result))
      (fun counter ->
        let cost = Intrinsic.classify_cost operation in
        let plain amount : Costs.charge = { amount; counted = No_potential } in
        let unknown () =
          Costs.make_counted_charge counter (declare_unknown_amount vc symbols counter)
        in
        match counter.resource with
        | Metric Time -> (
            match (cost.time, counter.counting) with
            | Constant_time, _ -> plain Costs.zero
            | Linear_in pos, Units -> (
                match
                  Option.bind
                    (List.find_opt (fun (p : Store.passed_arg) -> p.position = pos) values)
                    (fun p ->
                      Option.map
                        (fun elem -> (elem, p.type_, p.term))
                        (Encoding.find_storage_element p.type_))
                with
                | Some (elem, storage_ty, term) ->
                    plain
                      (Sequences.make_length elem
                         (Logic.Apply (Logic.Symbol.Model storage_ty, [ term ])))
                | None -> unknown ())
            | (Linear_in _ | Unbounded_time), _ -> unknown ())
        | Metric (Allocations | Allocated_bytes) -> (
            match cost.allocations with
            | No_allocations -> plain Costs.zero
            | Unknown_allocations -> unknown ())
        | Calls _ -> Costs.make_counted_charge counter Costs.zero)
