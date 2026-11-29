type spec_state = {
  in_axiom : bool;
  result : Logic.term option;
  final_result : Logic.term option;
  binders : (Logic.symbol * Logic.sort * Logic.term) list;
  holds_when : Types.condition;
  expected_sort : Logic.sort;
  returned : Logic.term option ref;
  hit_todo : bool ref;
  hit_unreachable : bool ref;
}

type context = {
  theory : Theory.t;
  source : Env.source;
  substitution : Types.substitution;
  is_ghost : bool;
  spec : spec_state option;
  derived_default_for : Types.ty option;
  lambdas : Mir.body array;
  callbacks : (Locals.local * string * Mir.callback) list;
  charges : Charges.tracker option;
  termination : Termination.t option;
  infos : Mir.local_info array;
  provided_mut : Mir.place list;
}

type exit = { path : Logic.term list; store : Store.t }
type cancel_exit = { path : Logic.term list; winner : Mir.local; number : int; store : Store.t }

type return_exit = {
  path : Logic.term list;
  facts : Logic.term list;
  store : Store.t;
  value : Logic.term option;
  origin : Core.origin;
}

type yield_exit = {
  path : Logic.term list;
  facts : Logic.term list;
  store : Store.t;
  mode : Language.Mode.t;
  value : Logic.term;
  yielded : Mir.yielded;
  origin : Core.origin;
}

type outcome = {
  fallthrough : (Logic.term list * Store.t) option;
  breaks : exit list;
  continues : exit list;
  returns : return_exit list;
  yields : yield_exit list;
  cancels : cancel_exit list;
}

type block_outcome = {
  value : (Logic.term list * Store.t * Logic.term) option;
  breaks : exit list;
  continues : exit list;
  returns : return_exit list;
  yields : yield_exit list;
  cancels : cancel_exit list;
}

let continue_with store =
  {
    fallthrough = Some ([], store);
    breaks = [];
    continues = [];
    returns = [];
    yields = [];
    cancels = [];
  }

let terminated =
  { fallthrough = None; breaks = []; continues = []; returns = []; yields = []; cancels = [] }

let empty_block_outcome =
  { value = None; breaks = []; continues = []; returns = []; yields = []; cancels = [] }

let prepend_path prefix path = match prefix with [] -> path | _ -> prefix @ path

let prepend_exits prefix (exits : exit list) =
  match prefix with
  | [] -> exits
  | _ -> List.map (fun (exit : exit) -> { exit with path = prefix @ exit.path }) exits

let guard_exits condition (exits : exit list) =
  match condition with
  | Logic.Boolean true -> exits
  | _ -> List.map (fun (exit : exit) -> { exit with path = condition :: exit.path }) exits

let prepend_returns prefix facts (returns : return_exit list) =
  if prefix = [] && facts = [] then returns
  else
    List.map
      (fun (ret : return_exit) ->
        { ret with path = prepend_path prefix ret.path; facts = facts @ ret.facts })
      returns

let guard_returns condition (returns : return_exit list) =
  match condition with
  | Logic.Boolean true -> returns
  | _ -> List.map (fun (ret : return_exit) -> { ret with path = condition :: ret.path }) returns

let scope_returns condition facts (returns : return_exit list) =
  let prefix = match condition with Logic.Boolean true -> [] | cond -> [ cond ] in
  prepend_returns prefix facts returns

let prepend_yields prefix facts (yields : yield_exit list) =
  if prefix = [] && facts = [] then yields
  else
    List.map
      (fun (yield_ : yield_exit) ->
        { yield_ with path = prepend_path prefix yield_.path; facts = facts @ yield_.facts })
      yields

let guard_yields condition (yields : yield_exit list) =
  match condition with
  | Logic.Boolean true -> yields
  | _ ->
      List.map (fun (yield_ : yield_exit) -> { yield_ with path = condition :: yield_.path }) yields

let scope_yields condition facts (yields : yield_exit list) =
  let prefix = match condition with Logic.Boolean true -> [] | cond -> [ cond ] in
  prepend_yields prefix facts yields

let prepend_cancels prefix (cancels : cancel_exit list) =
  match prefix with
  | [] -> cancels
  | _ ->
      List.map (fun (cancel : cancel_exit) -> { cancel with path = prefix @ cancel.path }) cancels

let guard_cancels condition (cancels : cancel_exit list) =
  match condition with
  | Logic.Boolean true -> cancels
  | _ ->
      List.map
        (fun (cancel : cancel_exit) -> { cancel with path = condition :: cancel.path })
        cancels

let sequence_outcome ?(prefix_facts = []) (first : outcome) prefix (second : outcome) : outcome =
  {
    fallthrough =
      Option.map
        (fun (rest_prefix, store) -> (prepend_path prefix rest_prefix, store))
        second.fallthrough;
    breaks = first.breaks @ prepend_exits prefix second.breaks;
    continues = first.continues @ prepend_exits prefix second.continues;
    returns = first.returns @ prepend_returns prefix prefix_facts second.returns;
    yields = first.yields @ prepend_yields prefix prefix_facts second.yields;
    cancels = first.cancels @ prepend_cancels prefix second.cancels;
  }

let sequence_block_outcome ?(prefix_facts = []) (first : block_outcome) prefix
    (second : block_outcome) : block_outcome =
  {
    value =
      Option.map
        (fun (rest_prefix, store, term) -> (prepend_path prefix rest_prefix, store, term))
        second.value;
    breaks = first.breaks @ prepend_exits prefix second.breaks;
    continues = first.continues @ prepend_exits prefix second.continues;
    returns = first.returns @ prepend_returns prefix prefix_facts second.returns;
    yields = first.yields @ prepend_yields prefix prefix_facts second.yields;
    cancels = first.cancels @ prepend_cancels prefix second.cancels;
  }

