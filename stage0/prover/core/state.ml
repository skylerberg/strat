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
  Option.bind (Tables.Term_table.find_opt table term) (fun record ->
      List.assoc_opt metric record.bounds)

type call_amount = {
  call : Catalog.Prover.quoted;
  callee : Path.t;
  states_cost : bool;
  counts_potential : bool;
  counter : Costs.counter;
  amount : Logic.term;
}

type cost_tracker = {
  blocked_holders : string list;
  call_targets : (Logic.term * Core.local) list;
  bounded_counters : Costs.counter list;
  mutable call_amounts : call_amount list;
  recursive_costs_assumed : int ref;
}

type access_region = Single of Logic.term | Slice of { start : Logic.term; stop : Logic.term }

type callback_context = {
  cb_source : Env.source;
  cb_substitution : Types.substitution;
  cb_locals : Logic.term Locals.t;
  cb_types : Types.ty Locals.t;
}

type callable_knowledge =
  | Lambda_body of {
      body : int;
      captures : (Core.local * Types.ty * Logic.term * bool) list;
      type_ : Types.ty;
    }
  | Named_function of { path : Path.t; instantiation : Types.instantiation; type_ : Types.ty }
  | Callback_parameter of {
      name : string;
      type_ : Types.ty;
      contract : Mir.callback;
      inherited : callback_context option;
    }
  | Unknown_callable

type passed_arg = {
  position : int;
  mode : Language.Mode.t;
  place : Mir.place option;
  type_ : Types.ty;
  declared_type : Types.ty;
  term : Logic.term;
}

type lend_target =
  | Storage_element of {
      storage_place : Mir.place;
      storage_type : Types.ty;
      element_type : Types.ty;
      index : Logic.term;
      origin : Core.origin;
      location : Obligation.location;
    }
  | Contract_call of {
      origin : Core.origin;
      location : Obligation.location;
      callee : Callee.t;
      definition : Callee.definition;
      contract : Contracts.contract;
      passed_args : passed_arg list;
      lent_term : Logic.term;
      part_type : Types.ty;
      declared_part_type : Types.ty;
      is_recursive : bool;
    }

and active_lend = { part_key : Locals.local; part_type : Types.ty; target : lend_target }

and element_access = {
  node : Core.id;
  region : access_region;
  guard : Logic.term;
  origin : Core.origin;
}

and cost_state = {
  spent : (Costs.counter * Logic.term) list;
  conditional_counters : Costs.counter list;
}

and spec_mode = {
  in_axiom : bool;
  result : Logic.term option;
  final_result : Logic.term option;
  binders : (Logic.symbol * Logic.sort * Logic.term) list;
  holds_when : Types.condition;
  evaluating_requires : Path.t list;
  limiting : Logic.symbol list;
  expected_sort : Logic.sort;
}

and termination_hooks = {
  check_call :
    t ->
    origin:Core.origin ->
    ?fallback_origin:Core.origin ->
    Callee.t ->
    (int * Logic.term) list ->
    unit;
}

and return_exit = { state : t; value : Logic.term option; origin : Core.origin }

and yield_exit = {
  state : t;
  mode : Language.Mode.t;
  value : Logic.term;
  yielded : Mir.yielded;
  origin : Core.origin;
}

and cancel_exit = {
  state : t;
  winner : Mir.local;
  number : int;
  returned_key : Locals.local option;
}

and exits = {
  returns : return_exit list;
  yields : yield_exit list;
  breaks : t list;
  continues : t list;
  cancels : cancel_exit list;
}

and outcome = { fallthrough : t option; exits : exits }
and block_outcome = { value : (t * Logic.term) option; exits : exits }

and lower_hooks = {
  statements : t -> Mir.statement list -> outcome;
  block : t -> Mir.block -> block_outcome;
  eval_formula : t -> emit_checks:bool -> ?in_axiom:bool -> Mir.formula -> Logic.term;
  check_escaping_callback : t -> Logic.term -> unit;
}

