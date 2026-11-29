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
  on_return : Vc.builder -> Store.t -> Logic.term option -> Core.origin -> unit;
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
  callbacks : (Locals.local * string * Mir.callback) list;
  charges : Charges.tracker option;
  termination : Termination.t option;
  infos : Mir.local_info array;
  provided_mut : Mir.place list;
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
    on_return = (fun _ _ _ _ -> ());
    on_yield = (fun _ _ _ _ _ _ -> ());
    on_continue = (fun _ _ _ -> ());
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
  | (_, first_store) :: rest ->
      Some (List.fold_left (fun acc (cond, s) -> Store.merge ~condition:cond s acc) first_store rest)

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

let note_element_access vc (ctx : context) (store : Store.t) ~node ~origin
    ?(guard = Logic.Boolean true) region =
  let access_vc, store =
    Disjointness.note_access ctx.runner.env ~source:ctx.source ~is_ghost:ctx.is_ghost store ~node
      ~origin ~guard region
  in
  Vc.emit_block vc access_vc;
  store

let find_operand_origin : Mir.operand -> Core.origin option = function
  | Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ } -> Some origin
  | Immediate _ -> None

let read_local (ctx : context) (store : Store.t) (local : Mir.local) =
  match Locals.find_opt (Locals.make_key ctx.infos local) store.locals with
  | Some term -> term
  | None -> Env.raise_bug "`%s` reads an unbound local" (Resolve.Names.show_key ctx.source.key)

let rec read_root vc (ctx : context) (store : Store.t) (root : Mir.root) =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  match root with
  | Local local -> read_local ctx store local
  | Constant { path; substitution = const_sub } ->
      let combined = Types.substitute_substitution ctx.substitution const_sub in
      let term, assumes, notes = Arithmetic_theory.constant_term env symbols path combined in
      Vc.emit_notes vc notes;
      Vc.emit_assumes vc assumes;
      term
  | Literal { value; type_ } ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      let term, assumes = Sequences.eval_literal env symbols value ty in
      Vc.emit_assumes vc assumes;
      term

and read_resolved_place vc (ctx : context) (store : Store.t) (place : Mir.place) =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let from = if Option.is_some ctx.spec then Some ctx.source.definition else None in
  let root_term = read_root vc ctx store place.root in
  snd
    (List.fold_left
       (fun (prefix, current) (projection : Mir.projection) ->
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
             Vc.emit_assume vc (Encoding.make_in_range field_type selected);
             (next_prefix, selected)
         | Element { index; origin; _ } ->
             let idx_term = read_operand vc ctx store index in
             let ev =
               Sequences.read_element env ~source:ctx.source ~origin ~is_ghost:false base_type
                 current idx_term
             in
             Vc.emit_evaluated vc ev;
             (next_prefix, ev.term)
         | Range { start; stop; origin; _ } ->
             let start_term = read_operand vc ctx store start in
             let stop_opt = Option.map (read_operand vc ctx store) stop in
             let ev =
               Sequences.read_range env symbols ~source:ctx.source ~origin ~is_ghost:false base_type
                 current start_term stop_opt
             in
             Vc.emit_evaluated vc ev;
             (next_prefix, ev.term))
       ([], root_term) place.projections)

and read_place vc (ctx : context) (store : Store.t) (place : Mir.place) =
  if Option.is_some ctx.spec then read_resolved_place vc ctx store place
  else
    match List.rev (resolve_aliases ctx store place) with
    | [] -> Env.raise_bug "a place with no alias resolution"
    | [ (_, resolved) ] -> read_resolved_place vc ctx store resolved
    | (_, last) :: earlier ->
        let last_term = read_resolved_place vc ctx store last in
        List.fold_left
          (fun acc (cond, resolved) ->
            Logic.ite cond (read_resolved_place vc ctx store resolved) acc)
          last_term earlier