let rec resolve_aliases (ctx : context) (store : Store.t) (place : Mir.place) :
    (Logic.term * Mir.place) list =
  match place.root with
  | Local local -> (
      match Locals.find_opt (Locals.make_key ctx.infos local) store.aliases with
      | Some bound ->
          List.concat_map
            (fun (bound_on, bound_place) ->
              List.map
                (fun (condition, (resolved : Mir.place)) ->
                  ( Logic.( &&& ) bound_on condition,
                    {
                      resolved with
                      Mir.projections = resolved.Mir.projections @ place.Mir.projections;
                    } ))
                (resolve_aliases ctx store bound_place))
            bound
      | None -> [ (Logic.Boolean true, place) ])
  | Constant _ | Literal _ -> [ (Logic.Boolean true, place) ]

let regions_disjoint (first : Store.access_region) (second : Store.access_region) =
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

let shift_region offset : Store.access_region -> Store.access_region = function
  | Single index -> Single (Logic.add offset index)
  | Slice { start; stop } -> Slice { start = Logic.add offset start; stop = Logic.add offset stop }

let read_innermost_node selection =
  match List.rev selection with
  | innermost :: _ -> innermost
  | [] -> Env.raise_bug "a selection of no range or element"

let list_selected_places (accesses : Store.element_access list) ?innermost_entry selection =
  let list_entries node =
    List.filter (fun (access : Store.element_access) -> access.node = node) accesses
  in
  let rec walk offset guard = function
    | [] -> Env.raise_bug "a selection of no range or element"
    | [ innermost ] ->
        let entries =
          match innermost_entry with Some entry -> [ entry ] | None -> list_entries innermost
        in
        List.filter_map
          (fun (entry : Store.element_access) ->
            Option.map
              (fun guard -> { entry with guard; region = shift_region offset entry.region })
              (combine_guards guard entry.guard))
          entries
    | range :: inner ->
        List.concat_map
          (fun (entry : Store.element_access) ->
            match (combine_guards guard entry.guard, entry.region) with
            | None, _ -> []
            | Some guard, Slice { start; _ } -> walk (Logic.add offset start) guard inner
            | Some _, Single _ -> Env.raise_bug "a selection that selects inside an element")
          (list_entries range)
  in
  walk (Logic.int 0) (Logic.Boolean true) selection

let note_element_access (ctx : context) (store : Store.t) ~(node : Core.id) ~(origin : Core.origin)
    ?(guard = Logic.Boolean true) (region : Store.access_region) : Vc.block * Store.t =
  let env = Theory.env ctx.theory in
  if ctx.is_ghost || not (Env.is_home env ctx.source) then ([], store)
  else
    let pairs = env.lookups.list_must_be_disjoint ctx.source.key in
    let mentions (first, second) = List.mem node first || List.mem node second in
    if not (List.exists mentions pairs) then ([], store)
    else
      let entry : Store.element_access = { node; region; guard; origin } in
      if List.mem entry store.element_accesses then ([], store)
      else
        let existing = store.element_accesses in
        let store = Store.record_element_access store entry in
        let location = Env.locate env ctx.source origin in
        let checks =
          List.concat_map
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
              List.concat_map
                (fun (left : Store.element_access) ->
                  List.concat_map
                    (fun (right : Store.element_access) ->
                      match combine_guards left.guard right.guard with
                      | None -> []
                      | Some both_run ->
                          Vc.assert_check
                            (Vc.make_check location
                               (May_alias
                                  {
                                    first = Env.quote ctx.source left.origin;
                                    second = Env.quote ctx.source right.origin;
                                  })
                               (Logic.( ==> ) both_run (regions_disjoint left.region right.region))))
                    right_places)
                left_places)
            pairs
        in
        (checks, store)

let eval_constant (ty : Types.ty) (constant : Mir.constant) =
  match constant with
  | Unit -> Logic.Apply (Logic.Symbol.Unit, [])
  | Integer number -> Logic.Integer number
  | Boolean truth -> Logic.Boolean truth
  | Float number -> (
      match Encoding.find_float_format ty with
      | Some format -> Operations.make_float_literal format number
      | None -> Env.raise_unsupported Whole_definition Float_literal_without_type)

let find_operand_origin : Mir.operand -> Core.origin option = function
  | Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ } -> Some origin
  | Immediate _ -> None

let read_local (ctx : context) (store : Store.t) (local : Mir.local) =
  match Locals.make_key ctx.infos local with
  | Core_local Self -> (
      match store.self with
      | Some self -> self
      | None ->
          Env.raise_bug "`%s` reads `self` outside a method" (Resolve.Names.show_key ctx.source.key)
      )
  | key -> (
      match Locals.find_opt key store.locals with
      | Some term -> term
      | None -> Env.raise_bug "`%s` reads an unbound local" (Resolve.Names.show_key ctx.source.key))

let rec read_root (ctx : context) (store : Store.t) (root : Mir.root) : Vc.block * Logic.term =
  let env = Theory.env ctx.theory in
  match root with
  | Local local -> ([], read_local ctx store local)
  | Constant { path; substitution = const_sub } ->
      let combined = Types.substitute_substitution ctx.substitution const_sub in
      ([], Theory.evaluate_constant ctx.theory path combined)
  | Literal { value; type_ } ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      let term, assumptions = Sequences.eval_literal ctx.theory value ty in
      (Vc.assume_all assumptions, term)