and t = {
  sink : Obligations.sink;
  env : Env.t;
  hooks : lower_hooks;
  lambda_costs : lambda_costs;
  source : Env.source;
  substitution : Types.substitution;
  infos : Mir.local_info array;
  lambdas : Mir.body array;
  is_ghost : bool;
  spec : spec_mode option;
  bound_vars : Logic.symbol list;
  charges : cost_tracker option;
  termination : termination_hooks option;
  provided_mut : Mir.place list;
  condition : Logic.term;
  locals : Logic.term Locals.t;
  types : Types.ty Locals.t;
  old_locals : Logic.term Locals.t;
  aliases : (Logic.term * Mir.place) list Locals.t;
  changed_in_place : Mir.local list;
  valid_terms : (Types.ty * Logic.term) list;
  visited : Logic.term option;
  active_lends : active_lend list;
  element_accesses : element_access list;
  callables : (Logic.term * callable_knowledge) list;
  local_callables : callable_knowledge Locals.t;
  costs : cost_state;
  provided_blocks : Mir.provided list list;
}

let create ~sink ~hooks ~lambda_costs ~source ~substitution ?(infos = [||]) ?(lambdas = [||])
    ?(is_ghost = false) ?spec ?charges ?termination () =
  {
    sink;
    env = Obligations.env sink;
    hooks;
    lambda_costs;
    source;
    substitution;
    infos;
    lambdas;
    is_ghost;
    spec;
    bound_vars = [];
    charges;
    termination;
    provided_mut = [];
    condition = Logic.Boolean true;
    locals = Locals.empty;
    types = Locals.empty;
    old_locals = Locals.empty;
    aliases = Locals.empty;
    changed_in_place = [];
    valid_terms = [];
    visited = None;
    active_lends = [];
    element_accesses = [];
    callables = [];
    local_callables = Locals.empty;
    costs = { spent = []; conditional_counters = [] };
    provided_blocks = [];
  }

let symbols state = Obligations.symbols state.sink
let can_name state = Option.is_none state.spec && state.bound_vars = []
let is_spec state = Option.is_some state.spec
let is_in_axiom state = match state.spec with Some spec -> spec.in_axiom | None -> false
let assume state fact = Obligations.assume state.sink ~under:state.condition fact
let assumes state facts = Obligations.assumes state.sink ~under:state.condition facts
let assume_raw state fact = Obligations.assume_raw state.sink fact
let assert_ state check = Obligations.assert_ state.sink ~under:state.condition check
let asserts state checks = Obligations.asserts state.sink ~under:state.condition checks
let note state item = Obligations.note state.sink item
let notes state items = Obligations.notes state.sink items
let emit_evaluated state ev = Obligations.emit_evaluated state.sink ~under:state.condition ev
let scoped state fn = Obligations.scoped state.sink (fun () -> fn state)

let scoped_under state fn =
  Obligations.scoped_under state.sink state.condition (fun () ->
      fn { state with condition = Logic.Boolean true })

let collect state ?assume_asserts fn =
  Obligations.collect state.sink ?assume_asserts (fun () ->
      fn { state with condition = Logic.Boolean true })

let evaluate_silently state fn =
  let _, _, value = collect state ~assume_asserts:false fn in
  value

let decide_clause_condition state ~substitution holds_when =
  match Conditions.decide state.env ~substitution holds_when with
  | Always | In_run _ -> Some (Types.substitute_condition substitution holds_when)
  | Elsewhere (Some undecided) ->
      if undecided <> [] then note state (Check.Undecided undecided);
      None
  | Elsewhere None -> None

let mark state = Obligations.mark state.sink
let facts_since state start = Obligations.facts_since state.sink start

let name_condition state term =
  match term with
  | Logic.Boolean _ | Logic.Symbol _ -> term
  | _ when can_name state ->
      let path = Symbols.fresh (symbols state) "path" Logic.Bool in
      Obligations.assume_raw state.sink (Logic.equal path term);
      path
  | _ -> term

