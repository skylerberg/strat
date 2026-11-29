type access_region = Single of Logic.term | Slice of { start : Logic.term; stop : Logic.term }

type callable_knowledge =
  | Lambda_body of {
      body : int;
      captures : (Core.local * Types.ty * Logic.term * bool) list;
      type_ : Types.ty;
    }
  | Named_function of { path : Path.t; instantiation : Types.instantiation; type_ : Types.ty }
  | Callback_parameter of { name : string; contract : Mir.callback }
  | Unknown_callable

type active_lend = {
  part_key : Locals.local;
  part_type : Types.ty;
  loan_id : int option;
  finish : t -> Logic.term -> Vc.block * t;
}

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

and t = {
  locals : Logic.term Locals.t;
  types : Types.ty Locals.t;
  old_locals : Logic.term Locals.t;
  self : Logic.term option;
  old_self : Logic.term option;
  self_type : Types.ty option;
  aliases : (Logic.term * Mir.place) list Locals.t;
  changed_in_place : Mir.local list;
  valid_terms : (Types.ty * Logic.term) list;
  visited : Logic.term option;
  active_lends : active_lend list;
  element_accesses : element_access list;
  callables : callable_knowledge Locals.t;
  costs : cost_state;
  provided_blocks : Mir.provided list list;
}

let empty_costs = { spent = []; conditional_counters = [] }

let empty =
  {
    locals = Locals.empty;
    types = Locals.empty;
    old_locals = Locals.empty;
    self = None;
    old_self = None;
    self_type = None;
    aliases = Locals.empty;
    changed_in_place = [];
    valid_terms = [];
    visited = None;
    active_lends = [];
    element_accesses = [];
    callables = Locals.empty;
    costs = empty_costs;
    provided_blocks = [];
  }

let deduplicate_counters counters =
  List.fold_left
    (fun distinct counter -> if List.mem counter distinct then distinct else distinct @ [ counter ])
    [] counters

let init_costs store sources =
  let counters = deduplicate_counters (List.map fst sources) in
  {
    store with
    costs =
      {
        spent = List.map (fun counter -> (counter, Costs.zero)) counters;
        conditional_counters =
          List.filter (fun counter -> not (List.mem (counter, []) sources)) counters;
      };
  }

let stop_counting store = { store with costs = empty_costs }

let spend store amount_of =
  if store.costs.spent = [] then store
  else
    {
      store with
      costs =
        {
          store.costs with
          spent =
            List.map
              (fun (counter, term) -> (counter, Logic.add term (amount_of counter)))
              store.costs.spent;
        };
    }

let lookup_spent store counter =
  match List.assoc_opt counter store.costs.spent with
  | Some spent -> spent
  | None -> Env.raise_bug "a store is asked for the amount of a counter that it does not count"

let set_spent store spent = { store with costs = { store.costs with spent } }
let is_conditional_counter store counter = List.mem counter store.costs.conditional_counters

let push_provided store provided =
  { store with provided_blocks = provided :: store.provided_blocks }

let bind store key ty term =
  { store with locals = Locals.add key term store.locals; types = Locals.add key ty store.types }

let bind_self store ty term = { store with self = Some term; self_type = Some ty }
let with_visited store visited = { store with visited }
let add_lend store lend = { store with active_lends = lend :: store.active_lends }

let attach_loan store loan_id part_key =
  let active_lends =
    List.map
      (fun lend ->
        if lend.part_key = part_key && lend.loan_id = None then { lend with loan_id = Some loan_id }
        else lend)
      store.active_lends
  in
  { store with active_lends }

let finish_matching store predicate =
  let to_finish, remaining = List.partition predicate store.active_lends in
  let store = { store with active_lends = remaining } in
  List.fold_left
    (fun (vc, store) lend ->
      match Locals.find_opt lend.part_key store.locals with
      | Some final_val ->
          let end_vc, store = lend.finish store final_val in
          (vc @ end_vc, store)
      | None -> (vc, store))
    ([], store) to_finish