and read_resolved_place (ctx : context) (store : Store.t) (place : Mir.place) :
    Vc.block * Logic.term =
  let env = Theory.env ctx.theory in
  let from = if Option.is_some ctx.spec then Some ctx.source.definition else None in
  let root_vc, root_term = read_root ctx store place.root in
  let _, vc, term =
    List.fold_left
      (fun (prefix, vc, current) (projection : Mir.projection) ->
        let base = { place with projections = prefix } in
        let base_type = Encoding.compute_place_type ?from env ctx.substitution ctx.infos base in
        let next_prefix = prefix @ [ projection ] in
        let projected = { place with projections = next_prefix } in
        match projection with
        | Field field | Variant_field { field; _ } ->
            if Encoding.find_constructors ?from env base_type = None then
              Env.raise_unsupported Whole_definition (Hidden_field_of base_type);
            let variant =
              match projection with Variant_field { variant; _ } -> Some variant | _ -> None
            in
            let field_type =
              Encoding.compute_place_type ?from env ctx.substitution ctx.infos projected
            in
            let selected = Encoding.select_field ?from env base_type variant field current in
            (next_prefix, vc @ Vc.assume (Encoding.make_in_range field_type selected), selected)
        | Element { index; origin; _ } ->
            let idx_vc, idx_term = read_operand ctx store index in
            let elem_ev =
              Sequences.read_element ctx.theory ~source:ctx.source ~origin ~is_ghost:false base_type
                current idx_term
            in
            (next_prefix, vc @ idx_vc @ Vc.of_evaluated elem_ev, elem_ev.term)
        | Range { start; stop; origin; _ } ->
            let start_vc, start_term = read_operand ctx store start in
            let stop_vc, stop_term_opt =
              match stop with
              | Some op ->
                  let v, t = read_operand ctx store op in
                  (v, Some t)
              | None -> ([], None)
            in
            let range_ev =
              Sequences.read_range ctx.theory ~source:ctx.source ~origin ~is_ghost:false base_type
                current start_term stop_term_opt
            in
            (next_prefix, vc @ start_vc @ stop_vc @ Vc.of_evaluated range_ev, range_ev.term))
      ([], root_vc, root_term) place.projections
  in
  (vc, term)

and read_place (ctx : context) (store : Store.t) (place : Mir.place) : Vc.block * Logic.term =
  if Option.is_some ctx.spec then read_resolved_place ctx store place
  else
    match List.rev (resolve_aliases ctx store place) with
    | [] -> Env.raise_bug "a place with no alias resolution"
    | [ (_, resolved) ] -> read_resolved_place ctx store resolved
    | (_, last) :: earlier ->
        let last_vc, last_term = read_resolved_place ctx store last in
        List.fold_left
          (fun (vc, term) (condition, resolved) ->
            let arm_vc, arm_term = read_resolved_place ctx store resolved in
            (vc @ arm_vc, Logic.ite condition arm_term term))
          (last_vc, last_term) earlier

and write_resolved_staged (ctx : context) (store : Store.t) (place : Mir.place) (value : Logic.term)
    : Calls.write_stage =
  let env = Theory.env ctx.theory in
  let local =
    match place.root with
    | Local local -> local
    | Constant _ | Literal _ -> Env.raise_unsupported Whole_definition Constant_assignment
  in
  let key = Locals.make_key ctx.infos local in
  let root_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_ in
  match place.projections with
  | [] ->
      let store =
        match key with
        | Core_local Self -> Store.bind_self store root_ty value
        | _ -> Store.bind store key root_ty value
      in
      { Calls.setup = []; finalize = (fun s -> ([], s)); store }
  | projections ->
      let rec rebuild prefix current = function
        | [] -> ([], [], [], value, [])
        | (projection : Mir.projection) :: rest -> (
            let base = { place with projections = prefix } in
            let base_type = Encoding.compute_place_type env ctx.substitution ctx.infos base in
            let next_prefix = prefix @ [ projection ] in
            match projection with
            | Field field | Variant_field { field; _ } ->
                let variant =
                  match projection with Variant_field { variant; _ } -> Some variant | _ -> None
                in
                let inner_before = Encoding.select_field env base_type variant field current in
                let inner_setup, inner_inv, inner_commit, inner_after, accesses =
                  rebuild next_prefix inner_before rest
                in
                ( inner_setup,
                  inner_inv,
                  inner_commit,
                  Encoding.replace_field env base_type variant field current inner_after,
                  accesses )
            | Element { node; index; origin; _ } ->
                let idx_vc, idx_term = read_operand ctx store index in
                let read_ev =
                  Sequences.read_element ctx.theory ~source:ctx.source ~origin ~is_ghost:true
                    base_type current idx_term
                in
                let inner_setup, inner_inv, inner_commit, inner_after, inner_accesses =
                  rebuild next_prefix read_ev.term rest
                in
                let write_ev =
                  Sequences.write_element ctx.theory ~source:ctx.source ~origin base_type current
                    idx_term inner_after
                in
                let elem_pot_vc =
                  Potentials.assume_element_potential_change ctx.theory base_type ~before:current
                    ~after:write_ev.term ~replaced:read_ev.term ~written:inner_after
                in
                let access = (node, origin, Store.Single idx_term) in
                ( idx_vc @ Vc.assume_all read_ev.assumptions @ inner_setup
                  @ Vc.assert_all write_ev.bounds_checks
                  @ Vc.assume_all write_ev.update_assumptions
                  @ elem_pot_vc,
                  inner_inv
                  @ Vc.assume_all write_ev.invariant_assumptions
                  @ Vc.assert_all write_ev.invariant_checks,
                  inner_commit @ Vc.assume write_ev.valid_assumption,
                  write_ev.term,
                  access :: inner_accesses )
            | Range { node; start; stop; origin; _ } ->
                let start_vc, start_term = read_operand ctx store start in
                let stop_vc, stop_term_opt =
                  match stop with
                  | Some op ->
                      let v, t = read_operand ctx store op in
                      (v, Some t)
                  | None -> ([], None)
                in
                let read_ev =
                  Sequences.read_range ctx.theory ~source:ctx.source ~origin ~is_ghost:true
                    base_type current start_term stop_term_opt
                in
                let inner_setup, inner_inv, inner_commit, inner_after, inner_accesses =
                  rebuild next_prefix read_ev.term rest
                in
                let write_ev =
                  Sequences.write_range ctx.theory ~source:ctx.source ~origin base_type current
                    start_term stop_term_opt inner_after
                in
                let resolved_stop =
                  match (stop_term_opt, Sequences.model_of ctx.theory base_type current) with
                  | Some t, _ -> t
                  | None, Some (elem, model) -> Sequences.make_length ctx.theory elem model
                  | None, None -> start_term
                in
                let access =
                  (node, origin, Store.Slice { start = start_term; stop = resolved_stop })
                in
                ( start_vc @ stop_vc @ Vc.assume_all read_ev.assumptions @ inner_setup
                  @ Vc.assert_all write_ev.checks
                  @ Vc.assume_all write_ev.assumptions,
                  inner_inv,
                  inner_commit,
                  write_ev.term,
                  access :: inner_accesses ))
      in
      let root_vc, current = read_root ctx store place.root in
      let setup_vc, inv_vc, commit_vc, updated, accesses = rebuild [] current projections in
      let alias_vc, store =
        List.fold_left
          (fun (vc, s) (node, origin, region) ->
            let a_vc, s = note_element_access ctx s ~node ~origin region in
            (vc @ a_vc, s))
          ([], store) accesses
      in
      let store = Store.mark_changed store local in
      let store =
        match key with
        | Core_local Self -> Store.bind_self store root_ty updated
        | _ -> Store.bind store key root_ty updated
      in
      let finalize end_store =
        let end_store =
          match projections with
          | Element _ :: _ -> Store.note_valid end_store root_ty updated
          | _ -> end_store
        in
        (inv_vc @ commit_vc, end_store)
      in
      { Calls.setup = root_vc @ setup_vc @ alias_vc; finalize; store }

