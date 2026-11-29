type spec_state = {
  in_axiom : bool;
  result : Logic.term option;
  final_result : Logic.term option;
  binders : (Logic.symbol * Logic.sort * Logic.term) list;
  holds_when : Types.condition;
  evaluating_requires : Path.t list;
  limiting : Logic.symbol list;
  expected_sort : Logic.sort;
}

type exit_handlers = {
  on_return : Vc.builder -> Logic.term list -> Store.t -> Logic.term option -> Core.origin -> unit;
  on_yield :
    Vc.builder -> Store.t -> Language.Mode.t -> Logic.term -> Mir.yielded -> Core.origin -> unit;
  on_continue : Vc.builder -> Logic.term list -> Store.t -> unit;
}

type context = {
  runner : Spec.runner;
  lambda_costs : Charges.lambda_costs;
  source : Env.source;
  substitution : Types.substitution;
  is_ghost : bool;
  spec : spec_state option;
  lambdas : Mir.body array;
  charges : Charges.tracker option;
  termination : Termination.t option;
  infos : Mir.local_info array;
  provided_mut : Mir.place list;
  bound_vars : Logic.symbol list;
  path : Logic.term list;
  exits : exit_handlers;
}

type exit = { path : Logic.term list; store : Store.t }
type cancel_exit = { path : Logic.term list; winner : Mir.local; number : int; store : Store.t }
type outcome = { fallthrough : Store.t option; breaks : exit list; cancels : cancel_exit list }

type block_outcome = {
  value : (Store.t * Logic.term) option;
  breaks : exit list;
  cancels : cancel_exit list;
}

type pending_write = {
  inv_vc : Vc.block;
  commit_vc : Vc.block;
  valid_roots : (Types.ty * Logic.term) list;
}

let no_exits =
  {
    on_return = (fun _ _ _ _ _ -> ());
    on_yield = (fun _ _ _ _ _ _ -> ());
    on_continue = (fun _ _ _ -> ());
  }

let make_context ?lambda_costs ?(is_ghost = false) ?spec ?(lambdas = [||]) ?charges ?termination
    ?(exits = no_exits) runner ~source ~substitution ~infos =
  {
    runner;
    lambda_costs = Option.value lambda_costs ~default:(Charges.create_lambda_costs ());
    source;
    substitution;
    is_ghost;
    spec;
    lambdas;
    charges;
    termination;
    infos;
    provided_mut = [];
    bound_vars = [];
    path = [];
    exits;
  }

let empty_pending_write = { inv_vc = []; commit_vc = []; valid_roots = [] }

let combine_pending_writes writes =
  {
    inv_vc = List.concat_map (fun w -> w.inv_vc) writes;
    commit_vc = List.concat_map (fun w -> w.commit_vc) writes;
    valid_roots = List.concat_map (fun w -> w.valid_roots) writes;
  }

let finalize_write vc store pending =
  Vc.emit_block vc pending.inv_vc;
  Vc.emit_block vc pending.commit_vc;
  List.fold_left (fun s (ty, term) -> Store.note_valid s ty term) store pending.valid_roots

let continue_with store = { fallthrough = Some store; breaks = []; cancels = [] }
let terminated = { fallthrough = None; breaks = []; cancels = [] }
let empty_block_outcome = { value = None; breaks = []; cancels = [] }

let guard_exits cond =
  if cond = Logic.Boolean true then Fun.id
  else List.map (fun (e : exit) -> { e with path = cond :: e.path })

let guard_cancels cond =
  if cond = Logic.Boolean true then Fun.id
  else List.map (fun (e : cancel_exit) -> { e with path = cond :: e.path })

let merge_exit_stores = function
  | [] -> None
  | [ (_, store) ] -> Some store
  | (_, first) :: rest ->
      Some (List.fold_left (fun acc (cond, s) -> Store.merge ~condition:cond s acc) first rest)

let rec resolve_aliases (ctx : context) (store : Store.t) (place : Mir.place) =
  match place.root with
  | Local local -> (
      match Locals.find_opt (Locals.make_key ctx.infos local) store.aliases with
      | Some bound ->
          List.concat_map
            (fun (bound_on, bound_place) ->
              List.map
                (fun (cond, (resolved : Mir.place)) ->
                  ( Logic.( &&& ) bound_on cond,
                    { resolved with projections = resolved.projections @ place.projections } ))
                (resolve_aliases ctx store bound_place))
            bound
      | None -> [ (Logic.Boolean true, place) ])
  | Constant _ | Literal _ -> [ (Logic.Boolean true, place) ]