let restrict state guard =
  { state with condition = name_condition state (Check.conjoin state.condition guard) }

let lower_statements state stmts = state.hooks.statements state stmts
let lower_block state block = state.hooks.block state block

let eval_formula state ~emit_checks ?in_axiom formula =
  state.hooks.eval_formula state ~emit_checks ?in_axiom formula

let in_spec ?source ?substitution ?result ?final_result ?holds_when state =
  let base =
    match state.spec with
    | Some spec -> spec
    | None ->
        {
          in_axiom = false;
          result = None;
          final_result = None;
          binders = [];
          holds_when = [];
          evaluating_requires = [];
          limiting = [];
          expected_sort = Logic.Bool;
        }
  in
  {
    state with
    source = Option.value source ~default:state.source;
    substitution = Option.value substitution ~default:state.substitution;
    spec =
      Some
        {
          base with
          result = (match result with Some _ -> result | None -> base.result);
          final_result =
            (match final_result with Some _ -> final_result | None -> base.final_result);
          holds_when = Option.value holds_when ~default:base.holds_when;
        };
  }

let enter_isolated_body ?env ?source ?substitution ?lambdas ?(bound_vars = []) ?spec ?charges
    ?termination ?(callables = []) ~infos ~is_ghost state =
  {
    sink = state.sink;
    env = Option.value env ~default:state.env;
    hooks = state.hooks;
    lambda_costs = state.lambda_costs;
    source = Option.value source ~default:state.source;
    substitution = Option.value substitution ~default:state.substitution;
    infos;
    lambdas = Option.value lambdas ~default:state.lambdas;
    is_ghost;
    spec;
    bound_vars;
    charges;
    termination;
    provided_mut = [];
    condition = Logic.Boolean true;
    locals = Locals.empty;
    types = Locals.empty;
    old_locals = Locals.empty;
    aliases = Locals.empty;
    changed_in_place = [];
    valid_terms = [];
    visited = None;
    active_lends = [];
    element_accesses = [];
    callables;
    local_callables = Locals.empty;
    costs = { spent = []; conditional_counters = [] };
    provided_blocks = [];
  }

let eval_theory_formula (state : t) ~source ~substitution ~self ~locals ~result ~binders
    (formula : Mir.formula) =
  let all_locals =
    match self with
    | Some (ty, term) -> (Locals.Core_local Self, ty, term) :: locals
    | None -> locals
  in
  let local_map =
    List.fold_left (fun map (key, _, term) -> Locals.add key term map) Locals.empty all_locals
  in
  let type_map =
    List.fold_left (fun map (key, ty, _) -> Locals.add key ty map) Locals.empty all_locals
  in
  let spec =
    {
      in_axiom = false;
      result;
      final_result = None;
      binders;
      holds_when = formula.holds_when;
      evaluating_requires = [];
      limiting = [];
      expected_sort =
        Encoding.sort_of (Encoding.substitute_type state.env substitution formula.type_);
    }
  in
  let base =
    enter_isolated_body state ~source ~substitution ~infos:formula.locals ~lambdas:formula.lambdas
      ~is_ghost:true ~spec
  in
  let child = { base with locals = local_map; types = type_map; old_locals = local_map } in
  let assumptions, _checks, term =
    collect child ~assume_asserts:false (fun collected ->
        eval_formula collected ~emit_checks:true ~in_axiom:false formula)
  in
  (term, assumptions)

let enter_pure state = { state with env = Capabilities.enter_pure state.env }

let enter_capabilities state uses =
  { state with env = Capabilities.enter_capabilities state.env uses }

let empty_spec_mode expected_sort : spec_mode =
  {
    in_axiom = false;
    result = None;
    final_result = None;
    binders = [];
    holds_when = [];
    evaluating_requires = [];
    limiting = [];
    expected_sort;
  }

let with_spec_sort state expected_sort =
  match state.spec with
  | Some spec -> { state with spec = Some { spec with expected_sort } }
  | None -> state