and write_place_staged (ctx : context) (store : Store.t) (place : Mir.place) (value : Logic.term) :
    Calls.write_stage =
  let env = Theory.env ctx.theory in
  let alternatives = resolve_aliases ctx store place in
  let setup_vc, finalize_all, after_store =
    match alternatives with
    | [ (_, resolved) ] ->
        let stage = write_resolved_staged ctx store resolved value in
        (stage.setup, stage.finalize, stage.store)
    | alternatives ->
        let setup_vc, finalizers, after_store =
          List.fold_left
            (fun (vc, fins, store) (condition, resolved) ->
              let stage = write_resolved_staged ctx store resolved value in
              (vc @ stage.setup, stage.finalize :: fins, Store.merge ~condition stage.store store))
            ([], [], store) alternatives
        in
        let finalize end_store =
          List.fold_left
            (fun (vc, s) fin ->
              let f_vc, next_s = fin s in
              (vc @ f_vc, next_s))
            ([], end_store) (List.rev finalizers)
        in
        (setup_vc, finalize, after_store)
  in
  let after_store =
    match ctx.charges with
    | Some tracker when not ctx.is_ghost ->
        Charges.spend_enclosing_change tracker ~before:store ~after:after_store alternatives
          ~place_type:(fun _ p -> Encoding.compute_place_type env ctx.substitution ctx.infos p)
          ~read:(fun s p -> snd (read_place ctx s p))
    | _ -> after_store
  in
  { Calls.setup = setup_vc; finalize = finalize_all; store = after_store }

and write_place (ctx : context) (store : Store.t) (place : Mir.place) (value : Logic.term) :
    Vc.block * Store.t =
  let stage = write_place_staged ctx store place value in
  let fin_vc, store = stage.finalize stage.store in
  (stage.setup @ fin_vc, store)

and read_operand (ctx : context) (store : Store.t) (operand : Mir.operand) : Vc.block * Logic.term =
  let env = Theory.env ctx.theory in
  match operand with
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> read_place ctx store place
  | Immediate { value; type_ } ->
      ([], eval_constant (Encoding.substitute_type env ctx.substitution type_) value)

let write_yielded theory ~source ~substitution ~infos (store : Store.t) (yielded : Mir.yielded)
    (final_val : Logic.term) : Vc.block * Store.t =
  let env = Theory.env theory in
  let ctx : context =
    {
      theory;
      source;
      substitution;
      is_ghost = true;
      spec = None;
      derived_default_for = None;
      lambdas = [||];
      callbacks = [];
      charges = None;
      termination = None;
      infos;
      provided_mut = [];
    }
  in
  let rec write store value = function
    | Mir.Part (Borrow { place; _ } | Use { place; _ } | Take { place; _ }) ->
        write_place ctx store place value
    | Part (Immediate _) -> ([], store)
    | Built { variant; fields; type_ } ->
        let ty = Encoding.substitute_type env substitution type_ in
        List.fold_left
          (fun (vc, acc_store) (name, sub) ->
            let field_val = Encoding.select_field env ty variant name value in
            let w_vc, next_store = write acc_store field_val sub in
            (vc @ w_vc, next_store))
          ([], store) fields
  in
  write store final_val yielded

let make_passed_place (ctx : context) (place : Mir.place) : Calls.passed_place =
  {
    read = (fun store -> snd (read_place ctx store place));
    write = (fun store term -> write_place_staged ctx store place term);
  }