let find_operand_origin : Mir.operand -> Core.origin option = function
  | Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ } -> Some origin
  | Immediate _ -> None

let note_element_access vc (ctx : context) (store : Store.t) ~node ~origin
    ?(guard = Logic.Boolean true) region =
  let access_vc, store =
    Disjointness.note_access ctx.runner.env ~source:ctx.source ~is_ghost:ctx.is_ghost store ~node
      ~origin ~guard region
  in
  Vc.emit_block vc access_vc;
  store

let should_track_accesses (ctx : context) =
  (not ctx.is_ghost) && Option.is_none ctx.spec
  && Env.is_home ctx.runner.env ctx.source
  && ctx.runner.env.lookups.list_must_be_disjoint ctx.source.key <> []

let resolve_range_stop env base_type current start_term = function
  | Some t -> t
  | None -> (
      match Sequences.model_of env base_type current with
      | Some (elem, model) -> Sequences.make_length elem model
      | None -> start_term)

let rec read_root vc (ctx : context) (store : Store.t) = function
  | Mir.Local local -> (
      match Locals.find_opt (Locals.make_key ctx.infos local) store.locals with
      | Some term -> (store, term)
      | None ->
          let kind =
            match ctx.infos.(local).kind with
            | Source { local = Self; _ } -> "self"
            | Source { local = src; _ } -> Option.value (Mir.find_local_name src) ~default:"unnamed"
            | Temporary -> Printf.sprintf "temporary#%d" local
            | Lent _ -> Printf.sprintf "lent#%d" local
          in
          Env.raise_bug "`%s` reads an unbound local `%s`"
            (Resolve.Names.show_key ctx.source.key)
            kind)
  | Constant { path; substitution = const_sub } ->
      let combined = Types.substitute_substitution ctx.substitution const_sub in
      let term, assumes, notes =
        Arithmetic_theory.constant_term ctx.runner.env ctx.runner.symbols path combined
      in
      Vc.emit_notes vc notes;
      Vc.emit_assumes vc assumes;
      (store, term)
  | Literal { value; type_ } ->
      let env = ctx.runner.env in
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      let term, assumes = Sequences.eval_literal env ctx.runner.symbols value ty in
      Vc.emit_assumes vc assumes;
      (Store.note_valid store ty term, term)

and walk_resolved vc (ctx : context) (store : Store.t) ~record_accesses ~guard ~emit_checks
    (place : Mir.place) =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let store, root_term = read_root vc ctx store place.root in
  let _, store, term =
    List.fold_left
      (fun (prefix, store, current) (projection : Mir.projection) ->
        let base_type =
          Encoding.compute_place_type env ctx.substitution ctx.infos
            { place with projections = prefix }
        in
        let next_prefix = prefix @ [ projection ] in
        match projection with
        | Field field | Variant_field { field; _ } ->
            if Encoding.find_constructors env base_type = None then
              Env.raise_unsupported Whole_definition (Hidden_field_of base_type);
            let variant =
              match projection with Variant_field { variant; _ } -> Some variant | _ -> None
            in
            let selected = Encoding.select_field env base_type variant field current in
            (if emit_checks then
               let field_type =
                 Encoding.compute_place_type env ctx.substitution ctx.infos
                   { place with projections = next_prefix }
               in
               Vc.emit_assume vc (Encoding.make_in_range field_type selected));
            (next_prefix, store, selected)
        | Element { node; index; origin; _ } ->
            let idx_term = read_operand vc ctx store index in
            let ev =
              Sequences.read_element env ~source:ctx.source ~origin ~is_ghost:(not emit_checks)
                base_type current idx_term
            in
            if emit_checks then Vc.emit_evaluated vc ev;
            let store =
              if record_accesses then
                note_element_access vc ctx store ~node ~origin ~guard (Store.Single idx_term)
              else store
            in
            (next_prefix, store, ev.term)
        | Range { node; start; stop; origin; _ } ->
            let start_term = read_operand vc ctx store start in
            let stop_opt = Option.map (read_operand vc ctx store) stop in
            let ev =
              Sequences.read_range env symbols ~source:ctx.source ~origin
                ~is_ghost:(not emit_checks) base_type current start_term stop_opt
            in
            if emit_checks then Vc.emit_evaluated vc ev;
            let store =
              if record_accesses then
                let resolved_stop = resolve_range_stop env base_type current start_term stop_opt in
                note_element_access vc ctx store ~node ~origin ~guard
                  (Store.Slice { start = start_term; stop = resolved_stop })
              else store
            in
            (next_prefix, store, ev.term))
      ([], store, root_term) place.projections
  in
  (store, term)