let with_visited state visited = { state with visited }

let init_costs state sources =
  let spent, conditional_counters =
    List.fold_left
      (fun (spent, conds) (counter, holds_when) ->
        let spent =
          if List.mem_assoc counter spent then spent else (counter, Logic.int 0) :: spent
        in
        let conds = if holds_when = [] || List.mem counter conds then conds else counter :: conds in
        (spent, conds))
      (state.costs.spent, state.costs.conditional_counters)
      sources
  in
  { state with costs = { spent; conditional_counters } }

let spend state delta =
  match state.costs.spent with
  | [] -> state
  | entries ->
      let spent =
        List.map
          (fun (counter, total) ->
            match delta counter with
            | Logic.Integer amount when Z.equal amount Z.zero -> (counter, total)
            | added -> (counter, Logic.add total added))
          entries
      in
      { state with costs = { state.costs with spent } }

let lookup_spent state counter =
  match List.assoc_opt counter state.costs.spent with
  | Some amount -> amount
  | None -> Env.raise_bug "a store is asked for the amount of a counter that it does not count"

let set_spent state spent = { state with costs = { state.costs with spent } }
let is_conditional_counter state counter = List.mem counter state.costs.conditional_counters

let push_provided state provided =
  { state with provided_blocks = provided :: state.provided_blocks }

let bind state key ty term =
  {
    state with
    locals = Locals.add key term state.locals;
    types = Locals.add key ty state.types;
    local_callables = Locals.remove key state.local_callables;
  }

let add_lend state lend = { state with active_lends = lend :: state.active_lends }

let pop_lends predicate state =
  let matching, remaining = List.partition predicate state.active_lends in
  (matching, { state with active_lends = remaining })

let pop_lends_for_locals state keys =
  if keys = [] then ([], state) else pop_lends (fun lend -> List.mem lend.part_key keys) state

let pop_all_lends state = (state.active_lends, { state with active_lends = [] })

let record_callable state term knowledge =
  { state with callables = (term, knowledge) :: List.remove_assoc term state.callables }

let find_callable state term = List.assoc_opt term state.callables

let record_local_callable state key knowledge =
  { state with local_callables = Locals.add key knowledge state.local_callables }

let find_local_callable state key = Locals.find_opt key state.local_callables

let find_callable_for_place state place term =
  match place with
  | Some { Mir.root = Local local; projections = [] } -> (
      match find_local_callable state (Locals.make_key state.infos local) with
      | Some _ as hit -> hit
      | None -> find_callable state term)
  | _ -> find_callable state term

let snapshot_old state = { state with old_locals = state.locals }

let mark_changed state local =
  if List.mem local state.changed_in_place then state
  else { state with changed_in_place = local :: state.changed_in_place }

let is_changed state local = List.mem local state.changed_in_place

let note_valid state ty term =
  let ty = Types.erase_views ty in
  if List.mem (ty, term) state.valid_terms then state
  else { state with valid_terms = (ty, term) :: state.valid_terms }

let is_known_valid state ty term = List.mem (Types.erase_views ty, term) state.valid_terms

let remove_locals state keys =
  List.fold_left
    (fun acc key ->
      {
        acc with
        locals = Locals.remove key acc.locals;
        aliases = Locals.remove key acc.aliases;
        local_callables = Locals.remove key acc.local_callables;
      })
    state keys

let keep_core_locals map =
  Locals.filter
    (fun key _ -> match key with Locals.Core_local _ -> true | Mir_local _ -> false)
    map

let strip_mir_locals state =
  {
    state with
    locals = keep_core_locals state.locals;
    types = keep_core_locals state.types;
    old_locals = keep_core_locals state.old_locals;
    aliases = keep_core_locals state.aliases;
    local_callables = keep_core_locals state.local_callables;
  }

