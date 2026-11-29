type t = {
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
}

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
  }

let bind store key ty term =
  { store with locals = Locals.add key term store.locals; types = Locals.add key ty store.types }

let bind_self store ty term = { store with self = Some term; self_type = Some ty }
let with_visited store visited = { store with visited }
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
  { store with locals = remove store.locals; aliases = remove store.aliases }

let merge ~condition left right =
  let locals =
    Locals.merge
      (fun _ left_value right_value ->
        match (left_value, right_value) with
        | Some l, Some r when l == r || l = r -> Some l
        | Some l, Some r -> Some (Logic.ite condition l r)
        | Some v, None | None, Some v -> Some v
        | None, None -> None)
      left.locals right.locals
  in
  let types = Locals.union (fun _ left_type _ -> Some left_type) left.types right.types in
  let self =
    match (left.self, right.self) with
    | Some l, Some r when l == r || l = r -> Some l
    | Some l, Some r -> Some (Logic.ite condition l r)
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
  { left with locals; types; self; aliases; changed_in_place; valid_terms }

let havoc_locals (theory : Theory.t) ~is_update_step (store : t) (keys : Locals.local list) =
  let symbols = Theory.symbols theory in
  List.fold_left
    (fun (vc, store) key ->
      match key with
      | Locals.Core_local Self -> (
          match store.self_type with
          | Some ty ->
              let fresh = Logic.Symbol (Symbols.fresh symbols "loop.self" (Encoding.sort_of ty)) in
              let valid =
                Theory.make_validity theory ~includes_invariants:(not is_update_step) ty fresh
              in
              let store = bind_self store ty fresh in
              let store = if not is_update_step then note_valid store ty fresh else store in
              (vc @ Vc.assume valid, store)
          | None -> (vc, store))
      | _ -> (
          match Locals.find_opt key store.types with
          | Some ty ->
              let fresh = Logic.Symbol (Symbols.fresh symbols "loop.local" (Encoding.sort_of ty)) in
              let valid = Theory.make_validity theory ty fresh in
              let store = note_valid (bind store key ty fresh) ty fresh in
              (vc @ Vc.assume valid, store)
          | None -> (vc, store)))
    ([], store) keys

let to_spec_context theory ~source ~substitution ?result ?(holds_when = []) store : Spec.context =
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
    visited = store.visited;
    binders = [];
    holds_when;
  }