and write_resolved_staged vc (ctx : context) (store : Store.t) (place : Mir.place)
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
            let base = { place with projections = prefix } in
            let base_type = Encoding.compute_place_type env ctx.substitution ctx.infos base in
            let next_prefix = prefix @ [ projection ] in
            match projection with
            | Field field | Variant_field { field; _ } ->
                let variant =
                  match projection with Variant_field { variant; _ } -> Some variant | _ -> None
                in
                let inner_inv, inner_commit, inner_after, accesses =
                  rebuild next_prefix (Encoding.select_field env base_type variant field current) rest
                in
                ( inner_inv,
                  inner_commit,
                  Encoding.replace_field env base_type variant field current inner_after,
                  accesses )
            | Element { node; index; origin; _ } ->
                let idx_term = read_operand vc ctx store index in
                let read_ev =
                  Sequences.read_element env ~source:ctx.source ~origin ~is_ghost:true base_type
                    current idx_term
                in
                Vc.emit_assumes vc read_ev.assumptions;
                let inner_inv, inner_commit, inner_after, inner_accesses =
                  rebuild next_prefix read_ev.term rest
                in
                let write_ev =
                  Sequences.write_element env symbols ~source:ctx.source ~origin base_type current
                    idx_term inner_after
                in
                Vc.emit_asserts vc write_ev.bounds_checks;
                Vc.emit_assumes vc write_ev.update_assumptions;
                Vc.emit_block vc
                  (Potentials.assume_element_potential_change env symbols base_type ~before:current
                     ~after:write_ev.term ~replaced:read_ev.term ~written:inner_after);
                ( inner_inv
                  @ Vc.assume_all write_ev.invariant_assumptions
                  @ Vc.assert_all write_ev.invariant_checks,
                  inner_commit @ Vc.assume write_ev.valid_assumption,
                  write_ev.term,
                  (node, origin, Store.Single idx_term) :: inner_accesses )
            | Range { node; start; stop; origin; _ } ->
                let start_term = read_operand vc ctx store start in
                let stop_opt = Option.map (read_operand vc ctx store) stop in
                let read_ev =
                  Sequences.read_range env symbols ~source:ctx.source ~origin ~is_ghost:true
                    base_type current start_term stop_opt
                in
                Vc.emit_assumes vc read_ev.assumptions;
                let inner_inv, inner_commit, inner_after, inner_accesses =
                  rebuild next_prefix read_ev.term rest
                in
                let write_ev =
                  Sequences.write_range env symbols ~source:ctx.source ~origin base_type current
                    start_term stop_opt inner_after
                in
                Vc.emit_evaluated vc write_ev;
                let resolved_stop =
                  match (stop_opt, Sequences.model_of env base_type current) with
                  | Some t, _ -> t
                  | None, Some (elem, model) -> Sequences.make_length elem model
                  | None, None -> start_term
                in
                ( inner_inv,
                  inner_commit,
                  write_ev.term,
                  (node, origin, Store.Slice { start = start_term; stop = resolved_stop })
                  :: inner_accesses ))
      in
      let current = read_root vc ctx store place.root in
      let inv_vc, commit_vc, updated, accesses = rebuild [] current projections in
      let store =
        List.fold_left
          (fun s (node, origin, region) -> note_element_access vc ctx s ~node ~origin region)
          store accesses
      in
      let store = Store.bind (Store.mark_changed store local) key root_ty updated in
      let valid_roots = match projections with Element _ :: _ -> [ (root_ty, updated) ] | _ -> [] in
      (store, { inv_vc; commit_vc; valid_roots })

and write_place_staged vc (ctx : context) (store : Store.t) (place : Mir.place) (value : Logic.term)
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

and write_place vc (ctx : context) (store : Store.t) (place : Mir.place) (value : Logic.term) =
  let store, pending = write_place_staged vc ctx store place value in
  finalize_write vc store pending

and read_operand vc (ctx : context) (store : Store.t) = function
  | Mir.Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> read_place vc ctx store place
  | Immediate { value; type_ } -> (
      let ty = Encoding.substitute_type ctx.runner.env ctx.substitution type_ in
      match value with
      | Unit -> Logic.Apply (Logic.Symbol.Unit, [])
      | Integer number -> Logic.Integer number
      | Boolean truth -> Logic.Boolean truth
      | Float number -> (
          match Encoding.find_float_format ty with
          | Some format -> Operations.make_float_literal format number
          | None -> Env.raise_unsupported Whole_definition Float_literal_without_type))