let enter_ghost_block ?termination ~infos ~lambdas state =
  enter_pure
    {
      (strip_mir_locals state) with
      is_ghost = true;
      spec = None;
      charges = None;
      termination;
      provided_mut = [];
      infos;
      lambdas;
    }

let merge ?merged_condition ~condition left right =
  let can_name_here = can_name left in
  let syms = symbols left in
  let merged_condition =
    match merged_condition with
    | Some cond -> cond
    | None ->
        name_condition left
          (if left.condition = right.condition then left.condition
           else Logic.( ||| ) left.condition right.condition)
  in
  let types =
    Locals.merge
      (fun _ a b -> match (a, b) with Some ty, _ -> Some ty | None, b -> b)
      left.types right.types
  in
  let locals =
    Locals.merge
      (fun id left_val right_val ->
        match (left_val, right_val) with
        | Some a, Some b when a = b -> Some a
        | Some a, Some b -> (
            if not can_name_here then Some (Logic.ite condition a b)
            else
              match (a, b) with
              | Logic.Boolean _, Logic.Boolean _ -> Some (Logic.ite condition a b)
              | _ ->
                  let sort =
                    match Locals.find_opt id types with
                    | Some ty -> Encoding.sort_of ty
                    | None -> Logic.Int
                  in
                  let joined = Symbols.fresh syms "joined" sort in
                  Obligations.assume_raw left.sink
                    (Check.imply (Check.conjoin merged_condition condition) (Logic.equal joined a));
                  Obligations.assume_raw left.sink
                    (Check.imply
                       (Check.conjoin merged_condition (Logic.not_ condition))
                       (Logic.equal joined b));
                  Some joined)
        | Some a, None -> Some a
        | None, Some b -> Some b
        | None, None -> None)
      left.locals right.locals
  in
  let aliases =
    Locals.merge
      (fun _ a b ->
        match (a, b) with
        | Some xs, Some ys when xs = ys -> Some xs
        | Some xs, Some ys ->
            let guard_list c xs = List.map (fun (g, p) -> (Logic.( &&& ) c g, p)) xs in
            Some (guard_list condition xs @ guard_list (Logic.not_ condition) ys)
        | Some xs, None -> Some xs
        | None, Some ys -> Some ys
        | None, None -> None)
      left.aliases right.aliases
  in
  let changed_in_place =
    List.fold_left
      (fun acc local -> if List.mem local acc then acc else local :: acc)
      left.changed_in_place right.changed_in_place
  in
  let valid_terms = List.filter (fun entry -> List.mem entry right.valid_terms) left.valid_terms in
  let callables =
    List.fold_left
      (fun acc (term, knowledge) ->
        if List.mem_assoc term acc then acc else (term, knowledge) :: acc)
      left.callables right.callables
  in
  let local_callables =
    Locals.merge
      (fun _ left_entry right_entry ->
        match (left_entry, right_entry) with
        | Some first, Some second when first = second -> Some first
        | _ -> None)
      left.local_callables right.local_callables
  in
  let list_renamings incoming_locals =
    Locals.fold
      (fun id joined acc ->
        match Locals.find_opt id incoming_locals with
        | Some incoming when incoming != joined && incoming <> joined -> (incoming, joined) :: acc
        | _ -> acc)
      locals []
  in
  let name_spent amount =
    if not can_name_here then amount
    else
      let sym = Symbols.fresh syms "spent" Logic.Int in
      Obligations.assume_raw left.sink (Logic.equal sym amount);
      sym
  in
  let spent =
    Costs.join_spent left.costs.spent
      ~paths:
        [
          (condition, list_renamings left.locals, left.costs.spent);
          (Logic.not_ condition, list_renamings right.locals, right.costs.spent);
        ]
      ~name:name_spent
  in
  let conditional_counters =
    List.fold_left
      (fun acc c -> if List.mem c acc then acc else c :: acc)
      left.costs.conditional_counters right.costs.conditional_counters
  in
  let element_accesses =
    List.fold_left
      (fun acc access -> if List.mem access acc then acc else access :: acc)
      left.element_accesses right.element_accesses
  in
  {
    left with
    condition = merged_condition;
    locals;
    types;
    aliases;
    changed_in_place;
    valid_terms;
    element_accesses;
    callables;
    local_callables;
    costs = { spent; conditional_counters };
  }