and read_place_inner vc (ctx : context) (store : Store.t) ~record_accesses (place : Mir.place) =
  let track = record_accesses && should_track_accesses ctx in
  if Option.is_some ctx.spec then
    walk_resolved vc ctx store ~record_accesses:false ~guard:(Logic.Boolean true) ~emit_checks:true
      place
  else
    match List.rev (resolve_aliases ctx store place) with
    | [] -> Env.raise_bug "a place with no alias resolution"
    | [ (guard, resolved) ] ->
        walk_resolved vc ctx store ~record_accesses:track ~guard ~emit_checks:true resolved
    | (last_guard, last) :: earlier ->
        let store, last_term =
          walk_resolved vc ctx store ~record_accesses:track ~guard:last_guard ~emit_checks:true last
        in
        List.fold_left
          (fun (s, acc) (cond, resolved) ->
            let s, term =
              walk_resolved vc ctx s ~record_accesses:track ~guard:cond ~emit_checks:true resolved
            in
            (s, Logic.ite cond term acc))
          (store, last_term) earlier

and read_place vc ctx store place = snd (read_place_inner vc ctx store ~record_accesses:false place)

and read_place_recording vc ctx store place =
  read_place_inner vc ctx store ~record_accesses:true place

and read_operand_inner vc (ctx : context) (store : Store.t) ~record_accesses = function
  | Mir.Use { place; _ } | Borrow { place; _ } | Take { place; _ } ->
      read_place_inner vc ctx store ~record_accesses place
  | Immediate { value; type_ } ->
      let ty = Encoding.substitute_type ctx.runner.env ctx.substitution type_ in
      let term =
        match value with
        | Unit -> Logic.Apply (Logic.Symbol.Unit, [])
        | Integer number -> Logic.Integer number
        | Boolean truth -> Logic.Boolean truth
        | Float number -> (
            match Encoding.find_float_format ty with
            | Some format -> Operations.make_float_literal format number
            | None -> Env.raise_unsupported Whole_definition Float_literal_without_type)
      in
      (store, term)

and read_operand vc ctx store op = snd (read_operand_inner vc ctx store ~record_accesses:false op)

and read_operand_recording vc ctx store op =
  read_operand_inner vc ctx store ~record_accesses:true op

let record_place_accesses vc (ctx : context) (store : Store.t) (place : Mir.place) =
  if not (should_track_accesses ctx) then store
  else
    List.fold_left
      (fun store (guard, resolved) ->
        fst (walk_resolved vc ctx store ~record_accesses:true ~guard ~emit_checks:false resolved))
      store (resolve_aliases ctx store place)

let expand_validity vc (runner : Spec.runner) ~includes_ranges ~deep ty term =
  let eval_formula ~source ~substitution ~self ~locals ~result ~binders formula =
    let t, assumes, notes =
      Spec.eval_formula runner ~in_axiom:false ~source ~substitution ~self ~locals ~result ~binders
        formula
    in
    Vc.emit_notes vc notes;
    (t, assumes)
  in
  Validity_theory.expand_validity runner.env ~eval_formula ~validating:[] ~includes_invariants:true
    ~includes_ranges ~deep ~binders:[] ty term