let write_yielded vc (runner : Spec.runner) ~source ~substitution ~infos (store : Store.t)
    (yielded : Mir.yielded) (final_val : Logic.term) =
  let ctx =
    {
      runner;
      lambda_costs = Charges.create_lambda_costs ();
      source;
      substitution;
      is_ghost = true;
      spec = None;
      lambdas = [||];
      callbacks = [];
      charges = None;
      termination = None;
      infos;
      provided_mut = [];
      path = [];
      exits = no_exits;
    }
  in
  let rec write acc value = function
    | Mir.Part (Use { place; _ } | Borrow { place; _ } | Take { place; _ }) ->
        write_place vc ctx acc place value
    | Mir.Part (Immediate _) -> acc
    | Mir.Built { variant; fields; type_ } ->
        let ty = Encoding.substitute_type runner.env substitution type_ in
        List.fold_left
          (fun s (name, sub) -> write s (Encoding.select_field runner.env ty variant name value) sub)
          acc fields
  in
  write store final_val yielded

let record_place_accesses vc (ctx : context) (store : Store.t) (place : Mir.place) =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  if ctx.is_ghost || not (Env.is_home env ctx.source) then store
  else if env.lookups.list_must_be_disjoint ctx.source.key = [] then store
  else
    List.fold_left
      (fun store (guard, (resolved : Mir.place)) ->
        let root_term = snd (Vc.build (fun b -> read_root b ctx store resolved.root)) in
        let _, _, store =
          List.fold_left
            (fun (prefix, term, store) (projection : Mir.projection) ->
              let base = { resolved with projections = prefix } in
              let base_type = Encoding.compute_place_type env ctx.substitution ctx.infos base in
              let next_prefix = prefix @ [ projection ] in
              match projection with
              | Field field -> (next_prefix, Encoding.select_field env base_type None field term, store)
              | Variant_field { variant; field } ->
                  (next_prefix, Encoding.select_field env base_type (Some variant) field term, store)
              | Element { node; index; origin; _ } ->
                  let idx_term = snd (Vc.build (fun b -> read_operand b ctx store index)) in
                  let ev =
                    Sequences.read_element env ~source:ctx.source ~origin ~is_ghost:true base_type
                      term idx_term
                  in
                  let store =
                    note_element_access vc ctx store ~node ~origin ~guard (Store.Single idx_term)
                  in
                  (next_prefix, ev.term, store)
              | Range { node; start; stop; origin; _ } ->
                  let start_term = snd (Vc.build (fun b -> read_operand b ctx store start)) in
                  let stop_opt =
                    Option.map (fun op -> snd (Vc.build (fun b -> read_operand b ctx store op))) stop
                  in
                  let ev =
                    Sequences.read_range env symbols ~source:ctx.source ~origin ~is_ghost:true
                      base_type term start_term stop_opt
                  in
                  let resolved_stop =
                    match (stop_opt, Sequences.model_of env base_type term) with
                    | Some t, _ -> t
                    | None, Some (elem, model) -> Sequences.make_length elem model
                    | None, None -> start_term
                  in
                  let store =
                    note_element_access vc ctx store ~node ~origin ~guard
                      (Store.Slice { start = start_term; stop = resolved_stop })
                  in
                  (next_prefix, ev.term, store))
            ([], root_term, store) resolved.projections
        in
        store)
      store (resolve_aliases ctx store place)

let record_operand_accesses vc (ctx : context) (store : Store.t) = function
  | Mir.Use { place; _ } | Borrow { place; _ } | Take { place; _ } ->
      record_place_accesses vc ctx store place
  | Immediate _ -> store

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