let join = function
  | [] -> None
  | [ single ] -> Some single
  | first :: rest ->
      Some (List.fold_left (fun acc state -> merge ~condition:state.condition state acc) first rest)

let havoc_parts state (parts : (Locals.local * string list) list) =
  let env = state.env and syms = symbols state in
  let grouped =
    List.fold_left
      (fun acc (key, fields) ->
        match List.assoc_opt key acc with
        | Some existing -> (key, fields :: existing) :: List.remove_assoc key acc
        | None -> (key, [ fields ]) :: acc)
      [] parts
  in
  let havoc_value label ~entry_valid ty =
    let fresh = Symbols.fresh syms label (Encoding.sort_of ty) in
    assume state (Encoding.make_in_range ty fresh);
    let valid_fresh = Validity_theory.make_valid_term env ty fresh in
    (match entry_valid with
    | None -> assume state valid_fresh
    | Some cond -> assume state (Logic.( ==> ) cond valid_fresh));
    fresh
  in
  List.fold_left
    (fun state (key, field_lists) ->
      match (Locals.find_opt key state.types, Locals.find_opt key state.locals) with
      | Some ty, Some current ->
          let is_valid = is_known_valid state ty current in
          let entry_valid =
            if is_valid then None else Some (Validity_theory.make_valid_term env ty current)
          in
          if not (List.exists (( = ) []) field_lists) then
            let next, valids =
              List.fold_left
                (fun (value, valids) fields ->
                  let replaced = ref None in
                  match
                    Encoding.replace_part env ty value fields (fun part_ty _ ->
                        let fresh = havoc_value "loop.part" ~entry_valid part_ty in
                        if is_valid then replaced := Some (part_ty, fresh);
                        fresh)
                  with
                  | Some next ->
                      (next, Option.fold ~none:valids ~some:(fun p -> p :: valids) !replaced)
                  | None ->
                      let fresh = havoc_value "loop.havoc" ~entry_valid ty in
                      (fresh, if is_valid then (ty, fresh) :: valids else valids))
                (current, []) field_lists
            in
            List.fold_left (fun acc (t, v) -> note_valid acc t v) (bind state key ty next) valids
          else
            let fresh = havoc_value "loop.havoc" ~entry_valid ty in
            let bound = bind state key ty fresh in
            if is_valid then note_valid bound ty fresh else bound
      | Some ty, None ->
          let fresh = havoc_value "loop.havoc" ~entry_valid:None ty in
          note_valid (bind state key ty fresh) ty fresh
      | None, _ -> state)
    state grouped

let regions_disjoint first second =
  match (first, second) with
  | Single i1, Single i2 -> Logic.not_ (Logic.equal i1 i2)
  | Single i, Slice { start; stop } | Slice { start; stop }, Single i ->
      Logic.(less i start ||| less_equal stop i)
  | Slice { start = s1; stop = e1 }, Slice { start = s2; stop = e2 } ->
      Logic.(less_equal e1 s1 ||| less_equal e2 s2 ||| less_equal e1 s2 ||| less_equal e2 s1)

let combine_guards left right =
  if left == right || left = right then Some left
  else
    let left_parts = Logic.list_conjuncts left and right_parts = Logic.list_conjuncts right in
    if
      List.mem (Logic.Boolean false) right_parts
      || List.exists
           (fun part -> part = Logic.Boolean false || List.mem (Logic.not_ part) right_parts)
           left_parts
    then None
    else Some (Logic.( &&& ) left right)

let shift_region offset = function
  | Single index -> Single (Logic.add offset index)
  | Slice { start; stop } -> Slice { start = Logic.add offset start; stop = Logic.add offset stop }