let write_resolved_staged vc (ctx : context) (store : Store.t) (place : Mir.place)
    (value : Logic.term) : Store.t * pending_write =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let local =
    match place.root with
    | Local local -> local
    | Constant _ | Literal _ -> Env.raise_unsupported Whole_definition Constant_assignment
  in
  let key = Locals.make_key ctx.infos local in
  let root_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_ in
  match place.projections with
  | [] -> (Store.bind store key root_ty value, empty_pending_write)
  | projections ->
      let rec rebuild prefix current = function
        | [] -> ([], [], value, [])
        | (projection : Mir.projection) :: rest -> (
            let base_type =
              Encoding.compute_place_type env ctx.substitution ctx.infos
                { place with projections = prefix }
            in
            let next_prefix = prefix @ [ projection ] in
            match projection with
            | Field field | Variant_field { field; _ } ->
                let variant =
                  match projection with Variant_field { variant; _ } -> Some variant | _ -> None
                in
                let inv, commit, after, accesses =
                  rebuild next_prefix
                    (Encoding.select_field env base_type variant field current)
                    rest
                in
                ( inv,
                  commit,
                  Encoding.replace_field env base_type variant field current after,
                  accesses )
            | Element { node; index; origin; _ } ->
                let idx_term = read_operand vc ctx store index in
                let read_ev =
                  Sequences.read_element env ~source:ctx.source ~origin ~is_ghost:true base_type
                    current idx_term
                in
                Vc.emit_assumes vc read_ev.assumptions;
                let inv, commit, after, accesses = rebuild next_prefix read_ev.term rest in
                let elem_inv_vc =
                  if rest = [] then []
                  else
                    let elem_ty =
                      Encoding.compute_place_type env ctx.substitution ctx.infos
                        { root = place.root; projections = next_prefix }
                    in
                    if Store.is_known_valid store elem_ty after then []
                    else
                      let goal, assumes =
                        expand_validity vc ctx.runner ~includes_ranges:false ~deep:true elem_ty
                          after
                      in
                      match goal with
                      | Logic.Boolean true -> []
                      | _ ->
                          Vc.assume_all assumes
                          @ [
                              Vc.Assert
                                (Vc.make_check
                                   (Env.locate env ctx.source origin)
                                   (Invariant_may_fail { type_ = elem_ty; moment = Element_changed })
                                   goal);
                            ]
                in
                let write_ev =
                  Sequences.write_element env symbols ~source:ctx.source ~origin base_type current
                    idx_term after
                in
                Vc.emit_asserts vc write_ev.bounds_checks;
                Vc.emit_assumes vc write_ev.frame_assumptions;
                let potential_vc =
                  Potentials.assume_element_potential_change env symbols base_type ~before:current
                    ~after:write_ev.term ~replaced:read_ev.term ~written:after
                in
                let write_inv = if rest = [] then Vc.assert_all write_ev.invariant_checks else [] in
                ( inv @ elem_inv_vc @ write_inv,
                  commit @ Vc.assume_all write_ev.commit_assumptions @ potential_vc,
                  write_ev.term,
                  (node, origin, Store.Single idx_term) :: accesses )
            | Range { node; start; stop; origin; _ } ->
                let start_term = read_operand vc ctx store start in
                let stop_opt = Option.map (read_operand vc ctx store) stop in
                let read_ev =
                  Sequences.read_range env symbols ~source:ctx.source ~origin ~is_ghost:true
                    base_type current start_term stop_opt
                in
                Vc.emit_assumes vc read_ev.assumptions;
                let inv, commit, after, accesses = rebuild next_prefix read_ev.term rest in
                let write_ev =
                  Sequences.write_range env symbols ~source:ctx.source ~origin base_type current
                    start_term stop_opt after
                in
                Vc.emit_evaluated vc write_ev;
                let resolved_stop = resolve_range_stop env base_type current start_term stop_opt in
                ( inv,
                  commit,
                  write_ev.term,
                  (node, origin, Store.Slice { start = start_term; stop = resolved_stop })
                  :: accesses ))
      in
      let _, current = read_root vc ctx store place.root in
      let inv_vc, commit_vc, updated, accesses = rebuild [] current projections in
      let store =
        List.fold_left
          (fun s (node, origin, region) -> note_element_access vc ctx s ~node ~origin region)
          store accesses
      in
      let store = Store.bind (Store.mark_changed store local) key root_ty updated in
      let valid_roots =
        match projections with Element _ :: _ -> [ (root_ty, updated) ] | _ -> []
      in
      (store, { inv_vc; commit_vc; valid_roots })