let record_place_accesses (ctx : context) (store : Store.t) (place : Mir.place) : Vc.block * Store.t
    =
  let env = Theory.env ctx.theory in
  if ctx.is_ghost || not (Env.is_home env ctx.source) then ([], store)
  else
    let pairs = env.lookups.list_must_be_disjoint ctx.source.key in
    if pairs = [] then ([], store)
    else
      let walk_resolved (vc, store) (guard, (resolved : Mir.place)) =
        let _, root_term = read_root ctx store resolved.root in
        let _, _, vc, store =
          List.fold_left
            (fun (prefix, term, vc, store) (projection : Mir.projection) ->
              let base = { resolved with projections = prefix } in
              let base_type = Encoding.compute_place_type env ctx.substitution ctx.infos base in
              let next_prefix = prefix @ [ projection ] in
              match projection with
              | Field field ->
                  (next_prefix, Encoding.select_field env base_type None field term, vc, store)
              | Variant_field { variant; field } ->
                  ( next_prefix,
                    Encoding.select_field env base_type (Some variant) field term,
                    vc,
                    store )
              | Element { node; index; origin; _ } ->
                  let _, idx_term = read_operand ctx store index in
                  let ev =
                    Sequences.read_element ctx.theory ~source:ctx.source ~origin ~is_ghost:true
                      base_type term idx_term
                  in
                  let a_vc, store =
                    note_element_access ctx store ~node ~origin ~guard (Store.Single idx_term)
                  in
                  (next_prefix, ev.term, vc @ a_vc, store)
              | Range { node; start; stop; origin; _ } ->
                  let _, start_term = read_operand ctx store start in
                  let stop_term_opt = Option.map (fun op -> snd (read_operand ctx store op)) stop in
                  let ev =
                    Sequences.read_range ctx.theory ~source:ctx.source ~origin ~is_ghost:true
                      base_type term start_term stop_term_opt
                  in
                  let resolved_stop =
                    match (stop_term_opt, Sequences.model_of ctx.theory base_type term) with
                    | Some t, _ -> t
                    | None, Some (elem, model) -> Sequences.make_length ctx.theory elem model
                    | None, None -> start_term
                  in
                  let a_vc, store =
                    note_element_access ctx store ~node ~origin ~guard
                      (Store.Slice { start = start_term; stop = resolved_stop })
                  in
                  (next_prefix, ev.term, vc @ a_vc, store))
            ([], root_term, vc, store) resolved.projections
        in
        (vc, store)
      in
      List.fold_left walk_resolved ([], store) (resolve_aliases ctx store place)

let record_operand_accesses (ctx : context) (store : Store.t) (operand : Mir.operand) :
    Vc.block * Store.t =
  match operand with
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } ->
      record_place_accesses ctx store place
  | Immediate _ -> ([], store)