let read_innermost_node selection =
  match List.rev selection with
  | innermost :: _ -> innermost
  | [] -> Env.raise_bug "a selection of no range or element"

let list_selected_places accesses ?innermost_entry selection =
  let list_entries node = List.filter (fun access -> access.node = node) accesses in
  let rec walk offset guard = function
    | [] -> Env.raise_bug "a selection of no range or element"
    | [ innermost ] ->
        let entries =
          match innermost_entry with Some entry -> [ entry ] | None -> list_entries innermost
        in
        List.filter_map
          (fun entry ->
            Option.map
              (fun guard -> { entry with guard; region = shift_region offset entry.region })
              (combine_guards guard entry.guard))
          entries
    | range :: inner ->
        List.concat_map
          (fun entry ->
            match (combine_guards guard entry.guard, entry.region) with
            | None, _ -> []
            | Some guard, Slice { start; _ } -> walk (Logic.add offset start) guard inner
            | Some _, Single _ -> Env.raise_bug "a selection that selects inside an element")
          (list_entries range)
  in
  walk (Logic.int 0) (Logic.Boolean true) selection

let note_element_access state ~(node : Core.id) ~(origin : Core.origin)
    ?(guard = Logic.Boolean true) (region : access_region) =
  if state.is_ghost || not (Env.is_home state.env state.source) then state
  else
    let pairs = state.env.lookups.list_must_be_disjoint state.source.key in
    let mentions (first, second) = List.mem node first || List.mem node second in
    if not (List.exists mentions pairs) then state
    else
      let guard = Check.conjoin state.condition guard in
      let entry = { node; region; guard; origin } in
      if List.mem entry state.element_accesses then state
      else
        let existing = state.element_accesses in
        let state = { state with element_accesses = entry :: existing } in
        let location = Env.locate state.env state.source origin in
        List.iter
          (fun (first, second) ->
            let left_places, right_places =
              if read_innermost_node first = node then
                ( list_selected_places existing ~innermost_entry:entry first,
                  list_selected_places existing second )
              else if read_innermost_node second = node then
                ( list_selected_places existing first,
                  list_selected_places existing ~innermost_entry:entry second )
              else ([], [])
            in
            List.iter
              (fun (left : element_access) ->
                List.iter
                  (fun (right : element_access) ->
                    Option.iter
                      (fun both_run ->
                        assert_ state
                          (Check.make location
                             (May_alias
                                {
                                  first = Env.quote state.source left.origin;
                                  second = Env.quote state.source right.origin;
                                })
                             (Logic.( ==> ) both_run (regions_disjoint left.region right.region))))
                      (combine_guards left.guard right.guard))
                  right_places)
              left_places)
          pairs;
        state

let bind_clauses state (clauses : Contracts.clauses) ~substitution ~entries ~exits ~result
    ?final_result ?(binders = []) ?(evaluating_requires = []) ?(limiting = []) () =
  let locals, old_locals, types =
    List.fold_left
      (fun (locals, old_locals, types) (index, (parameter : Mir.parameter)) ->
        let ty = Encoding.substitute_type state.env substitution parameter.type_ in
        let key = Locals.Core_local parameter.local in
        let entry = List.assoc_opt index entries in
        let exit_val = List.assoc_opt index exits in
        let types = Locals.add key ty types in
        let old_locals =
          match entry with Some term -> Locals.add key term old_locals | None -> old_locals
        in
        let locals =
          match (exit_val, entry) with
          | Some term, _ | None, Some term -> Locals.add key term locals
          | None, None -> locals
        in
        (locals, old_locals, types))
      (Locals.empty, Locals.empty, Locals.empty)
      (List.mapi (fun index parameter -> (index, parameter)) clauses.parameters)
  in
  let spec =
    {
      (empty_spec_mode Logic.Bool) with
      result;
      final_result;
      binders;
      evaluating_requires;
      limiting;
    }
  in
  let base =
    enter_isolated_body state ~source:clauses.callee ~substitution ~infos:[||] ~lambdas:[||]
      ~bound_vars:state.bound_vars ~is_ghost:true ~spec ~callables:state.callables
  in
  { base with condition = state.condition; locals; types; old_locals }