let lower_rvalue vc (ctx : context) (store : Store.t) (value : Mir.rvalue) ~origin ~result_type =
  let env = ctx.runner.env and symbols = ctx.runner.symbols in
  let location = Env.locate env ctx.source origin in
  let is_spec = Option.is_some ctx.spec in
  match (value, ctx.spec) with
  | Compare { comparison; left; right }, _ ->
      let left_ty = Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type left) in
      (store, Operations.compare_terms left_ty comparison (read_operand vc ctx store left) (read_operand vc ctx store right))
  | Not inner, _ -> (store, Logic.not_ (read_operand vc ctx store inner))
  | Is_variant { place; variant }, _ ->
      let ty = Encoding.compute_place_type env ctx.substitution ctx.infos place in
      if Encoding.find_constructors env ty = None then
        Env.raise_unsupported location (Hidden_variant_of ty);
      (store, Logic.Is (Encoding.make_constructor_symbol ty (Some variant), read_place vc ctx store place))
  | Value_parameter parameter, _ ->
      (store, Logic.Symbol (Logic.Symbol.Generic_value { owner = parameter.owner; name = parameter.name }))
  | Convert { conversion = Widen | To_integer | To_view; value; _ }, _ ->
      (store, read_operand vc ctx store value)
  | Convert { conversion = From_integer; value; _ }, _ ->
      let ev =
        Operations.convert_from_integer ~is_spec env ~source:ctx.source ~origin result_type
          (read_operand vc ctx store value)
      in
      Vc.emit_evaluated vc ev;
      (store, ev.term)
  | Operation { operation; operands; type_arguments }, _ ->
      let types =
        match
          List.filter_map
            (function Types.Type ty -> Some (Encoding.substitute_type env ctx.substitution ty) | _ -> None)
            type_arguments
        with
        | [] -> [ result_type ]
        | types -> types
      in
      let res =
        Operations.eval_primitive ~is_spec env symbols ~source:ctx.source ~origin operation types
          (List.map (read_operand vc ctx store) operands)
          ~arguments:(List.map find_operand_origin operands)
          ~fallback:(fun () ->
            Logic.Symbol
              (Symbols.fresh symbols (if is_spec then "spec_op" else "result")
                 (Encoding.sort_of result_type)))
      in
      Vc.emit_evaluated vc res;
      (store, res.term)
  | Construct { variant; fields; type_ }, _ ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      if Types.equal ty Types.unit then (store, Logic.Apply (Logic.Symbol.Unit, []))
      else
        let field_terms = List.map (fun (n, op) -> (n, read_operand vc ctx store op)) fields in
        let built =
          match Encoding.find_constructors env ty with
          | Some shape ->
              let shaped = Option.value (List.assoc_opt variant shape) ~default:[] in
              let args =
                List.map
                  (fun (n, _) ->
                    match List.assoc_opt n field_terms with
                    | Some term -> term
                    | None -> Env.raise_bug "a construction of %s without its field %s" (Types.show ty) n)
                  shaped
              in
              Logic.Apply (Encoding.make_constructor_symbol ty variant, args)
          | None -> Logic.Symbol (Symbols.fresh symbols "built" (Encoding.sort_of ty))
        in
        if is_spec then (store, built)
        else
          let goal, assumes = expand_validity vc ctx.runner ~includes_ranges:false ~deep:false ty built in
          Vc.emit_assumes vc assumes;
          (if goal <> Logic.Boolean true then (
             Vc.emit_assert vc (Vc.make_check location (Invariant_may_fail { type_ = ty; moment = Built_here }) goal);
             Vc.emit_assume vc (Validity_theory.make_valid_term env ty built)));
          let store = Store.note_valid store ty built in
          let store =
            match ctx.charges with
            | Some tracker when not ctx.is_ghost ->
                Charges.spend_declared_potential vc tracker
                  (Charges.spend_construction tracker store ty variant)
                  ty built
            | _ -> store
          in
          (store, built)
  | Array elements, _ ->
      let term, assumes =
        Sequences.build_array symbols result_type (List.map (read_operand vc ctx store) elements)
      in
      Vc.emit_assumes vc assumes;
      (store, term)
  | Function_value { path; instantiation; _ }, _ ->
      let type_arguments =
        List.map
          (function
            | Types.Type ty -> Types.Type (Encoding.substitute_type env ctx.substitution ty)
            | other -> other)
          instantiation.type_arguments
      in
      let fn_val_sym = Logic.Symbol.Function_value { callee = path; type_arguments } in
      Symbols.declare symbols (Logic.Constant (fn_val_sym, Encoding.sort_of result_type));
      let fn_val = Logic.Symbol fn_val_sym in
      if is_spec then
        (match (Contracts.find_function_contract env path, result_type) with
        | Some contract, Types.Function { inputs; output; _ } when contract.is_logic_function ->
            let fn_sym = Logic.Symbol.Function { callee = path; type_arguments } in
            let can_call_sym = Logic.Symbol.Can_call { callee = path; type_arguments } in
            let in_sorts = List.map (fun (_, ty) -> Encoding.sort_of ty) inputs in
            let out_sort = Encoding.sort_of output in
            Symbols.declare symbols (Logic.Function (fn_sym, in_sorts, out_sort));
            Symbols.declare symbols (Logic.Function (can_call_sym, in_sorts, Logic.Bool));
            let binders =
              List.mapi
                (fun i (_, ty) -> (Symbols.make_variable "fn_arg" ~numbers:[ i ], Encoding.sort_of ty))
                inputs
            in
            let arg_terms = List.map (fun (sym, _) -> Logic.Symbol sym) binders in
            let applied =
              Logic.Apply (Logic.Symbol.Apply (in_sorts @ [ out_sort ]), fn_val :: arg_terms)
            in
            Vc.emit_assume vc
              (Logic.forall ~trigger:[ applied ]
                 (binders, Logic.equal applied (Logic.Apply (fn_sym, arg_terms))))
        | _ -> ());
      (store, fn_val)
  | (Operand operand | Copy operand), Some _ -> (store, read_operand vc ctx store operand)
  | Operand operand, None ->
      let term = read_operand vc ctx store operand in
      (record_operand_accesses vc ctx store operand, term)
  | Copy copied_operand, None ->
      let term = read_operand vc ctx store copied_operand in
      let store = record_operand_accesses vc ctx store copied_operand in
      let store =
        match ctx.charges with
        | Some tracker when not ctx.is_ghost ->
            let declared =
              Encoding.substitute_declared_type env ctx.substitution
                (Mir.extract_operand_type copied_operand)
            in
            let literal =
              match copied_operand with
              | Borrow { place = { root = Literal { value; _ }; projections = [] }; _ } -> Some value
              | _ -> None
            in
            Charges.spend_copy ?literal vc tracker store ~declared term
        | _ -> store
      in
      (store, term)
  | Specification Result, Some spec -> (
      match spec.result with
      | Some result -> (store, result)
      | None -> Env.raise_bug "`%s` reads `result` outside an `ensures`" (Resolve.Names.show_key ctx.source.key))
  | Specification (Entry local), Some _ -> (
      match Locals.find_opt (Locals.make_key ctx.infos local) store.old_locals with
      | Some term -> (store, term)
      | None -> Env.raise_bug "`%s` reads the entry value of an unbound local" (Resolve.Names.show_key ctx.source.key))
  | Specification (Identical (first, second)), Some _ ->
      let l = read_operand vc ctx store first and r = read_operand vc ctx store second in
      let first_ty = Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type first) in
      Option.iter
        (fun elem -> Vc.emit_assume vc (Sequence_theory.make_extensionality symbols elem l r))
        (Encoding.find_sequence_type_element first_ty);
      (store, Logic.equal l r)
  | Specification (Applied { function_; arguments; unconverted }), Some _ -> (
      let values = List.map (read_operand vc ctx store) arguments in
      match (function_, values, unconverted) with
      | Log, [ arg ], [ unconverted_ty ] ->
          let ty = Encoding.substitute_type env ctx.substitution unconverted_ty in
          let log = Encoding.make_log_term arg in
          Option.iter
            (fun (_, high) ->
              Vc.emit_assume vc
                Logic.(less_equal arg (Integer high) ==> less_equal log (int (Z.numbits high))))
            (Encoding.find_bounds ty);
          (store, log)
      | Power, [ base; exponent ], _ -> (store, Encoding.make_power_term base exponent)
      | Callback_cost metric, [ fn_term ], _ ->
          let fn_ty =
            Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type (List.hd arguments))
          in
          (store, Method_costs.make_callback_cost metric fn_ty fn_term)
      | Callback_ensures, _ :: _, _ ->
          let sorts =
            List.map
              (fun op -> Encoding.sort_of (Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type op)))
              arguments
          in
          (store, Logic.Apply (Logic.Symbol.Callback_ensures sorts, values))
      | _ -> Env.raise_unsupported location Specification_function)
  | Specification Visited, Some _ -> (
      match store.visited with
      | Some visited -> (store, visited)
      | None -> Env.raise_bug "`%s` reads `visited` outside a `for` loop" (Resolve.Names.show_key ctx.source.key))
  | Specification (Map entries), Some _ ->
      let evaluated_entries =
        List.map
          (fun (key, value) ->
            ( read_operand vc ctx store key,
              read_operand vc ctx store value,
              Option.value (find_operand_origin key) ~default:origin ))
          entries
      in
      let ev = Sequences.eval_map env symbols ~source:ctx.source ~origin result_type evaluated_entries in
      Vc.emit_evaluated vc ev;
      (store, ev.term)
  | Specification Final_result, Some spec -> (
      match spec.final_result with
      | Some final -> (store, final)
      | None -> Env.raise_bug "`%s` reads `final(result)` outside a lending `ensures`" (Resolve.Names.show_key ctx.source.key))
  | Specification (Method_cost { metric; method_ }), Some _ ->
      let callee = Callee.resolve env ctx.substitution method_ ~lends:None ~uses:Types.no_capabilities in
      (store, Method_costs.compute_method_cost metric callee)
  | Lambda _, _ -> Env.raise_unsupported location Unreadable_function_value
  | Specification _, _ -> Env.raise_unsupported location Specification_function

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
      let minimal =
        List.filter
          (fun candidate ->
            not (List.exists (fun other -> other <> candidate && is_prefix_of other candidate) unique))
          unique
      in
      List.map (fun fields -> (key, fields)) minimal)
    (List.rev grouped)