let write_place_staged vc (ctx : context) (store : Store.t) (place : Mir.place) (value : Logic.term)
    : Store.t * pending_write =
  let env = ctx.runner.env in
  let alternatives = resolve_aliases ctx store place in
  let after_store, pending =
    match alternatives with
    | [ (_, resolved) ] -> write_resolved_staged vc ctx store resolved value
    | alternatives ->
        let final_store, pendings =
          List.fold_left
            (fun (s, acc) (cond, resolved) ->
              let next, pending = write_resolved_staged vc ctx s resolved value in
              (Store.merge ~condition:cond next s, pending :: acc))
            (store, []) alternatives
        in
        (final_store, combine_pending_writes (List.rev pendings))
  in
  let after_store =
    match ctx.charges with
    | Some tracker when not ctx.is_ghost ->
        Charges.spend_enclosing_change vc tracker ~before:store ~after:after_store alternatives
          ~place_type:(fun _ p -> Encoding.compute_place_type env ctx.substitution ctx.infos p)
          ~read:(fun s p -> snd (Vc.build (fun b -> read_place b ctx s p)))
    | _ -> after_store
  in
  (after_store, pending)

let write_place vc ctx store place value =
  let store, pending = write_place_staged vc ctx store place value in
  finalize_write vc store pending

let write_yielded vc (runner : Spec.runner) ~source ~substitution ~infos (store : Store.t)
    (yielded : Mir.yielded) (final_val : Logic.term) =
  let ctx = make_context runner ~is_ghost:true ~source ~substitution ~infos in
  let rec write acc value = function
    | Mir.Part (Use { place; _ } | Borrow { place; _ } | Take { place; _ }) ->
        write_place vc ctx acc place value
    | Mir.Part (Immediate _) -> acc
    | Mir.Built { variant; fields; type_ } ->
        let ty = Encoding.substitute_type runner.env substitution type_ in
        List.fold_left
          (fun s (name, sub) ->
            write s (Encoding.select_field runner.env ty variant name value) sub)
          acc fields
  in
  write store final_val yielded

let rec extract_field_prefix = function
  | Mir.Field field :: rest -> field :: extract_field_prefix rest
  | _ -> []

let rec is_prefix_of prefix full =
  match (prefix, full) with
  | [], _ -> true
  | x :: xs, y :: ys -> x = y && is_prefix_of xs ys
  | _ :: _, [] -> false

let collapse_modified_parts parts =
  let grouped =
    List.fold_left
      (fun acc (key, fields) ->
        match List.assoc_opt key acc with
        | Some existing -> (key, fields :: existing) :: List.remove_assoc key acc
        | None -> (key, [ fields ]) :: acc)
      [] parts
  in
  List.concat_map
    (fun (key, field_lists) ->
      let unique = List.sort_uniq compare field_lists in
      List.filter_map
        (fun candidate ->
          if List.exists (fun other -> other <> candidate && is_prefix_of other candidate) unique
          then None
          else Some (key, candidate))
        unique)
    (List.rev grouped)