let inspect_lend_mentions (formula : Mir.formula) =
  let has_final = ref false in
  let has_result = ref false in
  let has_post_self = ref false in
  let check_place (place : Mir.place) =
    match place.root with
    | Local local -> (
        match formula.locals.(local).kind with
        | Source { local = Self; _ } -> has_post_self := true
        | _ -> ())
    | Constant _ | Literal _ -> ()
  in
  let check_operand = function
    | Mir.Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> check_place place
    | Immediate _ -> ()
  in
  Mir.iter_formula
    (fun (statement : Mir.statement) ->
      match statement.kind with
      | Basic (Assign { value = Specification Final_result; _ }) -> has_final := true
      | Basic (Assign { value = Specification Result; _ }) -> has_result := true
      | Basic (Assign { value = Operand op | Copy op | Not op | Convert { value = op; _ }; _ }) ->
          check_operand op
      | Basic (Assign { value = Compare { left; right; _ }; _ }) ->
          check_operand left;
          check_operand right
      | Basic (Assign { value = Operation { operands; _ }; _ }) -> List.iter check_operand operands
      | Basic (Assign { value = Construct { fields; _ }; _ }) ->
          List.iter (fun (_, op) -> check_operand op) fields
      | Basic (Assign { value = Is_variant { place; _ }; _ }) -> check_place place
      | Basic (Assign { value = Specification (Identical (l, r)); _ }) ->
          check_operand l;
          check_operand r
      | Basic (Assign { value = Specification (Applied { arguments; _ }); _ }) ->
          List.iter check_operand arguments
      | Basic (Call { call; _ }) ->
          List.iter (fun (arg : Mir.argument) -> check_operand arg.value) call.arguments
      | _ -> ())
    formula;
  Option.iter check_operand formula.value.value;
  (!has_final, !has_result, !has_post_self)

let holds_where_lent (formula : Mir.formula) =
  let has_final, _, _ = inspect_lend_mentions formula in
  not has_final

let holds_at_lend_end (formula : Mir.formula) =
  let has_final, has_result, has_post_self = inspect_lend_mentions formula in
  has_final || ((not has_result) && has_post_self)

let empty_exits = { returns = []; yields = []; breaks = []; continues = []; cancels = [] }
let terminated = { fallthrough = None; exits = empty_exits }
let empty_block_outcome = { value = None; exits = empty_exits }
let continue_with state = { fallthrough = Some state; exits = empty_exits }

let has_exits exits =
  exits.returns <> [] || exits.yields <> [] || exits.breaks <> [] || exits.continues <> []
  || exits.cancels <> []

let append_exits first second =
  {
    returns = first.returns @ second.returns;
    yields = first.yields @ second.yields;
    breaks = first.breaks @ second.breaks;
    continues = first.continues @ second.continues;
    cancels = first.cancels @ second.cancels;
  }

let map_exit_states fn exits =
  {
    returns = List.map (fun (ret : return_exit) -> { ret with state = fn ret.state }) exits.returns;
    yields = List.map (fun (yld : yield_exit) -> { yld with state = fn yld.state }) exits.yields;
    breaks = List.map fn exits.breaks;
    continues = List.map fn exits.continues;
    cancels = List.map (fun (cnl : cancel_exit) -> { cnl with state = fn cnl.state }) exits.cancels;
  }

let merge_return_values (returns : return_exit list) =
  match
    List.filter_map
      (fun ({ state; value; _ } : return_exit) ->
        Option.map (fun term -> (state.condition, term)) value)
      returns
  with
  | [] -> None
  | [ (_, term) ] -> Some term
  | (_, first) :: rest ->
      Some (List.fold_left (fun acc (cond, term) -> Logic.ite cond term acc) first rest)