let collect_modified_parts (ctx : context) (store : Store.t) (blocks : Mir.block list) =
  let env = ctx.runner.env in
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
            let prefix = extract_field_prefix resolved.projections in
            let combined =
              if List.for_all (function Mir.Field _ -> true | _ -> false) resolved.projections
              then prefix @ fields
              else prefix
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
              | Some modified_list ->
                  List.iter (fun (p : Types.modified) -> add_place_with_suffix place p.field_path) modified_list
              | None -> add_place place)
          | Immediate _ -> ())
      call.arguments
  in
  let rec scan_block (block : Mir.block) = List.iter scan_statement block.statements
  and scan_statement (stmt : Mir.statement) =
    (match stmt.kind with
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
    List.iter scan_block (Mir.list_nested_blocks stmt)
  in
  List.iter scan_block blocks;
  collapse_modified_parts (List.rev !parts)

let describe_key (key : Locals.local) : Catalog.Prover.value =
  match key with
  | Locals.Core_local Self -> Self_value
  | Locals.Core_local local -> (
      match Mir.find_local_name local with Some name -> Named name | None -> Temporary)
  | Locals.Mir_local _ -> Temporary

let build_changed_parts (ctx : context) (store : Store.t) parts =
  let env = ctx.runner.env in
  List.filter_map
    (fun (key, fields) ->
      let info_opt =
        let len = Array.length ctx.infos in
        let rec scan i =
          if i >= len then None
          else if Locals.make_key ctx.infos i = key then Some ctx.infos.(i)
          else scan (i + 1)
        in
        scan 0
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

let assert_preserved_invariants vc (ctx : context) location (next_store : Store.t) preserved =
  List.iter
    (fun (key, ty, description, valid_on_entry) ->
      match Locals.find_opt key next_store.locals with
      | Some term when not (Store.is_known_valid next_store ty term) -> (
          let goal, assumes = expand_validity vc ctx.runner ~includes_ranges:false ~deep:true ty term in
          if goal <> Logic.Boolean true then (
            Vc.emit_assumes vc assumes;
            Vc.emit_assert vc
              (Vc.make_check location
                 (Preserved_invariant { type_ = ty; value = description })
                 (Logic.( ==> ) valid_on_entry goal))))
      | _ -> ())
    preserved