let collect_modified_parts (ctx : context) (store : Store.t) (blocks : Mir.block list) =
  let env = ctx.runner.env in
  let parts = ref [] in
  let add_part key fields =
    if not (List.mem (key, fields) !parts) then parts := (key, fields) :: !parts
  in
  let combine_fields projections suffix =
    let prefix = extract_field_prefix projections in
    if List.for_all (function Mir.Field _ -> true | _ -> false) projections then prefix @ suffix
    else prefix
  in
  let add_local_with_fields local fields =
    add_part (Locals.make_key ctx.infos local) fields;
    List.iter
      (fun (_, (resolved : Mir.place)) ->
        match resolved.root with
        | Local root ->
            add_part (Locals.make_key ctx.infos root) (combine_fields resolved.projections fields)
        | Constant _ | Literal _ -> ())
      (resolve_aliases ctx store { root = Local local; projections = [] })
  in
  let add_place_with_suffix (place : Mir.place) suffix =
    match place.root with
    | Local local -> add_local_with_fields local (combine_fields place.projections suffix)
    | Constant _ | Literal _ -> ()
  in
  let add_place place = add_place_with_suffix place [] in
  let add_call_mut_args (call : Mir.call) =
    let list_modified =
      Mir.list_callee_modified_parts ~read_signature:(Env.read_signature env) env.lookups.interface
        ctx.substitution call.callee
    in
    List.iteri
      (fun pos (arg : Mir.argument) ->
        if arg.mode = Language.Mode.Mut then
          match arg.value with
          | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> (
              match list_modified pos with
              | Some ms ->
                  List.iter
                    (fun (p : Types.modified) -> add_place_with_suffix place p.field_path)
                    ms
              | None -> add_place place)
          | Immediate _ -> ())
      call.arguments
  in
  let rec scan_block (block : Mir.block) = List.iter scan_statement block.statements
  and scan_statement (stmt : Mir.statement) =
    (match stmt.kind with
    | Basic (Assign { target; _ }) | Choose { target; _ } -> add_place target
    | Basic (Call { destination; call }) ->
        Option.iter add_place destination;
        add_call_mut_args call
    | Basic (Lend { part; call }) ->
        add_local_with_fields part [];
        add_call_mut_args call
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
    List.iter scan_block (Mir.list_nested_blocks stmt)
  in
  List.iter scan_block blocks;
  collapse_modified_parts (List.rev !parts)

let describe_key : Locals.local -> Catalog.Prover.value = function
  | Core_local Self -> Self_value
  | Core_local local -> (
      match Mir.find_local_name local with Some name -> Named name | None -> Temporary)
  | Mir_local _ -> Temporary

let build_changed_parts (ctx : context) (store : Store.t) parts =
  let env = ctx.runner.env in
  List.filter_map
    (fun (key, fields) ->
      let info_opt =
        Array.find_map
          (fun (info : Mir.local_info) ->
            match (key, info.kind) with
            | Locals.Core_local l, Source { local; _ } when l = local -> Some info
            | _ -> None)
          ctx.infos
      in
      let declared_opt =
        match (info_opt, Locals.find_opt key store.types) with
        | Some info, _ -> Some (Encoding.substitute_declared_type env ctx.substitution info.type_)
        | None, Some ty -> Some ty
        | None, None -> None
      in
      Option.map
        (fun declared_root_type ->
          {
            Loop_costs.root_key = key;
            declared_root_type;
            root_description = describe_key key;
            fields;
          })
        declared_opt)
    parts

let collect_preserved_invariants (ctx : context) (entry_store : Store.t) parts =
  let env = ctx.runner.env in
  List.filter_map
    (fun key ->
      match (Locals.find_opt key entry_store.locals, Locals.find_opt key entry_store.types) with
      | Some term, Some ty ->
          let valid = Validity_theory.make_valid_term env ty term in
          if valid = Logic.Boolean true then None
          else
            let valid_on_entry =
              if Store.is_known_valid entry_store ty term then Logic.Boolean true else valid
            in
            Some (key, ty, describe_key key, valid_on_entry)
      | _ -> None)
    (List.sort_uniq compare (List.map fst parts))

let assume_preserved_invariants vc (ctx : context) (head_store : Store.t) preserved =
  List.iter
    (fun (key, ty, _, valid_on_entry) ->
      Option.iter
        (fun term ->
          let goal, assumes =
            expand_validity vc ctx.runner ~includes_ranges:false ~deep:true ty term
          in
          if goal <> Logic.Boolean true then (
            Vc.emit_assumes vc assumes;
            Vc.emit_assume vc (Logic.( ==> ) valid_on_entry goal)))
        (Locals.find_opt key head_store.locals))
    preserved

let assert_preserved_invariants vc (ctx : context) location (next_store : Store.t) preserved =
  List.iter
    (fun (key, ty, description, valid_on_entry) ->
      match Locals.find_opt key next_store.locals with
      | Some term when not (Store.is_known_valid next_store ty term) ->
          let goal, assumes =
            expand_validity vc ctx.runner ~includes_ranges:false ~deep:true ty term
          in
          if goal <> Logic.Boolean true then (
            Vc.emit_assumes vc assumes;
            Vc.emit_assert vc
              (Vc.make_check location
                 (Preserved_invariant { type_ = ty; value = description })
                 (Logic.( ==> ) valid_on_entry goal)))
      | _ -> ())
    preserved