let lower_rvalue (ctx : context) (store : Store.t) (value : Mir.rvalue) ~origin ~result_type :
    Vc.block * Store.t * Logic.term =
  let env = Theory.env ctx.theory in
  let location = Env.locate env ctx.source origin in
  let is_spec = Option.is_some ctx.spec in
  let read_operands operands =
    List.fold_left
      (fun (vc, acc) op ->
        let v, t = read_operand ctx store op in
        (vc @ v, acc @ [ t ]))
      ([], []) operands
  in
  match (value, ctx.spec) with
  | Compare { comparison; left; right }, _ ->
      let left_ty = Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type left) in
      let l_vc, l_term = read_operand ctx store left in
      let r_vc, r_term = read_operand ctx store right in
      (l_vc @ r_vc, store, Operations.compare_terms left_ty comparison l_term r_term)
  | Not inner, _ ->
      let vc, term = read_operand ctx store inner in
      (vc, store, Logic.not_ term)
  | Is_variant { place; variant }, _ ->
      let ty = Encoding.compute_place_type env ctx.substitution ctx.infos place in
      if Encoding.find_constructors env ty = None then
        Env.raise_unsupported location (Hidden_variant_of ty);
      let vc, term = read_place ctx store place in
      (vc, store, Logic.Is (Encoding.make_constructor_symbol ty (Some variant), term))
  | Value_parameter parameter, _ ->
      let symbol = Logic.Symbol.Generic_value { owner = parameter.owner; name = parameter.name } in
      ([], store, Logic.Symbol symbol)
  | Convert { conversion = Widen | To_integer | To_view; value; _ }, _ ->
      let vc, term = read_operand ctx store value in
      (vc, store, term)
  | Convert { conversion = From_integer; value; _ }, _ ->
      let inner_vc, inner_term = read_operand ctx store value in
      let converted =
        Operations.convert_from_integer ~is_spec ctx.theory ~source:ctx.source ~origin result_type
          inner_term
      in
      (inner_vc @ Vc.of_evaluated converted, store, converted.term)
  | Operation { operation; operands; type_arguments }, _ ->
      let types =
        let substituted =
          List.filter_map
            (function
              | Types.Type ty -> Some (Encoding.substitute_type env ctx.substitution ty) | _ -> None)
            type_arguments
        in
        match substituted with [] -> [ result_type ] | types -> types
      in
      let op_vc, op_terms = read_operands operands in
      let res =
        Operations.eval_primitive ~is_spec ctx.theory ~source:ctx.source ~origin operation types
          op_terms ~arguments:(List.map find_operand_origin operands) ~fallback:(fun () ->
            let prefix = if is_spec then "spec_op" else "result" in
            Logic.Symbol
              (Symbols.fresh (Theory.symbols ctx.theory) prefix (Encoding.sort_of result_type)))
      in
      (op_vc @ Vc.of_evaluated res, store, res.term)
  | Construct { variant; fields; type_ }, _ ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      if Types.equal ty Types.unit then ([], store, Logic.Apply (Logic.Symbol.Unit, []))
      else
        let fields_vc, field_terms =
          List.fold_left
            (fun (vc, acc) (name, op) ->
              let v, t = read_operand ctx store op in
              (vc @ v, acc @ [ (name, t) ]))
            ([], []) fields
        in
        let built =
          match Encoding.find_constructors env ty with
          | Some shape ->
              let shaped = Option.value (List.assoc_opt variant shape) ~default:[] in
              let args =
                List.map
                  (fun (name, _) ->
                    match List.assoc_opt name field_terms with
                    | Some term -> term
                    | None ->
                        Env.raise_bug "a construction of %s without its field %s" (Types.show ty)
                          name)
                  shaped
              in
              Logic.Apply (Encoding.make_constructor_symbol ty variant, args)
          | None ->
              Logic.Symbol (Symbols.fresh (Theory.symbols ctx.theory) "built" (Encoding.sort_of ty))
        in
        if is_spec then (fields_vc, store, built)
        else
          let valid_vc, store =
            if not (Theory.has_invariants ctx.theory ty) then ([], store)
            else
              let goal, assumes =
                Theory.make_validity_with_assumptions ctx.theory ~includes_ranges:false ~deep:false
                  ty built
              in
              match goal with
              | Logic.Boolean true -> (Vc.assume_all assumes, Store.note_valid store ty built)
              | goal ->
                  let obligation : Catalog.Prover.obligation =
                    match ctx.derived_default_for with
                    | Some derived_ty
                      when Types.equal (Types.erase_views derived_ty) (Types.erase_views ty) ->
                        Derived_default_invariant
                    | _ -> Invariant_may_fail { type_ = ty; moment = Built_here }
                  in
                  ( Vc.assume_all assumes
                    @ Vc.assert_check (Vc.make_check location obligation goal)
                    @ Vc.assume (Theory.make_validity ctx.theory ty built),
                    Store.note_valid store ty built )
          in
          let store =
            match ctx.charges with
            | Some tracker when not ctx.is_ghost ->
                let store = Charges.spend_construction tracker store ty variant in
                Charges.spend_declared_potential tracker store ty built
            | _ -> store
          in
          (fields_vc @ valid_vc, store, built)
  | Array elements, _ ->
      let elem_vc, elem_terms = read_operands elements in
      let term, assumes = Sequences.build_array ctx.theory result_type elem_terms in
      (elem_vc @ Vc.assume_all assumes, store, term)
  | Function_value { path; instantiation; _ }, _ ->
      let type_arguments =
        List.map
          (function
            | Types.Type ty -> Types.Type (Encoding.substitute_type env ctx.substitution ty)
            | other -> other)
          instantiation.type_arguments
      in
      let fn_val_sym = Logic.Symbol.Function_value { callee = path; type_arguments } in
      Symbols.declare (Theory.symbols ctx.theory)
        (Logic.Constant (fn_val_sym, Encoding.sort_of result_type));
      let fn_val = Logic.Symbol fn_val_sym in
      let bridge =
        if not is_spec then []
        else
          match (Contracts.find_function_contract env path, result_type) with
          | Some contract, Types.Function { inputs; output; _ } when contract.is_logic_function ->
              let fn_sym = Logic.Symbol.Function { callee = path; type_arguments } in
              let can_call_sym = Logic.Symbol.Can_call { callee = path; type_arguments } in
              let in_sorts = List.map (fun (_, ty) -> Encoding.sort_of ty) inputs in
              let out_sort = Encoding.sort_of output in
              Symbols.declare (Theory.symbols ctx.theory)
                (Logic.Function (fn_sym, in_sorts, out_sort));
              Symbols.declare (Theory.symbols ctx.theory)
                (Logic.Function (can_call_sym, in_sorts, Logic.Bool));
              let binders =
                List.mapi
                  (fun index (_, ty) ->
                    (Symbols.make_variable "fn_arg" ~numbers:[ index ], Encoding.sort_of ty))
                  inputs
              in
              let arg_terms = List.map (fun (sym, _) -> Logic.Symbol sym) binders in
              let applied =
                Logic.Apply (Logic.Symbol.Apply (in_sorts @ [ out_sort ]), fn_val :: arg_terms)
              in
              Vc.assume
                (Logic.forall ~trigger:[ applied ]
                   (binders, Logic.equal applied (Logic.Apply (fn_sym, arg_terms))))
          | _ -> []
      in
      (bridge, store, fn_val)
  | (Operand operand | Copy operand), Some _ ->
      let vc, term = read_operand ctx store operand in
      (vc, store, term)
  | Operand operand, None ->
      let vc, term = read_operand ctx store operand in
      let alias_vc, store = record_operand_accesses ctx store operand in
      (vc @ alias_vc, store, term)
  | Copy copied_operand, None ->
      let vc, term = read_operand ctx store copied_operand in
      let alias_vc, store = record_operand_accesses ctx store copied_operand in
      let cost_vc, store =
        match ctx.charges with
        | Some tracker when not ctx.is_ghost ->
            let declared =
              Encoding.substitute_declared_type env ctx.substitution
                (Mir.extract_operand_type copied_operand)
            in
            let literal =
              match copied_operand with
              | Borrow { place = { root = Literal { value; _ }; projections = [] }; _ } ->
                  Some value
              | _ -> None
            in
            Charges.spend_copy ?literal tracker store ~declared term
        | _ -> ([], store)
      in
      (vc @ alias_vc @ cost_vc, store, term)
  | Specification Result, Some spec -> (
      match spec.result with
      | Some result -> ([], store, result)
      | None ->
          Env.raise_bug "`%s` reads `result` outside an `ensures`"
            (Resolve.Names.show_key ctx.source.key))
  | Specification (Entry local), Some _ -> (
      match Locals.make_key ctx.infos local with
      | Core_local Self -> (
          match store.old_self with
          | Some self -> ([], store, self)
          | None ->
              Env.raise_bug "`%s` reads `old(self)` outside a method"
                (Resolve.Names.show_key ctx.source.key))
      | key -> (
          match Locals.find_opt key store.old_locals with
          | Some term -> ([], store, term)
          | None ->
              Env.raise_bug "`%s` reads the entry value of an unbound local"
                (Resolve.Names.show_key ctx.source.key)))
  | Specification (Identical (first, second)), Some _ ->
      let vc_l, l = read_operand ctx store first and vc_r, r = read_operand ctx store second in
      let first_ty =
        Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type first)
      in
      let ext_vc =
        match Encoding.find_sequence_type_element first_ty with
        | Some element -> Vc.assume (Theory.make_sequence_extensionality ctx.theory element l r)
        | None -> []
      in
      (ext_vc @ vc_l @ vc_r, store, Logic.equal l r)
  | Specification (Applied { function_; arguments; unconverted }), Some spec -> (
      let arg_vcs, values = read_operands arguments in
      match (function_, values, unconverted) with
      | Log, [ arg ], [ unconverted_ty ] ->
          let ty = Encoding.substitute_type env ctx.substitution unconverted_ty in
          let log = Theory.make_log ctx.theory arg in
          let extra =
            match Encoding.find_bounds ty with
            | Some (_, high) ->
                Vc.assume
                  Logic.(less_equal arg (Integer high) ==> less_equal log (int (Z.numbits high)))
            | None -> []
          in
          (arg_vcs @ extra, store, log)
      | Power, [ base; exponent ], _ -> (arg_vcs, store, Theory.make_power ctx.theory base exponent)
      | Callback_cost metric, [ fn_term ], _ ->
          let fn_ty =
            Encoding.substitute_type env ctx.substitution
              (Mir.extract_operand_type (List.hd arguments))
          in
          let bound = List.map (fun (sym, _, _) -> sym) spec.binders in
          (arg_vcs, store, Method_costs.make_callback_cost ctx.theory ~bound metric fn_ty fn_term)
      | Callback_ensures, _ :: _, _ ->
          let sorts =
            List.map
              (fun operand ->
                Encoding.sort_of
                  (Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type operand)))
              arguments
          in
          (arg_vcs, store, Logic.Apply (Logic.Symbol.Callback_ensures sorts, values))
      | _ -> Env.raise_unsupported location Specification_function)
  | Specification Visited, Some _ -> (
      match store.visited with
      | Some visited -> ([], store, visited)
      | None ->
          Env.raise_bug "`%s` reads `visited` outside a `for` loop"
            (Resolve.Names.show_key ctx.source.key))
  | Specification (Map entries), Some _ ->
      let entries_vc, evaluated_entries =
        List.fold_left
          (fun (vc, acc) (key, value) ->
            let vk, k = read_operand ctx store key and vv, v = read_operand ctx store value in
            let key_origin = Option.value (find_operand_origin key) ~default:origin in
            (vc @ vk @ vv, acc @ [ (k, v, key_origin) ]))
          ([], []) entries
      in
      let map_ev =
        Sequences.eval_map ctx.theory ~source:ctx.source ~origin result_type evaluated_entries
      in
      (entries_vc @ Vc.of_evaluated map_ev, store, map_ev.term)
  | Specification Final_result, Some spec -> (
      match spec.final_result with
      | Some final -> ([], store, final)
      | None ->
          Env.raise_bug "`%s` reads `final(result)` outside a lending `ensures`"
            (Resolve.Names.show_key ctx.source.key))
  | Specification (Method_cost { metric; method_ }), Some _ ->
      let callee =
        Callee.resolve env ctx.substitution method_ ~lends:None ~uses:Types.no_capabilities
      in
      ([], store, Method_costs.compute_method_cost ctx.theory metric callee)
  | Lambda _, _ -> Env.raise_unsupported location Unreadable_function_value
  | Specification _, _ -> Env.raise_unsupported location Specification_function