let finish_lends_for_loans store loans =
  finish_matching store (fun lend ->
      match lend.loan_id with Some id -> List.mem id loans | None -> false)

let finish_lends_for_locals store keys =
  finish_matching store (fun lend -> List.mem lend.part_key keys)

let finish_all_lends store = finish_matching store (fun _ -> true)

let record_element_access store access =
  { store with element_accesses = access :: store.element_accesses }

let record_callable store key callable =
  { store with callables = Locals.add key callable store.callables }

let find_callable store key = Locals.find_opt key store.callables
let snapshot_old store = { store with old_locals = store.locals; old_self = store.self }

let mark_changed store local =
  if List.mem local store.changed_in_place then store
  else { store with changed_in_place = local :: store.changed_in_place }

let is_changed store local = List.mem local store.changed_in_place

let is_known_valid store ty term =
  let ty = Types.erase_views ty in
  List.exists
    (fun (valid_ty, valid_term) -> valid_term = term && Types.equal valid_ty ty)
    store.valid_terms

let note_valid store ty term =
  let ty = Types.erase_views ty in
  if is_known_valid store ty term then store
  else { store with valid_terms = (ty, term) :: store.valid_terms }

let remove_locals store keys =
  let remove map = List.fold_left (fun map key -> Locals.remove key map) map keys in
  {
    store with
    locals = remove store.locals;
    aliases = remove store.aliases;
    callables = remove store.callables;
  }

let merge ~condition left right =
  let left_renamings = ref [] in
  let right_renamings = ref [] in
  let locals =
    Locals.merge
      (fun _ left_value right_value ->
        match (left_value, right_value) with
        | Some l, Some r when l == r || l = r -> Some l
        | Some l, Some r ->
            let joined = Logic.ite condition l r in
            left_renamings := (l, joined) :: !left_renamings;
            right_renamings := (r, joined) :: !right_renamings;
            Some joined
        | Some v, None | None, Some v -> Some v
        | None, None -> None)
      left.locals right.locals
  in
  let types = Locals.union (fun _ left_type _ -> Some left_type) left.types right.types in
  let self =
    match (left.self, right.self) with
    | Some l, Some r when l == r || l = r -> Some l
    | Some l, Some r ->
        let joined = Logic.ite condition l r in
        left_renamings := (l, joined) :: !left_renamings;
        right_renamings := (r, joined) :: !right_renamings;
        Some joined
    | Some v, None | None, Some v -> Some v
    | None, None -> None
  in
  let aliases =
    let guard_list g entries = List.map (fun (c, place) -> (Logic.( &&& ) g c, place)) entries in
    Locals.merge
      (fun _ left_aliases right_aliases ->
        match (left_aliases, right_aliases) with
        | Some l, Some r when l = r -> Some l
        | Some l, Some r -> Some (guard_list condition l @ guard_list (Logic.not_ condition) r)
        | Some l, None -> Some (guard_list condition l)
        | None, Some r -> Some (guard_list (Logic.not_ condition) r)
        | None, None -> None)
      left.aliases right.aliases
  in
  let changed_in_place =
    List.fold_left
      (fun acc local -> if List.mem local acc then acc else local :: acc)
      left.changed_in_place right.changed_in_place
  in
  let valid_terms = List.filter (fun (ty, term) -> is_known_valid right ty term) left.valid_terms in
  let guard_accesses cond accesses =
    List.map (fun access -> { access with guard = Logic.( &&& ) cond access.guard }) accesses
  in
  let element_accesses =
    guard_accesses condition left.element_accesses
    @ guard_accesses (Logic.not_ condition) right.element_accesses
  in
  let callables =
    Locals.merge
      (fun _ left_callable right_callable ->
        match (left_callable, right_callable) with
        | Some l, Some r when l = r -> Some l
        | Some _, Some _ -> Some Unknown_callable
        | Some _, None | None, Some _ -> Some Unknown_callable
        | None, None -> None)
      left.callables right.callables
  in
  let spent =
    match (left.costs.spent, right.costs.spent) with
    | [], [] -> []
    | base, _ ->
        Costs.join_spent base
          ~paths:
            [
              (condition, !left_renamings, left.costs.spent);
              (Logic.not_ condition, !right_renamings, right.costs.spent);
            ]
          ~name:Fun.id
  in
  {
    left with
    locals;
    types;
    self;
    aliases;
    changed_in_place;
    valid_terms;
    element_accesses;
    callables;
    costs = { left.costs with spent };
  }