let extract_field_prefix (projections : Mir.projection list) : string list =
  let rec walk acc = function
    | Mir.Field name :: rest -> walk (name :: acc) rest
    | _ -> List.rev acc
  in
  walk [] projections

let is_prefix_of prefix full =
  let rec check p f =
    match (p, f) with
    | [], _ -> true
    | x :: ps, y :: fs -> x = y && check ps fs
    | _ :: _, [] -> false
  in
  check prefix full

let collapse_modified_parts (parts : (Locals.local * string list) list) :
    (Locals.local * string list) list =
  let grouped =
    List.fold_left
      (fun acc (key, fields) ->
        let existing = Option.value (List.assoc_opt key acc) ~default:[] in
        let updated = if List.mem fields existing then existing else fields :: existing in
        (key, updated) :: List.remove_assoc key acc)
      [] parts
  in
  List.concat_map
    (fun (key, paths) ->
      let minimal =
        List.filter
          (fun p -> not (List.exists (fun other -> other <> p && is_prefix_of other p) paths))
          paths
      in
      List.map (fun fields -> (key, fields)) minimal)
    (List.rev grouped)

let collect_modified_parts (ctx : context) (store : Store.t) (blocks : Mir.block list) :
    (Locals.local * string list) list =
  let env = Theory.env ctx.theory in
  let parts = ref [] in
  let add_part key fields =
    if not (List.mem (key, fields) !parts) then parts := (key, fields) :: !parts
  in
  let add_local_with_fields local fields =
    add_part (Locals.make_key ctx.infos local) fields;
    List.iter
      (fun (_, (resolved : Mir.place)) ->
        match resolved.root with
        | Local root ->
            let resolved_fields = extract_field_prefix resolved.projections in
            let combined =
              if List.for_all (function Mir.Field _ -> true | _ -> false) resolved.projections
              then resolved_fields @ fields
              else resolved_fields
            in
            add_part (Locals.make_key ctx.infos root) combined
        | Constant _ | Literal _ -> ())
      (resolve_aliases ctx store { root = Local local; projections = [] })
  in
  let add_place_with_suffix (place : Mir.place) suffix =
    match place.root with
    | Local local ->
        let prefix = extract_field_prefix place.projections in
        let combined =
          if List.for_all (function Mir.Field _ -> true | _ -> false) place.projections then
            prefix @ suffix
          else prefix
        in
        add_local_with_fields local combined
    | Constant _ | Literal _ -> ()
  in
  let add_place (place : Mir.place) = add_place_with_suffix place [] in
  let add_call_mut_args (call : Mir.call) =
    let callee =
      Callee.resolve env ctx.substitution call.callee.target ~lends:None ~uses:call.callee.uses
    in
    let list_modified =
      match callee.target with
      | Callee.Definition def -> Contracts.list_modified_parts env def.path
      | _ -> fun _ -> None
    in
    List.iteri
      (fun position (arg : Mir.argument) ->
        if arg.mode = Language.Mode.Mut then
          match arg.value with
          | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> (
              match list_modified position with
              | Some modified_list ->
                  List.iter
                    (fun (part : Types.modified) -> add_place_with_suffix place part.field_path)
                    modified_list
              | None -> add_place place)
          | Immediate _ -> ())
      call.arguments
  in
  let rec scan_block (block : Mir.block) = List.iter scan_statement block.statements
  and scan_statement (statement : Mir.statement) =
    (match statement.kind with
    | Basic (Assign { target; _ }) -> add_place target
    | Basic (Call { destination; call }) ->
        Option.iter add_place destination;
        add_call_mut_args call
    | Basic (Lend { part; call }) ->
        add_local_with_fields part [];
        add_call_mut_args call
    | Choose { target; _ } -> add_place target
    | While { failed; _ } -> List.iter scan_statement failed
    | For { iteration; part; _ } -> (
        add_local_with_fields part [];
        match iteration with Pull { cursor; _ } -> add_place cursor | Range _ -> ())
    | Provide { target; provided; _ } ->
        add_place target;
        List.iter
          (fun (p : Mir.provided) ->
            if p.mode = Language.Mode.Mut then
              match p.value with
              | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> add_place place
              | Immediate _ -> ())
          provided
    | Jump (Cancel { winner; returned; _ }) ->
        add_local_with_fields winner [];
        Option.iter (fun (_, local) -> add_local_with_fields local []) returned
    | Basic _ | Fork _ | Resume _ | Assert_by_bit_vector _ | Yield _ | Jump _ -> ());
    List.iter scan_block (Mir.list_nested_blocks statement)
  in
  List.iter scan_block blocks;
  collapse_modified_parts (List.rev !parts)

let merge_exit_stores (exits : (Logic.term * Store.t) list) : Store.t option =
  match exits with
  | [] -> None
  | [ (_, store) ] -> Some store
  | (first_cond, first_store) :: rest ->
      let merged =
        List.fold_left
          (fun acc (cond, store) -> Store.merge ~condition:cond store acc)
          first_store rest
      in
      let _ = first_cond in
      Some merged

let build_changed_parts (ctx : context) (store : Store.t)
    (parts : (Locals.local * string list) list) : Loop_costs.changed_part list =
  let env = Theory.env ctx.theory in
  List.filter_map
    (fun (key, fields) ->
      match key with
      | Locals.Core_local Self ->
          Option.map
            (fun declared_root_type ->
              ({
                 Loop_costs.root_key = key;
                 declared_root_type;
                 root_description = Self_value;
                 fields;
               }
                : Loop_costs.changed_part))
            store.self_type
      | _ -> (
          let local_info_opt =
            let len = Array.length ctx.infos in
            let rec find idx =
              if idx >= len then None
              else if Locals.make_key ctx.infos idx = key then Some ctx.infos.(idx)
              else find (idx + 1)
            in
            find 0
          in
          match (local_info_opt, Locals.find_opt key store.types) with
          | Some info, _ ->
              let declared_root_type =
                Encoding.substitute_declared_type env ctx.substitution info.type_
              in
              let root_description : Catalog.Prover.value =
                match info.kind with
                | Source { local; _ } -> (
                    match Mir.find_local_name local with
                    | Some name -> Named name
                    | None -> Temporary)
                | Temporary | Lent _ -> Temporary
              in
              Some { Loop_costs.root_key = key; declared_root_type; root_description; fields }
          | None, Some ty ->
              Some
                {
                  Loop_costs.root_key = key;
                  declared_root_type = ty;
                  root_description = Temporary;
                  fields;
                }
          | None, None -> None))
    parts

let collect_preserved_invariants (ctx : context) (entry_store : Store.t)
    (parts : (Locals.local * string list) list) =
  let keys = List.sort_uniq compare (List.map fst parts) in
  List.filter_map
    (fun key ->
      match key with
      | Locals.Core_local Self -> (
          match (entry_store.self, entry_store.self_type) with
          | Some term, Some ty when Theory.has_invariants ctx.theory ty ->
              let valid_on_entry =
                if Store.is_known_valid entry_store ty term then Logic.Boolean true
                else Theory.make_validity ctx.theory ~includes_ranges:false ~deep:true ty term
              in
              Some (key, ty, Catalog.Prover.Self_value, valid_on_entry)
          | _ -> None)
      | _ -> (
          match (Locals.find_opt key entry_store.locals, Locals.find_opt key entry_store.types) with
          | Some term, Some ty when Theory.has_invariants ctx.theory ty ->
              let description : Catalog.Prover.value =
                match key with
                | Locals.Core_local local -> (
                    match Mir.find_local_name local with
                    | Some name -> Named name
                    | None -> Temporary)
                | _ -> Temporary
              in
              let valid_on_entry =
                if Store.is_known_valid entry_store ty term then Logic.Boolean true
                else Theory.make_validity ctx.theory ~includes_ranges:false ~deep:true ty term
              in
              Some (key, ty, description, valid_on_entry)
          | _ -> None))
    keys

let assert_preserved_invariants (ctx : context) location (next_store : Store.t) preserved : Vc.block
    =
  List.concat_map
    (fun (key, ty, description, valid_on_entry) ->
      let term_opt =
        match key with
        | Locals.Core_local Self -> next_store.self
        | _ -> Locals.find_opt key next_store.locals
      in
      match term_opt with
      | Some term when not (Store.is_known_valid next_store ty term) -> (
          let goal, assumes =
            Theory.make_validity_with_assumptions ctx.theory ~includes_ranges:false ~deep:true ty
              term
          in
          match goal with
          | Logic.Boolean true -> []
          | goal ->
              Vc.assume_all assumes
              @ Vc.assert_check
                  (Vc.make_check location
                     (Preserved_invariant { type_ = ty; value = description })
                     (Logic.( ==> ) valid_on_entry goal)))
      | _ -> [])
    preserved