let havoc_parts (theory : Theory.t) (store : t) (parts : (Locals.local * string list) list) =
  let env = Theory.env theory in
  let symbols = Theory.symbols theory in
  let grouped =
    List.fold_left
      (fun acc (key, fields) ->
        let existing = Option.value (List.assoc_opt key acc) ~default:[] in
        let updated = if List.mem fields existing then existing else fields :: existing in
        (key, updated) :: List.remove_assoc key acc)
      [] parts
  in
  let havoc_whole key store =
    match key with
    | Locals.Core_local Self -> (
        match store.self_type with
        | Some ty ->
            let fresh = Logic.Symbol (Symbols.fresh symbols "loop.self" (Encoding.sort_of ty)) in
            let valid = Theory.make_validity theory ty fresh in
            let store = note_valid (bind_self store ty fresh) ty fresh in
            (Vc.assume valid, store)
        | None -> ([], store))
    | _ -> (
        match Locals.find_opt key store.types with
        | Some ty ->
            let fresh = Logic.Symbol (Symbols.fresh symbols "loop.local" (Encoding.sort_of ty)) in
            let valid = Theory.make_validity theory ty fresh in
            let store = note_valid (bind store key ty fresh) ty fresh in
            (Vc.assume valid, store)
        | None -> ([], store))
  in
  List.fold_left
    (fun (vc, store) (key, field_paths) ->
      if List.mem [] field_paths then
        let h_vc, store = havoc_whole key store in
        (vc @ h_vc, store)
      else
        let current_opt, root_ty_opt =
          match key with
          | Locals.Core_local Self -> (store.self, store.self_type)
          | _ -> (Locals.find_opt key store.locals, Locals.find_opt key store.types)
        in
        match (current_opt, root_ty_opt) with
        | Some current, Some root_ty -> (
            let extra_assumes = ref [] in
            let rebuilt =
              List.fold_left
                (fun acc_opt fields ->
                  Option.bind acc_opt (fun acc ->
                      Encoding.replace_part env root_ty acc fields (fun field_ty _ ->
                          let fresh =
                            Logic.Symbol
                              (Symbols.fresh symbols "loop.field" (Encoding.sort_of field_ty))
                          in
                          extra_assumes :=
                            Theory.make_validity theory field_ty fresh :: !extra_assumes;
                          fresh)))
                (Some current) field_paths
            in
            match rebuilt with
            | Some updated ->
                let is_self = key = Locals.Core_local Self in
                let outer_valid = Theory.make_validity theory root_ty updated in
                let store =
                  if is_self then bind_self store root_ty updated
                  else bind store key root_ty updated
                in
                let store = note_valid store root_ty updated in
                (vc @ Vc.assume_all (List.rev !extra_assumes) @ Vc.assume outer_valid, store)
            | None ->
                let h_vc, store = havoc_whole key store in
                (vc @ h_vc, store))
        | _ ->
            let h_vc, store = havoc_whole key store in
            (vc @ h_vc, store))
    ([], store) (List.rev grouped)

let to_spec_context theory ~source ~substitution ?result ?final_result ?(holds_when = []) store :
    Spec.context =
  {
    theory;
    source;
    substitution;
    locals = store.locals;
    types = store.types;
    old_locals = store.old_locals;
    self = store.self;
    old_self = store.old_self;
    self_type = store.self_type;
    result;
    final_result;
    visited = store.visited;
    lambdas = [||];
    binders = [];
    holds_when;
    evaluating_requires = [];
  }
