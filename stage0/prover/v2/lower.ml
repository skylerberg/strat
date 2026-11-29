type on_return = Store.t -> Logic.term option -> Core.origin -> Vc.block

type on_yield =
  Store.t ->
  Language.Mode.t ->
  Logic.term ->
  (Store.t -> Logic.term -> Vc.block * Store.t) option ->
  Core.origin ->
  Vc.block

type context = {
  theory : Theory.t;
  source : Env.source;
  substitution : Types.substitution;
  is_ghost : bool;
  is_update_step : bool;
  derived_default_for : Types.ty option;
  lambdas : Mir.body array;
  callbacks : (Locals.local * string * Mir.callback) list;
  termination : Termination.t option;
  infos : Mir.local_info array;
  provided_mut : Mir.place list;
  on_return : on_return;
  on_yield : on_yield option;
  on_continue : (Store.t -> Vc.block) option;
}

type exit = { path : Logic.term list; store : Store.t }

type outcome = {
  fallthrough : (Logic.term list * Store.t) option;
  breaks : exit list;
  continues : exit list;
  cancels : exit list;
}

type block_outcome = {
  value : (Logic.term list * Store.t * Logic.term) option;
  breaks : exit list;
  continues : exit list;
  cancels : exit list;
}

let continue_with store =
  { fallthrough = Some ([], store); breaks = []; continues = []; cancels = [] }

let terminated = { fallthrough = None; breaks = []; continues = []; cancels = [] }
let prepend_path prefix path = match prefix with [] -> path | _ -> prefix @ path

let prepend_exits prefix exits =
  match prefix with
  | [] -> exits
  | _ -> List.map (fun exit -> { exit with path = prefix @ exit.path }) exits

let guard_exits condition exits =
  match condition with
  | Logic.Boolean true -> exits
  | _ -> List.map (fun exit -> { exit with path = condition :: exit.path }) exits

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

let check_disjoint_accesses (ctx : context) (store : Store.t) : Vc.block =
  let env = Theory.env ctx.theory in
  let pairs = env.lookups.list_must_be_disjoint ctx.source.key in
  if pairs = [] || store.element_accesses = [] then []
  else
    let find_in ids =
      List.filter
        (fun (access : Store.element_access) -> List.mem access.node ids)
        store.element_accesses
    in
    List.concat_map
      (fun (left_ids, right_ids) ->
        let lefts = find_in left_ids and rights = find_in right_ids in
        List.concat_map
          (fun (first : Store.element_access) ->
            List.concat_map
              (fun (second : Store.element_access) ->
                if first.root <> second.root then []
                else
                  let location = Env.locate env ctx.source second.origin in
                  let both_run = Logic.( &&& ) first.guard second.guard in
                  Vc.assert_check
                    (Vc.make_check location
                       (May_alias
                          {
                            first = Env.quote ctx.source first.origin;
                            second = Env.quote ctx.source second.origin;
                          })
                       (Logic.( ==> ) both_run (regions_disjoint first.region second.region))))
              rights)
          lefts)
      pairs

let rec read_root (ctx : context) (store : Store.t) (root : Mir.root) : Vc.block * Logic.term =
  let env = Theory.env ctx.theory in
  match root with
  | Constant { path; substitution } ->
      let combined = Types.substitute_substitution ctx.substitution substitution in
      ([], Theory.evaluate_constant ctx.theory path combined)
  | Literal { value; type_ } ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      let term, assumes = Sequences.eval_literal ctx.theory value ty in
      (Vc.assume_all assumes, term)
  | Local local -> (
      match Locals.make_key ctx.infos local with
      | Core_local Self -> (
          match store.self with
          | Some self -> ([], self)
          | None ->
              Env.raise_bug "`%s` reads `self` outside a method"
                (Resolve.Names.show_key ctx.source.key))
      | key -> (
          match Locals.find_opt key store.locals with
          | Some term -> ([], term)
          | None ->
              Env.raise_bug "`%s` reads an unbound local" (Resolve.Names.show_key ctx.source.key)))

and read_resolved (ctx : context) (store : Store.t) (place : Mir.place) : Vc.block * Logic.term =
  let env = Theory.env ctx.theory in
  let root_vc, root_term = read_root ctx store place.root in
  let _, vc, term =
    List.fold_left
      (fun (prefix, vc, term) (projection : Mir.projection) ->
        let base = { place with projections = prefix } in
        let base_type = Encoding.compute_place_type env ctx.substitution ctx.infos base in
        let projected = { place with projections = prefix @ [ projection ] } in
        let next_prefix = prefix @ [ projection ] in
        match projection with
        | Field field ->
            if Encoding.find_constructors env base_type = None then
              Env.raise_unsupported Whole_definition (Hidden_field_of base_type);
            let field_type = Encoding.compute_place_type env ctx.substitution ctx.infos projected in
            let selected = Encoding.select_field env base_type None field term in
            (next_prefix, vc @ Vc.assume (Encoding.make_in_range field_type selected), selected)
        | Variant_field { variant; field } ->
            if Encoding.find_constructors env base_type = None then
              Env.raise_unsupported Whole_definition (Hidden_field_of base_type);
            let field_type = Encoding.compute_place_type env ctx.substitution ctx.infos projected in
            let selected = Encoding.select_field env base_type (Some variant) field term in
            (next_prefix, vc @ Vc.assume (Encoding.make_in_range field_type selected), selected)
        | Element { index; origin; _ } ->
            let idx_vc, idx_term = read_operand ctx store index in
            let ev =
              Sequences.read_element ctx.theory ~source:ctx.source ~origin ~is_ghost:false base_type
                term idx_term
            in
            ( next_prefix,
              vc @ idx_vc @ Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions,
              ev.term )
        | Range { start; stop; origin; _ } ->
            let start_vc, start_term = read_operand ctx store start in
            let stop_vc, stop_term =
              match stop with
              | Some op ->
                  let v, t = read_operand ctx store op in
                  (v, Some t)
              | None -> ([], None)
            in
            let ev =
              Sequences.read_range ctx.theory ~source:ctx.source ~origin ~is_ghost:false base_type
                term start_term stop_term
            in
            ( next_prefix,
              vc @ start_vc @ stop_vc @ Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions,
              ev.term ))
      ([], root_vc, root_term) place.projections
  in
  (vc, term)

and read_place (ctx : context) (store : Store.t) (place : Mir.place) : Vc.block * Logic.term =
  match List.rev (resolve_aliases ctx store place) with
  | [] -> Env.raise_bug "a place with no alias resolution"
  | [ (_, resolved) ] -> read_resolved ctx store resolved
  | (_, last) :: earlier ->
      let vc_last, term_last = read_resolved ctx store last in
      List.fold_left
        (fun (vc, otherwise) (condition, resolved) ->
          let vc_arm, term_arm = read_resolved ctx store resolved in
          (vc @ vc_arm, Logic.ite condition term_arm otherwise))
        (vc_last, term_last) earlier

and write_resolved (ctx : context) (store : Store.t) (place : Mir.place) (value : Logic.term) :
    Vc.block * Store.t =
  let env = Theory.env ctx.theory in
  let local =
    match place.root with
    | Local local -> local
    | Constant _ | Literal _ -> Env.raise_unsupported Whole_definition Constant_assignment
  in
  let key = Locals.make_key ctx.infos local in
  let root_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_ in
  match place.projections with
  | [] -> (
      match key with
      | Core_local Self -> ([], Store.bind_self store root_ty value)
      | _ -> ([], Store.bind store key root_ty value))
  | projections ->
      let rec rebuild prefix current = function
        | [] -> ([], value, [])
        | (projection : Mir.projection) :: rest -> (
            let base = { place with projections = prefix } in
            let base_type = Encoding.compute_place_type env ctx.substitution ctx.infos base in
            let next_prefix = prefix @ [ projection ] in
            match projection with
            | Field field ->
                let inner_before = Encoding.select_field env base_type None field current in
                let inner_vc, inner_after, accesses = rebuild next_prefix inner_before rest in
                ( inner_vc,
                  Encoding.replace_field env base_type None field current inner_after,
                  accesses )
            | Variant_field { variant; field } ->
                let inner_before =
                  Encoding.select_field env base_type (Some variant) field current
                in
                let inner_vc, inner_after, accesses = rebuild next_prefix inner_before rest in
                ( inner_vc,
                  Encoding.replace_field env base_type (Some variant) field current inner_after,
                  accesses )
            | Element { node; index; origin; _ } ->
                let idx_vc, idx_term = read_operand ctx store index in
                let read_ev =
                  Sequences.read_element ctx.theory ~source:ctx.source ~origin ~is_ghost:true
                    base_type current idx_term
                in
                let inner_vc, inner_after, inner_accesses = rebuild next_prefix read_ev.term rest in
                let write_ev =
                  Sequences.write_element ctx.theory ~source:ctx.source ~origin base_type current
                    idx_term inner_after
                in
                let access : Store.element_access =
                  { node; root = key; region = Single idx_term; guard = Logic.Boolean true; origin }
                in
                ( idx_vc @ Vc.assume_all read_ev.assumptions @ inner_vc
                  @ Vc.assert_all write_ev.checks
                  @ Vc.assume_all write_ev.assumptions,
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
                let inner_vc, inner_after, inner_accesses = rebuild next_prefix read_ev.term rest in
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
                let access : Store.element_access =
                  {
                    node;
                    root = key;
                    region = Slice { start = start_term; stop = resolved_stop };
                    guard = Logic.Boolean true;
                    origin;
                  }
                in
                ( start_vc @ stop_vc @ Vc.assume_all read_ev.assumptions @ inner_vc
                  @ Vc.assert_all write_ev.checks
                  @ Vc.assume_all write_ev.assumptions,
                  write_ev.term,
                  access :: inner_accesses ))
      in
      let root_vc, current = read_root ctx store place.root in
      let rebuild_vc, updated, accesses = rebuild [] current projections in
      let store = List.fold_left Store.record_element_access store accesses in
      let store = Store.mark_changed store local in
      let store =
        match key with
        | Core_local Self -> Store.bind_self store root_ty updated
        | _ -> Store.bind store key root_ty updated
      in
      let store =
        match projections with
        | [ Element _ ] -> Store.note_valid store root_ty updated
        | _ -> store
      in
      (root_vc @ rebuild_vc, store)

and write_place (ctx : context) (store : Store.t) (place : Mir.place) (value : Logic.term) :
    Vc.block * Store.t =
  match resolve_aliases ctx store place with
  | [ (_, resolved) ] -> write_resolved ctx store resolved value
  | alternatives ->
      List.fold_left
        (fun (vc, store) (condition, resolved) ->
          let write_vc, updated = write_resolved ctx store resolved value in
          (vc @ write_vc, Store.merge ~condition updated store))
        ([], store) alternatives

and read_operand (ctx : context) (store : Store.t) (operand : Mir.operand) : Vc.block * Logic.term =
  let env = Theory.env ctx.theory in
  match operand with
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> read_place ctx store place
  | Immediate { value; type_ } ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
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
      ([], term)

let find_operand_origin : Mir.operand -> Core.origin option = function
  | Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ } -> Some origin
  | Immediate _ -> None

let make_passed_place (ctx : context) ~marks_changed (place : Mir.place) : Calls.passed_place =
  {
    read = (fun store -> snd (read_place ctx store place));
    write =
      (fun store term ->
        let vc, store = write_place ctx store place term in
        let store =
          if marks_changed then
            match place.root with Local local -> Store.mark_changed store local | _ -> store
          else store
        in
        (vc, store));
  }

let lower_rvalue (ctx : context) (store : Store.t) (value : Mir.rvalue) ~origin ~result_type :
    Vc.block * Store.t * Logic.term =
  let env = Theory.env ctx.theory in
  let location = Env.locate env ctx.source origin in
  match value with
  | Operand operand | Copy operand ->
      let vc, term = read_operand ctx store operand in
      (vc, store, term)
  | Compare { comparison; left; right } ->
      let left_ty = Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type left) in
      let vc_l, l = read_operand ctx store left in
      let vc_r, r = read_operand ctx store right in
      (vc_l @ vc_r, store, Operations.compare_terms left_ty comparison l r)
  | Not inner ->
      let vc, term = read_operand ctx store inner in
      (vc, store, Logic.not_ term)
  | Is_variant { place; variant } ->
      let ty = Encoding.compute_place_type env ctx.substitution ctx.infos place in
      if Encoding.find_constructors env ty = None then
        Env.raise_unsupported location (Hidden_variant_of ty);
      let vc, term = read_place ctx store place in
      (vc, store, Logic.Is (Encoding.make_constructor_symbol ty (Some variant), term))
  | Value_parameter parameter ->
      let symbol = Logic.Symbol.Generic_value { owner = parameter.owner; name = parameter.name } in
      ([], store, Logic.Symbol symbol)
  | Convert { conversion = Widen | To_integer | To_view; value; _ } ->
      let vc, term = read_operand ctx store value in
      (vc, store, term)
  | Convert { conversion = From_integer; value; _ } ->
      let vc, term = read_operand ctx store value in
      let res =
        Operations.convert_from_integer ctx.theory ~source:ctx.source ~origin result_type term
      in
      (vc @ Vc.assert_all res.checks @ Vc.assume_all res.assumptions, store, res.term)
  | Operation { operation; operands; type_arguments } ->
      let types =
        let substituted =
          List.filter_map
            (function
              | Types.Type ty -> Some (Encoding.substitute_type env ctx.substitution ty) | _ -> None)
            type_arguments
        in
        match substituted with [] -> [ result_type ] | types -> types
      in
      let op_vc, op_terms =
        List.fold_left
          (fun (vc, terms) operand ->
            let v, t = read_operand ctx store operand in
            (vc @ v, terms @ [ t ]))
          ([], []) operands
      in
      let res =
        Operations.eval_primitive ctx.theory ~source:ctx.source ~origin operation types op_terms
          ~arguments:(List.map find_operand_origin operands) ~fallback:(fun () ->
            Logic.Symbol
              (Symbols.fresh (Theory.symbols ctx.theory) "result" (Encoding.sort_of result_type)))
      in
      (op_vc @ Vc.assert_all res.checks @ Vc.assume_all res.assumptions, store, res.term)
  | Construct { variant; fields; type_ } ->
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
                    | Some t -> t
                    | None ->
                        Env.raise_bug "a construction of %s without its field %s" (Types.show ty)
                          name)
                  shaped
              in
              Logic.Apply (Encoding.make_constructor_symbol ty variant, args)
          | None ->
              Logic.Symbol (Symbols.fresh (Theory.symbols ctx.theory) "built" (Encoding.sort_of ty))
        in
        let valid_vc, store =
          if not (Theory.has_invariants ctx.theory ty) then ([], store)
          else
            let goal, assumes =
              Theory.make_validity_with_assumptions ctx.theory ~deep:false ty built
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
        (fields_vc @ valid_vc, store, built)
  | Array elements ->
      let elem_vc, elem_terms =
        List.fold_left
          (fun (vc, acc) operand ->
            let v, t = read_operand ctx store operand in
            (vc @ v, acc @ [ t ]))
          ([], []) elements
      in
      let term, assumes = Sequences.build_array ctx.theory result_type elem_terms in
      (elem_vc @ Vc.assume_all assumes, store, term)
  | Function_value { path; instantiation; _ } ->
      let type_arguments =
        List.map
          (function
            | Types.Type ty -> Types.Type (Encoding.substitute_type env ctx.substitution ty)
            | other -> other)
          instantiation.type_arguments
      in
      let fn_val_sym = Logic.Symbol.Function_value { callee = path; type_arguments } in
      let sort = Encoding.sort_of result_type in
      Symbols.declare (Theory.symbols ctx.theory) (Logic.Constant (fn_val_sym, sort));
      let fn_val = Logic.Symbol fn_val_sym in
      ([], store, fn_val)
  | Lambda _ -> Env.raise_unsupported location Unreadable_function_value
  | Specification _ -> Env.raise_unsupported location Specification_function

let collect_modified_keys (ctx : context) (store : Store.t) (blocks : Mir.block list) :
    Locals.local list =
  let keys = ref [] in
  let add_key key = if not (List.mem key !keys) then keys := key :: !keys in
  let add_local local =
    add_key (Locals.make_key ctx.infos local);
    List.iter
      (fun (_, (resolved : Mir.place)) ->
        match resolved.root with
        | Local root -> add_key (Locals.make_key ctx.infos root)
        | Constant _ | Literal _ -> ())
      (resolve_aliases ctx store { root = Local local; projections = [] })
  in
  let add_place (place : Mir.place) =
    match place.root with Local local -> add_local local | Constant _ | Literal _ -> ()
  in
  let rec scan_block (block : Mir.block) = List.iter scan_statement block.statements
  and scan_statement (statement : Mir.statement) =
    match statement.kind with
    | Basic (Assign { target; _ }) -> add_place target
    | Basic (Call { destination; call }) ->
        Option.iter add_place destination;
        List.iter
          (fun (arg : Mir.argument) ->
            if arg.mode = Language.Mode.Mut then
              match arg.value with
              | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> add_place place
              | Immediate _ -> ())
          call.arguments
    | Basic (Lend { part; call }) ->
        add_local part;
        List.iter
          (fun (arg : Mir.argument) ->
            if arg.mode = Language.Mode.Mut then
              match arg.value with
              | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> add_place place
              | Immediate _ -> ())
          call.arguments
    | Choose { target; choice } -> (
        add_place target;
        match choice with
        | Conditional { condition; then_; else_ } ->
            scan_block condition;
            scan_block then_;
            scan_block else_
        | Connective { left; right; _ } ->
            scan_block left;
            scan_block right
        | Cases cases ->
            List.iter
              (fun (case : Mir.case) ->
                scan_block case.tests;
                Option.iter scan_block case.guard;
                scan_block case.value)
              cases)
    | While { condition; body; failed; _ } ->
        scan_block condition;
        scan_block body;
        List.iter scan_statement failed
    | For { iteration; part; bindings; body; _ } ->
        add_local part;
        (match iteration with Pull { cursor; _ } -> add_place cursor | Range _ -> ());
        scan_block bindings;
        scan_block body
    | Provide { target; provided; body; _ } ->
        add_place target;
        List.iter
          (fun (p : Mir.provided) ->
            if p.mode = Language.Mode.Mut then
              match p.value with
              | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> add_place place
              | Immediate _ -> ())
          provided;
        scan_block body
    | Fork { branches; _ } -> List.iter scan_block branches
    | Resume { exits; _ } ->
        List.iter (fun (exit : Mir.early_exit) -> scan_block exit.resumed) exits
    | Assert_by_bit_vector { code; _ } -> scan_block code
    | Jump (Cancel { winner; returned; _ }) ->
        add_local winner;
        Option.iter (fun (_, local) -> add_local local) returned
    | Basic
        ( Live _ | Dead _ | Assert _ | Echo _ | Loan_start _ | Loan_end _ | Ghost_assert _ | Proof _
        | Evaluated_assert _ )
    | Yield _ | Jump _ ->
        ()
  in
  List.iter scan_block blocks;
  List.rev !keys

let extract_loop_invariants (loop : Mir.loop) =
  List.filter_map
    (function Mir.Invariant formula -> Some formula | Decreases _ | Cost _ -> None)
    loop.clauses

let extract_loop_decreases (loop : Mir.loop) =
  List.find_map
    (function Mir.Decreases formulas -> Some formulas | Invariant _ | Cost _ -> None)
    loop.clauses

let assert_loop_invariants (ctx : context) (store : Store.t) (moment : Catalog.Prover.moment)
    (invariants : Mir.formula list) : Vc.block =
  let env = Theory.env ctx.theory in
  List.concat_map
    (fun (formula : Mir.formula) ->
      let spec_ctx =
        Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution
          ~holds_when:formula.holds_when store
      in
      let ev = Spec.eval spec_ctx formula in
      let check =
        Vc.make_check ~holds_when:formula.holds_when
          (Env.locate env ctx.source formula.origin)
          (Loop_invariant { clause = Env.quote ctx.source formula.origin; moment })
          ev.term
      in
      Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check)
    invariants

let assume_loop_invariants (ctx : context) (store : Store.t) (invariants : Mir.formula list) :
    Vc.block =
  List.concat_map
    (fun (formula : Mir.formula) ->
      let spec_ctx =
        Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution
          ~holds_when:formula.holds_when store
      in
      let ev = Spec.eval spec_ctx formula in
      Vc.assume_all ev.assumptions @ Vc.assume ev.term)
    invariants

let eval_loop_measures (ctx : context) (store : Store.t) (formulas : Mir.formula list) :
    Vc.block * Logic.term list =
  let env = Theory.env ctx.theory in
  let evals =
    List.map
      (fun (formula : Mir.formula) ->
        let spec_ctx =
          Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution
            ~holds_when:formula.holds_when store
        in
        let ev = Spec.eval spec_ctx formula in
        let ty = Encoding.substitute_type env ctx.substitution formula.type_ in
        (ev, Theory.make_rank ctx.theory ty ev.term))
      formulas
  in
  let vc =
    List.concat_map
      (fun ((ev : Spec.evaluated), _) -> Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions)
      evals
  in
  (vc, List.map snd evals)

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

let rec lower_statements (ctx : context) (store : Store.t) (statements : Mir.statement list) :
    Vc.block * outcome =
  match statements with
  | [] -> ([], continue_with store)
  | statement :: rest -> (
      let vc, out = lower_statement ctx store statement in
      match out.fallthrough with
      | None -> (vc, out)
      | Some (prefix, next_store) ->
          let rest_vc, rest_out = lower_statements ctx next_store rest in
          ( vc @ rest_vc,
            {
              fallthrough =
                Option.map
                  (fun (rest_prefix, final_store) -> (prepend_path prefix rest_prefix, final_store))
                  rest_out.fallthrough;
              breaks = out.breaks @ prepend_exits prefix rest_out.breaks;
              continues = out.continues @ prepend_exits prefix rest_out.continues;
              cancels = out.cancels @ prepend_exits prefix rest_out.cancels;
            } ))

and lower_block (ctx : context) (store : Store.t) (block : Mir.block) : Vc.block * block_outcome =
  let vc, out = lower_statements ctx store block.statements in
  match out.fallthrough with
  | None ->
      (vc, { value = None; breaks = out.breaks; continues = out.continues; cancels = out.cancels })
  | Some (prefix, next_store) -> (
      match block.value with
      | Some value ->
          let val_vc, term = read_operand ctx next_store value in
          ( vc @ val_vc,
            {
              value = Some (prefix, next_store, term);
              breaks = out.breaks;
              continues = out.continues;
              cancels = out.cancels;
            } )
      | None -> Env.raise_bug "a block with no value, whose end control reaches")

and merge_two_arms ~condition (then_vc, (then_out : block_outcome))
    (else_vc, (else_out : block_outcome)) : Vc.block * block_outcome =
  let breaks =
    guard_exits condition then_out.breaks @ guard_exits (Logic.not_ condition) else_out.breaks
  in
  let continues =
    guard_exits condition then_out.continues @ guard_exits (Logic.not_ condition) else_out.continues
  in
  let cancels =
    guard_exits condition then_out.cancels @ guard_exits (Logic.not_ condition) else_out.cancels
  in
  match (then_out.value, else_out.value) with
  | None, None ->
      ( Vc.branch
          [
            { guard = condition; body = then_vc }; { guard = Logic.not_ condition; body = else_vc };
          ],
        { value = None; breaks; continues; cancels } )
  | Some (then_prefix, then_store, then_val), None ->
      ( Vc.branch [ { guard = Logic.not_ condition; body = else_vc } ] @ Vc.guard condition @ then_vc,
        {
          value = Some (condition :: then_prefix, then_store, then_val);
          breaks;
          continues;
          cancels;
        } )
  | None, Some (else_prefix, else_store, else_val) ->
      ( Vc.branch [ { guard = condition; body = then_vc } ]
        @ Vc.guard (Logic.not_ condition)
        @ else_vc,
        {
          value = Some (Logic.not_ condition :: else_prefix, else_store, else_val);
          breaks;
          continues;
          cancels;
        } )
  | Some (then_prefix, then_store, then_val), Some (else_prefix, else_store, else_val) ->
      let merged_prefix =
        match (then_prefix, else_prefix) with
        | [], [] -> []
        | _ ->
            [
              Logic.(
                condition &&& conjunction then_prefix
                ||| (not_ condition &&& conjunction else_prefix));
            ]
      in
      ( Vc.branch
          [
            { guard = condition; body = then_vc }; { guard = Logic.not_ condition; body = else_vc };
          ],
        {
          value =
            Some
              ( merged_prefix,
                Store.merge ~condition then_store else_store,
                Logic.ite condition then_val else_val );
          breaks;
          continues;
          cancels;
        } )

and lower_choice (ctx : context) (store : Store.t) (choice : Mir.choice) : Vc.block * block_outcome
    =
  match choice with
  | Conditional { condition; then_; else_ } -> (
      let cond_vc, cond_out = lower_block ctx store condition in
      match cond_out.value with
      | None -> (cond_vc, cond_out)
      | Some (cond_prefix, after_cond, test) ->
          let then_res = lower_block ctx after_cond then_ in
          let else_res = lower_block ctx after_cond else_ in
          let branch_vc, merged = merge_two_arms ~condition:test then_res else_res in
          ( cond_vc @ branch_vc,
            {
              value =
                Option.map
                  (fun (prefix, s, v) -> (prepend_path cond_prefix prefix, s, v))
                  merged.value;
              breaks = cond_out.breaks @ prepend_exits cond_prefix merged.breaks;
              continues = cond_out.continues @ prepend_exits cond_prefix merged.continues;
              cancels = cond_out.cancels @ prepend_exits cond_prefix merged.cancels;
            } ))
  | Connective { connective; left; right } -> (
      let left_vc, left_out = lower_block ctx store left in
      match left_out.value with
      | None -> (left_vc, left_out)
      | Some (left_prefix, after_left, left_val) ->
          let reads_right =
            match connective with And | Implies -> left_val | Or -> Logic.not_ left_val
          in
          let right_vc, right_out = lower_block ctx after_left right in
          let short_circuit_val = Logic.Boolean (connective <> And) in
          let right_combined =
            {
              right_out with
              value =
                Option.map
                  (fun (right_prefix, right_store, right_val) ->
                    let combined =
                      match connective with
                      | And -> Logic.( &&& ) left_val right_val
                      | Or -> Logic.( ||| ) left_val right_val
                      | Implies -> Logic.( ==> ) left_val right_val
                    in
                    (right_prefix, right_store, combined))
                  right_out.value;
            }
          in
          let branch_vc, merged =
            merge_two_arms ~condition:reads_right (right_vc, right_combined)
              ( [],
                {
                  value = Some ([], after_left, short_circuit_val);
                  breaks = [];
                  continues = [];
                  cancels = [];
                } )
          in
          ( left_vc @ branch_vc,
            {
              value =
                Option.map
                  (fun (prefix, s, v) -> (prepend_path left_prefix prefix, s, v))
                  merged.value;
              breaks = left_out.breaks @ prepend_exits left_prefix merged.breaks;
              continues = left_out.continues @ prepend_exits left_prefix merged.continues;
              cancels = left_out.cancels @ prepend_exits left_prefix merged.cancels;
            } ))
  | Cases cases ->
      let rec lower_cases current = function
        | [] -> Env.raise_bug "a `match` with no case"
        | [ (case : Mir.case) ] -> (
            let test_vc, test_out = lower_block ctx current case.tests in
            match test_out.value with
            | None -> (test_vc, test_out)
            | Some (test_prefix, after_test, matched) -> (
                match case.guard with
                | Some guard -> (
                    let guard_vc, guard_out = lower_block ctx after_test guard in
                    let guard_prefix = test_prefix @ [ matched ] in
                    match guard_out.value with
                    | None ->
                        ( test_vc @ Vc.guard matched @ guard_vc,
                          {
                            value = None;
                            breaks = test_out.breaks @ prepend_exits guard_prefix guard_out.breaks;
                            continues =
                              test_out.continues @ prepend_exits guard_prefix guard_out.continues;
                            cancels =
                              test_out.cancels @ prepend_exits guard_prefix guard_out.cancels;
                          } )
                    | Some (g_prefix, after_guard, holds) ->
                        let val_vc, val_out = lower_block ctx after_guard case.value in
                        let val_prefix = guard_prefix @ g_prefix @ [ holds ] in
                        ( test_vc @ Vc.guard matched @ guard_vc @ Vc.guard holds @ val_vc,
                          {
                            value =
                              Option.map
                                (fun (vp, s, v) -> (prepend_path val_prefix vp, s, v))
                                val_out.value;
                            breaks =
                              test_out.breaks
                              @ prepend_exits guard_prefix guard_out.breaks
                              @ prepend_exits val_prefix val_out.breaks;
                            continues =
                              test_out.continues
                              @ prepend_exits guard_prefix guard_out.continues
                              @ prepend_exits val_prefix val_out.continues;
                            cancels =
                              test_out.cancels
                              @ prepend_exits guard_prefix guard_out.cancels
                              @ prepend_exits val_prefix val_out.cancels;
                          } ))
                | None ->
                    let val_vc, val_out = lower_block ctx after_test case.value in
                    let val_prefix = test_prefix @ [ matched ] in
                    ( test_vc @ Vc.guard matched @ val_vc,
                      {
                        value =
                          Option.map
                            (fun (vp, s, v) -> (prepend_path val_prefix vp, s, v))
                            val_out.value;
                        breaks = test_out.breaks @ prepend_exits val_prefix val_out.breaks;
                        continues = test_out.continues @ prepend_exits val_prefix val_out.continues;
                        cancels = test_out.cancels @ prepend_exits val_prefix val_out.cancels;
                      } )))
        | (case : Mir.case) :: later -> (
            let test_vc, test_out = lower_block ctx current case.tests in
            match test_out.value with
            | None -> (test_vc, test_out)
            | Some (test_prefix, after_test, matched) -> (
                match case.guard with
                | None ->
                    let val_res = lower_block ctx after_test case.value in
                    let rest_res = lower_cases after_test later in
                    let branch_vc, merged = merge_two_arms ~condition:matched val_res rest_res in
                    ( test_vc @ branch_vc,
                      {
                        value =
                          Option.map
                            (fun (vp, s, v) -> (prepend_path test_prefix vp, s, v))
                            merged.value;
                        breaks = test_out.breaks @ prepend_exits test_prefix merged.breaks;
                        continues = test_out.continues @ prepend_exits test_prefix merged.continues;
                        cancels = test_out.cancels @ prepend_exits test_prefix merged.cancels;
                      } )
                | Some guard -> (
                    let guard_vc, guard_out = lower_block ctx after_test guard in
                    match guard_out.value with
                    | None ->
                        let rest_vc, rest_out = lower_cases after_test later in
                        let rest_prefix = test_prefix @ [ Logic.not_ matched ] in
                        ( test_vc
                          @ Vc.branch [ { guard = matched; body = guard_vc } ]
                          @ Vc.guard (Logic.not_ matched)
                          @ rest_vc,
                          {
                            value =
                              Option.map
                                (fun (vp, s, v) -> (prepend_path rest_prefix vp, s, v))
                                rest_out.value;
                            breaks =
                              test_out.breaks
                              @ prepend_exits (test_prefix @ [ matched ]) guard_out.breaks
                              @ prepend_exits rest_prefix rest_out.breaks;
                            continues =
                              test_out.continues
                              @ prepend_exits (test_prefix @ [ matched ]) guard_out.continues
                              @ prepend_exits rest_prefix rest_out.continues;
                            cancels =
                              test_out.cancels
                              @ prepend_exits (test_prefix @ [ matched ]) guard_out.cancels
                              @ prepend_exits rest_prefix rest_out.cancels;
                          } )
                    | Some (_, after_guard, holds) ->
                        let is_taken = Logic.( &&& ) matched holds in
                        let val_vc, val_out = lower_block ctx after_guard case.value in
                        let not_taken_store =
                          Store.merge ~condition:matched after_guard after_test
                        in
                        let rest_vc, rest_out = lower_cases not_taken_store later in
                        let guard_branch_vc =
                          Vc.branch
                            [
                              { guard = matched; body = guard_vc };
                              { guard = Logic.not_ matched; body = [] };
                            ]
                        in
                        let case_vc, merged =
                          merge_two_arms ~condition:is_taken (val_vc, val_out) (rest_vc, rest_out)
                        in
                        ( test_vc @ guard_branch_vc @ case_vc,
                          {
                            value =
                              Option.map
                                (fun (vp, s, v) -> (prepend_path test_prefix vp, s, v))
                                merged.value;
                            breaks =
                              test_out.breaks
                              @ prepend_exits (test_prefix @ [ matched ]) guard_out.breaks
                              @ prepend_exits test_prefix merged.breaks;
                            continues =
                              test_out.continues
                              @ prepend_exits (test_prefix @ [ matched ]) guard_out.continues
                              @ prepend_exits test_prefix merged.continues;
                            cancels =
                              test_out.cancels
                              @ prepend_exits (test_prefix @ [ matched ]) guard_out.cancels
                              @ prepend_exits test_prefix merged.cancels;
                          } ))))
      in
      lower_cases store cases

and eval_compared_measure (ctx : context) (store : Store.t) (compared : Mir.compared) :
    Logic.term option =
  let _, out = lower_statements ctx store compared.statements in
  match out.fallthrough with
  | None -> None
  | Some (_, after_store) ->
      let _, left = read_operand ctx after_store compared.left in
      let _, right = read_operand ctx after_store compared.right in
      Termination.make_compared_measure compared.comparison left right

and lower_while (ctx : context) (store : Store.t) ~(loop : Mir.loop) ~(condition : Mir.block)
    ~(body : Mir.block) ~(failed : Mir.statement list) ~(compared : Mir.compared option) :
    Vc.block * outcome =
  let env = Theory.env ctx.theory in
  let loop_location = Env.locate env ctx.source loop.origin in
  let invariants = extract_loop_invariants loop in
  let decreases = extract_loop_decreases loop in
  let allows_forever =
    match ctx.termination with
    | Some termination -> Termination.allows_run_forever termination
    | None -> false
  in
  let entry_inv_vc = assert_loop_invariants ctx store On_entry invariants in
  let modified_keys =
    collect_modified_keys ctx store [ condition; body; { statements = failed; value = None } ]
  in
  let havoc_vc, loop_store =
    Store.havoc_locals ctx.theory ~is_update_step:ctx.is_update_step store modified_keys
  in
  let assume_inv_vc = assume_loop_invariants ctx loop_store invariants in
  let cond_vc, cond_out = lower_block ctx loop_store condition in
  match cond_out.value with
  | None -> (entry_inv_vc @ havoc_vc @ assume_inv_vc @ Vc.scope cond_vc, terminated)
  | Some (_, after_cond, cond_term) -> (
      let head_measure_vc, head_measures =
        match decreases with
        | Some formulas ->
            let vc, terms = eval_loop_measures ctx after_cond formulas in
            (vc, Some (`Explicit (formulas, terms)))
        | None when allows_forever -> ([], None)
        | None -> (
            match Option.bind compared (eval_compared_measure ctx loop_store) with
            | Some term -> ([], Some (`Compared (Option.get compared, term)))
            | None -> ([], None))
      in
      let check_back_edge (next_store : Store.t) =
        let inv_vc = assert_loop_invariants ctx next_store After_iteration invariants in
        let term_vc =
          match head_measures with
          | Some (`Explicit (formulas, before_terms)) ->
              let m_vc, after_terms = eval_loop_measures ctx next_store formulas in
              m_vc
              @ Vc.assert_check
                  (Vc.make_check loop_location Loop_measure_may_not_decrease
                     (Logic.decreases_lexicographically before_terms after_terms))
          | Some (`Compared (cmp, before_term)) -> (
              match eval_compared_measure ctx next_store cmp with
              | Some after_term ->
                  Vc.assert_check
                    (Vc.make_check loop_location Loop_measure_may_not_decrease
                       (Logic.decreases_lexicographically [ before_term ] [ after_term ]))
              | None -> [])
          | None -> (
              if allows_forever then []
              else
                match ctx.termination with
                | Some termination when Termination.ruled_out_run_forever termination <> [] ->
                    List.concat_map
                      (fun (cond, quotes) ->
                        Vc.assert_check
                          (Vc.make_check loop_location
                             (Unmeasured_loop_where_ruled_out { condition = quotes })
                             (Logic.not_ cond)))
                      (Termination.ruled_out_run_forever termination)
                | _ ->
                    Vc.assert_check
                      (Vc.make_check loop_location Loop_measure_may_not_decrease
                         (Logic.Boolean false)))
        in
        inv_vc @ term_vc
      in
      let body_ctx = { ctx with on_continue = Some check_back_edge } in
      let body_vc, body_out = lower_statements body_ctx after_cond body.statements in
      let fallthrough_vc =
        match body_out.fallthrough with
        | Some (_, next_store) -> check_back_edge next_store
        | None -> []
      in
      let failed_vc, failed_out = lower_statements ctx after_cond failed in
      let normal_exit =
        match failed_out.fallthrough with
        | Some (fail_prefix, after_failed) ->
            [ (Logic.conjunction (Logic.not_ cond_term :: fail_prefix), after_failed) ]
        | None -> []
      in
      let break_exits =
        List.map
          (fun ({ path; store = break_store } : exit) ->
            (Logic.conjunction (cond_term :: path), break_store))
          body_out.breaks
      in
      let all_exits = normal_exit @ break_exits in
      let exit_guard = Logic.disjunction (List.map fst all_exits) in
      let iteration_vc, normal_vc =
        if body_out.breaks = [] then
          ( Vc.scope (Vc.guard cond_term @ head_measure_vc @ body_vc @ fallthrough_vc),
            Vc.scope (Vc.guard (Logic.not_ cond_term) @ failed_vc) )
        else
          ( Vc.branch
              [
                { guard = cond_term; body = head_measure_vc @ body_vc @ Vc.scope fallthrough_vc };
                { guard = Logic.not_ cond_term; body = failed_vc };
              ],
            [] )
      in
      let prefix_vc =
        entry_inv_vc @ havoc_vc @ assume_inv_vc @ cond_vc @ iteration_vc @ normal_vc
      in
      match merge_exit_stores all_exits with
      | None -> (prefix_vc, { terminated with cancels = body_out.cancels })
      | Some post_store ->
          ( prefix_vc @ Vc.guard exit_guard,
            {
              fallthrough = Some ([ exit_guard ], post_store);
              breaks = [];
              continues = [];
              cancels = body_out.cancels;
            } ))

and lower_for (ctx : context) (store : Store.t) ~(loop : Mir.loop) ~(iteration : Mir.iteration)
    ~(part : Mir.local) ~(elements : Mir.elements option) ~(bindings : Mir.block)
    ~(body : Mir.block) : Vc.block * outcome =
  let env = Theory.env ctx.theory in
  let symbols = Theory.symbols ctx.theory in
  let loop_location = Env.locate env ctx.source loop.origin in
  let invariants = extract_loop_invariants loop in
  let decreases = extract_loop_decreases loop in
  let allows_forever =
    match ctx.termination with
    | Some termination -> Termination.allows_run_forever termination
    | None -> false
  in
  let part_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(part).type_ in
  let part_key = Locals.make_key ctx.infos part in
  let visited_element_ty =
    match elements with
    | Some { collection; _ } ->
        Encoding.find_sequence_element env ctx.substitution
          (Encoding.compute_place_type env ctx.substitution ctx.infos collection)
    | None -> part_ty
  in
  let visited_ty = Encoding.make_sequence_type visited_element_ty in
  let visited_sort = Encoding.sort_of visited_ty in
  let seq_len term = Sequences.make_length ctx.theory visited_element_ty term in
  let empty_visited = Logic.Symbol (Symbols.fresh symbols "visited.empty" visited_sort) in
  let entry_visited_vc = Vc.assume (Logic.equal (seq_len empty_visited) (Logic.int 0)) in
  let modified_keys =
    let extra =
      match iteration with
      | Pull { cursor; _ } ->
          List.filter_map
            (fun (_, (resolved : Mir.place)) ->
              match resolved.root with
              | Local local -> Some (Locals.make_key ctx.infos local)
              | Constant _ | Literal _ -> None)
            (resolve_aliases ctx store cursor)
      | _ -> []
    in
    (part_key :: extra) @ collect_modified_keys ctx store [ bindings; body ]
  in
  let havoc_vc, loop_store =
    Store.havoc_locals ctx.theory ~is_update_step:ctx.is_update_step store modified_keys
  in
  let head_visited = Logic.Symbol (Symbols.fresh symbols "visited.head" visited_sort) in
  let head_len = seq_len head_visited in
  let loop_store = Store.with_visited loop_store (Some head_visited) in
  let find_collection_model read_store =
    match elements with
    | Some { collection; _ } -> (
        try
          let col_ty = Encoding.compute_place_type env ctx.substitution ctx.infos collection in
          let _, col_term = read_place ctx read_store collection in
          Sequences.model_of ctx.theory col_ty col_term
        with Env.Unsupported _ -> None)
    | None -> None
  in
  let bind_lent_element ?at_index iter_store =
    match elements with
    | Some { element = Lent_by_call lent_local; _ } ->
        let lent_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(lent_local).type_ in
        let lent_key = Locals.make_key ctx.infos lent_local in
        let lent_term =
          match (at_index, find_collection_model iter_store) with
          | Some idx, Some (elem_ty, col_model) ->
              Sequences.make_at ctx.theory elem_ty col_model idx
          | _ -> Logic.Symbol (Symbols.fresh symbols "loop.element" (Encoding.sort_of lent_ty))
        in
        let valid = Theory.make_validity ctx.theory lent_ty lent_term in
        ( Vc.assume valid,
          Store.note_valid (Store.bind iter_store lent_key lent_ty lent_term) lent_ty lent_term )
    | _ -> ([], iter_store)
  in
  let make_back_edge ~appended_item ~advance_for_invariants ~advance_for_decreases head_measures
      (next_store : Store.t) =
    let next_visited = Logic.Symbol (Symbols.fresh symbols "visited.next" visited_sort) in
    let step_visited_vc =
      match appended_item with
      | Some item ->
          Vc.assume_all
            (Sequences.make_append_axioms ctx.theory visited_element_ty head_visited next_visited
               item)
      | None -> Vc.assume (Logic.equal (seq_len next_visited) (Logic.add head_len (Logic.int 1)))
    in
    let next_store = Store.with_visited next_store (Some next_visited) in
    let inv_store = advance_for_invariants next_store in
    let inv_vc = assert_loop_invariants ctx inv_store After_iteration invariants in
    let term_vc =
      match head_measures with
      | Some (`Explicit (formulas, before_terms)) ->
          let dec_guard, dec_store = advance_for_decreases next_store in
          let m_vc, after_terms = eval_loop_measures ctx dec_store formulas in
          Vc.scope
            (Vc.guard dec_guard @ m_vc
            @ Vc.assert_check
                (Vc.make_check loop_location Loop_measure_may_not_decrease
                   (Logic.decreases_lexicographically before_terms after_terms)))
      | Some `Unmeasured -> (
          if allows_forever then []
          else
            match ctx.termination with
            | Some termination when Termination.ruled_out_run_forever termination <> [] ->
                List.concat_map
                  (fun (cond, quotes) ->
                    Vc.assert_check
                      (Vc.make_check loop_location
                         (Unmeasured_loop_where_ruled_out { condition = quotes })
                         (Logic.not_ cond)))
                  (Termination.ruled_out_run_forever termination)
            | _ ->
                Vc.assert_check
                  (Vc.make_check loop_location Loop_measure_may_not_decrease (Logic.Boolean false)))
      | None -> []
    in
    step_visited_vc @ inv_vc @ term_vc
  in
  match iteration with
  | Range { start; stop; inclusive } when Option.is_some loop.quantified ->
      let { Mir.quantifier; decides } = Option.get loop.quantified in
      let count_vc, after_count, stop_term =
        match elements with
        | Some { count; _ } -> (
            let c_vc, c_out = lower_block ctx store count in
            match c_out.value with
            | Some (_, s, t) -> (c_vc, s, t)
            | None ->
                let s_vc, s_term = read_operand ctx store stop in
                (c_vc @ s_vc, store, s_term))
        | None ->
            let s_vc, s_term = read_operand ctx store stop in
            (s_vc, store, s_term)
      in
      let start_vc, start_term = read_operand ctx after_count start in
      let total_count =
        Logic.at_least_zero
          (if inclusive then Logic.add (Logic.subtract stop_term start_term) (Logic.int 1)
           else Logic.subtract stop_term start_term)
      in
      let check_idx = Logic.Symbol (Symbols.fresh symbols "q_check" Logic.Int) in
      let check_in_bounds = Logic.(less_equal (int 0) check_idx &&& less check_idx total_count) in
      let check_part = Logic.add start_term check_idx in
      let check_store =
        Store.note_valid (Store.bind after_count part_key part_ty check_part) part_ty check_part
      in
      let check_lent_vc, check_store = bind_lent_element ~at_index:check_idx check_store in
      let check_bind_vc, check_bind_out = lower_statements ctx check_store bindings.statements in
      let check_body_vc =
        match check_bind_out.fallthrough with
        | Some (_, after_bind) -> fst (lower_statements ctx after_bind body.statements)
        | None -> []
      in
      let check_vc =
        Vc.scope
          (Vc.guard check_in_bounds
          @ Vc.assume (Encoding.make_in_range part_ty check_part)
          @ check_lent_vc @ check_bind_vc @ check_body_vc)
      in
      let q_var = Symbols.fresh_name symbols "q_idx" in
      let q = Logic.Symbol q_var in
      let q_in_bounds = Logic.(less_equal (int 0) q &&& less q total_count) in
      let q_part = Logic.add start_term q in
      let q_store =
        Store.note_valid (Store.bind after_count part_key part_ty q_part) part_ty q_part
      in
      let _, q_store = bind_lent_element ~at_index:q q_store in
      let q_bind_vc, q_bind_out = lower_statements ctx q_store bindings.statements in
      let decides_key = Locals.make_key ctx.infos decides in
      let decides_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(decides).type_ in
      let q_body_vc, holds =
        match q_bind_out.fallthrough with
        | Some (_, q_after_bind) ->
            let b_vc, q_body_out = lower_statements ctx q_after_bind body.statements in
            let holds_term =
              match q_body_out.fallthrough with
              | Some (_, q_after_body) ->
                  Option.value
                    (Locals.find_opt decides_key q_after_body.locals)
                    ~default:(Logic.Boolean (quantifier = Forall))
              | None -> Logic.Boolean (quantifier = Forall)
            in
            (b_vc, holds_term)
        | None -> ([], Logic.Boolean (quantifier = Forall))
      in
      let rec collect_vc_assumes = function
        | [] -> []
        | Vc.Assume f :: rest -> f :: collect_vc_assumes rest
        | Vc.Guard _ :: rest | Vc.Assert _ :: rest -> collect_vc_assumes rest
        | Vc.Scope inner :: rest -> collect_vc_assumes inner @ collect_vc_assumes rest
        | Vc.Branch arms :: rest ->
            List.map
              (fun (arm : Vc.arm) ->
                Logic.( ==> ) arm.guard (Logic.conjunction (collect_vc_assumes arm.body)))
              arms
            @ collect_vc_assumes rest
      in
      let lifted_q_assumes =
        List.map
          (fun fact ->
            if not (Logic.mentions [ q_var ] fact) then fact
            else
              let trigger =
                match fact with
                | Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) ->
                    [ Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args) ]
                | _ -> []
              in
              Logic.forall ~trigger ([ (q_var, Logic.Int) ], Logic.( ==> ) q_in_bounds fact))
          (collect_vc_assumes (q_bind_vc @ q_body_vc))
      in
      let result_term =
        match quantifier with
        | Forall -> Logic.forall ([ (q_var, Logic.Int) ], Logic.( ==> ) q_in_bounds holds)
        | Exists -> Logic.Exists ([ (q_var, Logic.Int) ], Logic.( &&& ) q_in_bounds holds)
      in
      let post_store = Store.bind after_count decides_key decides_ty result_term in
      (count_vc @ start_vc @ check_vc @ Vc.assume_all lifted_q_assumes, continue_with post_store)
  | Range { start; stop; inclusive } ->
      let count_vc, after_count, stop_term =
        match elements with
        | Some { count; _ } -> (
            let c_vc, c_out = lower_block ctx store count in
            match c_out.value with
            | Some (_, s, t) -> (c_vc, s, t)
            | None ->
                let s_vc, s_term = read_operand ctx store stop in
                (c_vc @ s_vc, store, s_term))
        | None ->
            let s_vc, s_term = read_operand ctx store stop in
            (s_vc, store, s_term)
      in
      let start_vc, start_term = read_operand ctx after_count start in
      let total_count =
        Logic.at_least_zero
          (if inclusive then Logic.add (Logic.subtract stop_term start_term) (Logic.int 1)
           else Logic.subtract stop_term start_term)
      in
      let bind_range_index base_store idx =
        let current_part = Logic.add start_term idx in
        let s =
          Store.note_valid
            (Store.bind base_store part_key part_ty current_part)
            part_ty current_part
        in
        if elements <> None then s
        else
          let _, b_out = lower_statements ctx s bindings.statements in
          match b_out.fallthrough with Some (_, after_b) -> after_b | None -> s
      in
      let entry_store_with_visited =
        bind_range_index (Store.with_visited after_count (Some empty_visited)) (Logic.int 0)
      in
      let entry_inv_vc = assert_loop_invariants ctx entry_store_with_visited On_entry invariants in
      let visited_bounds_vc =
        let range_fact = Logic.(less_equal (int 0) head_len &&& less_equal head_len total_count) in
        let prefix_facts =
          match find_collection_model loop_store with
          | Some (elem_ty, col_model) ->
              [
                Logic.equal head_visited
                  (Sequences.make_range ctx.theory elem_ty col_model (Logic.int 0) head_len);
              ]
          | None ->
              let idx_var = Symbols.make_variable "range.visited" in
              let idx = Logic.Symbol idx_var in
              [
                Logic.forall
                  ~trigger:[ Sequences.make_at ctx.theory visited_element_ty head_visited idx ]
                  ( [ (idx_var, Logic.Int) ],
                    Logic.(
                      less_equal (int 0) idx
                      &&& less idx head_len
                      ==> equal
                            (Sequences.make_at ctx.theory visited_element_ty head_visited idx)
                            (add start_term idx)) );
              ]
        in
        Vc.assume_all (range_fact :: prefix_facts)
      in
      let loop_store_for_inv = bind_range_index loop_store head_len in
      let assume_inv_vc = assume_loop_invariants ctx loop_store_for_inv invariants in
      let has_more = Logic.less head_len total_count in
      let current_part = Logic.add start_term head_len in
      let iter_store =
        Store.note_valid (Store.bind loop_store part_key part_ty current_part) part_ty current_part
      in
      let lent_vc, iter_store = bind_lent_element ~at_index:head_len iter_store in
      let appended_item =
        match find_collection_model loop_store with
        | Some (elem_ty, col_model) ->
            Some (Sequences.make_at ctx.theory elem_ty col_model head_len)
        | None -> Some current_part
      in
      let advance_for_invariants next_store =
        bind_range_index next_store (Logic.add head_len (Logic.int 1))
      in
      let advance_for_decreases next_store =
        let next_idx = Logic.add head_len (Logic.int 1) in
        let has_next = Logic.less next_idx total_count in
        let next_part = Logic.add start_term next_idx in
        let next_store =
          Store.note_valid (Store.bind next_store part_key part_ty next_part) part_ty next_part
        in
        let _, next_store = bind_lent_element ~at_index:next_idx next_store in
        let _, bind_out = lower_statements ctx next_store bindings.statements in
        match bind_out.fallthrough with
        | Some (_, after_next_bind) -> (has_next, after_next_bind)
        | None -> (has_next, next_store)
      in
      let bind_vc, bind_out = lower_statements ctx iter_store bindings.statements in
      let body_vc, body_out, head_measure_vc, fallthrough_vc =
        match bind_out.fallthrough with
        | None -> (bind_vc, bind_out, [], [])
        | Some (bind_prefix, after_bind) ->
            let hm_vc, head_measures =
              match decreases with
              | Some formulas ->
                  let vc, terms = eval_loop_measures ctx after_bind formulas in
                  (vc, Some (`Explicit (formulas, terms)))
              | None -> ([], None)
            in
            let check_back_edge =
              make_back_edge ~appended_item ~advance_for_invariants ~advance_for_decreases
                head_measures
            in
            let body_ctx = { ctx with on_continue = Some check_back_edge } in
            let b_vc, b_out = lower_statements body_ctx after_bind body.statements in
            let ft_vc =
              match b_out.fallthrough with
              | Some (_, next_store) -> check_back_edge next_store
              | None -> []
            in
            ( bind_vc @ b_vc,
              {
                fallthrough =
                  Option.map (fun (p, s) -> (prepend_path bind_prefix p, s)) b_out.fallthrough;
                breaks = bind_out.breaks @ prepend_exits bind_prefix b_out.breaks;
                continues = [];
                cancels = bind_out.cancels @ prepend_exits bind_prefix b_out.cancels;
              },
              hm_vc,
              ft_vc )
      in
      let iter_vc =
        if body_out.breaks = [] then
          Vc.scope
            (Vc.guard has_more
            @ Vc.assume (Encoding.make_in_range part_ty current_part)
            @ lent_vc @ head_measure_vc @ body_vc @ fallthrough_vc)
        else
          Vc.branch
            [
              {
                guard = has_more;
                body =
                  Vc.assume (Encoding.make_in_range part_ty current_part)
                  @ lent_vc @ head_measure_vc @ body_vc @ Vc.scope fallthrough_vc;
              };
              { guard = Logic.not_ has_more; body = [] };
            ]
      in
      let normal_exit = [ (Logic.not_ has_more, Store.with_visited loop_store store.visited) ] in
      let break_exits =
        List.map
          (fun ({ path; store = break_store } : exit) ->
            (Logic.conjunction (has_more :: path), Store.with_visited break_store store.visited))
          body_out.breaks
      in
      let all_exits = normal_exit @ break_exits in
      let exit_guard = Logic.disjunction (List.map fst all_exits) in
      let prefix_vc =
        count_vc @ start_vc @ entry_visited_vc @ entry_inv_vc @ havoc_vc @ visited_bounds_vc
        @ assume_inv_vc @ iter_vc
      in
      let post_store = Option.get (merge_exit_stores all_exits) in
      ( prefix_vc @ Vc.guard exit_guard,
        {
          fallthrough = Some ([ exit_guard ], post_store);
          breaks = [];
          continues = [];
          cancels = body_out.cancels;
        } )
  | Pull { cursor; next; next_origin } ->
      let formula_mentions_visited (formula : Mir.formula) =
        let mentions = ref false in
        Mir.iter_formula
          (fun (statement : Mir.statement) ->
            match statement.kind with
            | Basic (Assign { value = Specification Visited; _ }) -> mentions := true
            | _ -> ())
          formula;
        !mentions
      in
      let loop_mentions_visited =
        List.exists
          (function
            | Mir.Invariant formula -> formula_mentions_visited formula
            | Mir.Decreases formulas -> List.exists formula_mentions_visited formulas
            | Mir.Cost _ -> false)
          loop.clauses
      in
      let entry_store_with_visited = Store.with_visited store (Some empty_visited) in
      let entry_inv_vc = assert_loop_invariants ctx entry_store_with_visited On_entry invariants in
      let cursor_ty = Encoding.compute_place_type env ctx.substitution ctx.infos cursor in
      let option_ty =
        Types.Named { path = Well_known.make_path Option; arguments = [ Types.Type part_ty ] }
      in
      let cursor_model_reader =
        if not loop_mentions_visited then None
        else
          let model_trait : Types.trait_reference =
            { trait = Well_known.make_path Model; trait_arguments = []; associated = [] }
          in
          match Encoding.find_impl env model_trait cursor_ty with
          | Some _ ->
              let model_target : Mir.operand Core.target =
                Core.Trait_method
                  {
                    trait = model_trait;
                    name = "model";
                    receiver = Instance Read;
                    evidence = Bound;
                    self_type = cursor_ty;
                    instantiation = { type_arguments = []; capability_arguments = [] };
                  }
              in
              let model_callee =
                Callee.resolve env ctx.substitution model_target ~lends:None
                  ~uses:Types.no_capabilities
              in
              Some
                (fun read_store ->
                  let c_vc, c_term = read_place ctx read_store cursor in
                  let passed_c : Calls.passed =
                    {
                      position = 0;
                      mode = Language.Mode.Read;
                      passed_place = None;
                      is_step_self = false;
                      type_ = cursor_ty;
                      term = c_term;
                    }
                  in
                  let m_vc, _, model_term =
                    Calls.apply ctx.theory ~source:ctx.source ~substitution:ctx.substitution
                      ~is_ghost:true read_store ~origin:next_origin ~result_type:visited_ty
                      model_callee [ passed_c ]
                  in
                  (c_vc @ m_vc, model_term))
          | None -> None
      in
      let init_model_vc, head_model_vc, cursor_model_info =
        match cursor_model_reader with
        | Some read_model ->
            let init_vc, init_model = read_model store in
            let head_vc, head_model = read_model loop_store in
            let init_len = seq_len init_model in
            let head_model_len = seq_len head_model in
            let idx_var = Symbols.make_variable "cursor.visited" in
            let idx = Logic.Symbol idx_var in
            let prefix_eq =
              Logic.forall
                ~trigger:[ Sequences.make_at ctx.theory visited_element_ty head_visited idx ]
                ( [ (idx_var, Logic.Int) ],
                  Logic.(
                    less_equal (int 0) idx
                    &&& less idx head_len
                    ==> equal
                          (Sequences.make_at ctx.theory visited_element_ty head_visited idx)
                          (Sequences.make_at ctx.theory visited_element_ty init_model idx)) )
            in
            let bounds =
              [
                Logic.(less_equal (int 0) head_len &&& less_equal head_len init_len);
                Logic.equal (Logic.add head_len head_model_len) init_len;
                prefix_eq;
                Logic.(
                  less head_len init_len
                  ==> equal
                        (Sequences.make_at ctx.theory visited_element_ty head_model (int 0))
                        (Sequences.make_at ctx.theory visited_element_ty init_model head_len));
              ]
            in
            (init_vc, head_vc @ Vc.assume_all bounds, Some (read_model, init_model, head_model))
        | None -> ([], [], None)
      in
      let visited_bounds_vc = Vc.assume (Logic.less_equal (Logic.int 0) head_len) in
      let assume_inv_vc = assume_loop_invariants ctx loop_store invariants in
      let pre_next_measure_vc, pre_next_measures =
        match decreases with
        | Some formulas ->
            let vc, terms = eval_loop_measures ctx loop_store formulas in
            (vc, Some (`Explicit (formulas, terms)))
        | None -> ([], Some `Unmeasured)
      in
      let next_callee =
        Callee.resolve env ctx.substitution next.target ~lends:None ~uses:next.uses
      in
      let cursor_vc, cursor_term = read_place ctx loop_store cursor in
      let passed_cursor : Calls.passed =
        {
          position = 0;
          mode = Language.Mode.Mut;
          passed_place = Some (make_passed_place ctx ~marks_changed:false cursor);
          is_step_self = false;
          type_ = cursor_ty;
          term = cursor_term;
        }
      in
      let next_vc, after_next, option_term =
        Calls.apply ctx.theory ~source:ctx.source ~substitution:ctx.substitution
          ~is_ghost:ctx.is_ghost loop_store ~origin:next_origin ~result_type:option_ty next_callee
          [ passed_cursor ]
      in
      let has_more =
        Logic.Is (Encoding.make_constructor_symbol option_ty (Some "Some"), option_term)
      in
      let some_field =
        match Encoding.find_constructors env option_ty with
        | Some shape -> (
            match List.assoc_opt (Some "Some") shape with
            | Some ((field, _) :: _) -> field
            | _ -> "value")
        | None -> "value"
      in
      let pulled_part = Encoding.select_field env option_ty (Some "Some") some_field option_term in
      let after_next_model_vc =
        match cursor_model_info with
        | Some (read_model, init_model, head_model) ->
            let order_check_vc =
              let after_vc, after_model = read_model after_next in
              let head_m_len = seq_len head_model in
              let after_m_len = seq_len after_model in
              let check_idx = Symbols.fresh_name symbols "cursor.order" in
              let ci = Logic.Symbol check_idx in
              let tail_matches =
                Logic.forall
                  ( [ (check_idx, Logic.Int) ],
                    Logic.(
                      less_equal (int 0) ci
                      &&& less ci after_m_len
                      ==> equal
                            (Sequences.make_at ctx.theory visited_element_ty after_model ci)
                            (Sequences.make_at ctx.theory visited_element_ty head_model
                               (add ci (int 1)))) )
              in
              let in_order_on_some =
                Logic.(
                  has_more
                  ==> (less (int 0) head_m_len
                      &&& equal pulled_part
                            (Sequences.make_at ctx.theory visited_element_ty head_model (int 0))
                      &&& equal (add after_m_len (int 1)) head_m_len
                      &&& tail_matches))
              in
              let empty_on_none = Logic.(not_ has_more ==> equal head_m_len (int 0)) in
              Vc.scope
                (after_vc
                @ Vc.assert_check
                    (Vc.make_check loop_location Visited_out_of_order
                       (Logic.( &&& ) in_order_on_some empty_on_none)))
            in
            let idx_var = Symbols.make_variable "cursor.done" in
            let idx = Logic.Symbol idx_var in
            let done_eq =
              Logic.forall
                ~trigger:[ Sequences.make_at ctx.theory visited_element_ty init_model idx ]
                ( [ (idx_var, Logic.Int) ],
                  Logic.(
                    not_ has_more
                    &&& less_equal (int 0) idx
                    &&& less idx (seq_len init_model)
                    ==> equal
                          (Sequences.make_at ctx.theory visited_element_ty head_visited idx)
                          (Sequences.make_at ctx.theory visited_element_ty init_model idx)) )
            in
            order_check_vc
            @ Vc.assume_all
                [ Logic.(not_ has_more ==> equal (seq_len head_model) (int 0)); done_eq ]
        | None -> []
      in
      let iter_store = Store.bind after_next part_key part_ty pulled_part in
      let lent_vc, iter_store = bind_lent_element iter_store in
      let bind_vc, bind_out = lower_statements ctx iter_store bindings.statements in
      let body_vc, body_out, fallthrough_vc =
        match bind_out.fallthrough with
        | None -> (bind_vc, bind_out, [])
        | Some (bind_prefix, after_bind) ->
            let check_back_edge =
              make_back_edge ~appended_item:(Some pulled_part) ~advance_for_invariants:Fun.id
                ~advance_for_decreases:(fun next_store -> (Logic.Boolean true, next_store))
                pre_next_measures
            in
            let body_ctx = { ctx with on_continue = Some check_back_edge } in
            let b_vc, b_out = lower_statements body_ctx after_bind body.statements in
            let ft_vc =
              match b_out.fallthrough with
              | Some (_, next_store) -> check_back_edge next_store
              | None -> []
            in
            ( bind_vc @ b_vc,
              {
                fallthrough =
                  Option.map (fun (p, s) -> (prepend_path bind_prefix p, s)) b_out.fallthrough;
                breaks = bind_out.breaks @ prepend_exits bind_prefix b_out.breaks;
                continues = [];
                cancels = bind_out.cancels @ prepend_exits bind_prefix b_out.cancels;
              },
              ft_vc )
      in
      let iter_vc =
        if body_out.breaks = [] then
          Vc.scope (Vc.guard has_more @ lent_vc @ body_vc @ fallthrough_vc)
        else
          Vc.branch
            [
              { guard = has_more; body = lent_vc @ body_vc @ Vc.scope fallthrough_vc };
              { guard = Logic.not_ has_more; body = [] };
            ]
      in
      let normal_exit = [ (Logic.not_ has_more, Store.with_visited after_next store.visited) ] in
      let break_exits =
        List.map
          (fun ({ path; store = break_store } : exit) ->
            (Logic.conjunction (has_more :: path), Store.with_visited break_store store.visited))
          body_out.breaks
      in
      let all_exits = normal_exit @ break_exits in
      let exit_guard = Logic.disjunction (List.map fst all_exits) in
      let prefix_vc =
        init_model_vc @ entry_visited_vc @ entry_inv_vc @ havoc_vc @ visited_bounds_vc
        @ head_model_vc @ assume_inv_vc @ pre_next_measure_vc @ cursor_vc @ next_vc
        @ after_next_model_vc @ iter_vc
      in
      let post_store = Option.get (merge_exit_stores all_exits) in
      ( prefix_vc @ Vc.guard exit_guard,
        {
          fallthrough = Some ([ exit_guard ], post_store);
          breaks = [];
          continues = [];
          cancels = body_out.cancels;
        } )

and eval_yielded (ctx : context) (store : Store.t) (yielded : Mir.yielded) :
    Vc.block * Logic.term * (Store.t -> Logic.term -> Vc.block * Store.t) option =
  let env = Theory.env ctx.theory in
  match yielded with
  | Part operand ->
      let vc, term = read_operand ctx store operand in
      let write_back =
        match operand with
        | Borrow { place; _ } | Use { place; _ } | Take { place; _ } ->
            Some (fun end_store final_val -> write_place ctx end_store place final_val)
        | Immediate _ -> None
      in
      (vc, term, write_back)
  | Built { variant; fields; type_ } ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      let fields_vc, field_terms, field_wbs =
        List.fold_left
          (fun (vc, acc, wbs) (name, sub) ->
            let v, t, wb = eval_yielded ctx store sub in
            (vc @ v, acc @ [ (name, t) ], wbs @ [ (name, wb) ]))
          ([], [], []) fields
      in
      let built =
        match Encoding.find_constructors env ty with
        | Some shape ->
            let shaped = Option.value (List.assoc_opt variant shape) ~default:[] in
            let args =
              List.map
                (fun (name, _) ->
                  match List.assoc_opt name field_terms with
                  | Some t -> t
                  | None ->
                      Env.raise_bug "a yielded construction of %s without field %s" (Types.show ty)
                        name)
                shaped
            in
            Logic.Apply (Encoding.make_constructor_symbol ty variant, args)
        | None ->
            Logic.Symbol (Symbols.fresh (Theory.symbols ctx.theory) "yielded" (Encoding.sort_of ty))
      in
      let write_backs =
        List.filter_map
          (fun (name, sub_wb) ->
            Option.map
              (fun wb end_store final_val ->
                wb end_store (Encoding.select_field env ty variant name final_val))
              sub_wb)
          field_wbs
      in
      let write_back =
        match write_backs with
        | [] -> None
        | wbs ->
            Some
              (fun end_store final_val ->
                List.fold_left
                  (fun (vc, acc_store) wb ->
                    let w_vc, next_store = wb acc_store final_val in
                    (vc @ w_vc, next_store))
                  ([], end_store) wbs)
      in
      (fields_vc, built, write_back)

and havoc_provided_mut (ctx : context) (store : Store.t) : Vc.block * Store.t =
  if ctx.provided_mut = [] then ([], store)
  else
    let env = Theory.env ctx.theory in
    let symbols = Theory.symbols ctx.theory in
    List.fold_left
      (fun (vc, store) place ->
        let ty = Encoding.compute_place_type env ctx.substitution ctx.infos place in
        let fresh = Logic.Symbol (Symbols.fresh symbols "provided.mut" (Encoding.sort_of ty)) in
        let valid = Theory.make_validity ctx.theory ty fresh in
        let write_vc, store = write_place ctx store place fresh in
        (vc @ Vc.assume valid @ write_vc, Store.note_valid store ty fresh))
      ([], store) ctx.provided_mut

and extract_vc_relation ~return_marker (block : Vc.block) : Logic.term option =
  let rec walk hit_return assumes = function
    | [] -> if hit_return then Some (Logic.conjunction (List.rev assumes)) else None
    | Vc.Assume term :: rest ->
        if term = return_marker then walk true assumes rest
        else walk hit_return (term :: assumes) rest
    | Vc.Guard term :: rest -> walk hit_return (term :: assumes) rest
    | Vc.Assert _ :: rest -> walk hit_return assumes rest
    | Vc.Scope inner :: rest -> (
        match walk false [] inner with
        | Some inner_rel -> (
            match walk hit_return assumes rest with
            | Some rest_rel -> Some (Logic.( &&& ) inner_rel rest_rel)
            | None -> Some (Logic.conjunction (List.rev assumes @ [ inner_rel ])))
        | None -> walk hit_return assumes rest)
    | Vc.Branch arms :: rest -> (
        let arm_rels =
          List.filter_map
            (fun (arm : Vc.arm) ->
              match walk false [] arm.body with
              | Some body_rel -> Some (Logic.( &&& ) arm.guard body_rel)
              | None -> None)
            arms
        in
        match (arm_rels, walk hit_return [] rest) with
        | [], None -> None
        | [], Some rest_rel -> Some (Logic.conjunction (List.rev assumes @ [ rest_rel ]))
        | rels, None -> Some (Logic.conjunction (List.rev assumes @ [ Logic.disjunction rels ]))
        | rels, Some rest_rel ->
            Some (Logic.conjunction (List.rev assumes @ [ Logic.disjunction rels; rest_rel ])))
  in
  walk false [] block

and make_callback_ensures_term (callee_term : Logic.term) (callee_sort : Logic.sort)
    (arg_modes_and_types : (Language.Mode.t * Types.ty * Logic.term * Logic.term option) list)
    (result_type : Types.ty) (result_term : Logic.term) =
  let interleaved_sorts, interleaved_terms =
    List.fold_right
      (fun (mode, ty, entry, exit_opt) (sorts, terms) ->
        let sort = Encoding.sort_of ty in
        match (mode, exit_opt) with
        | Language.Mode.Mut, Some exit_term -> (sort :: sort :: sorts, entry :: exit_term :: terms)
        | Language.Mode.Mut, None -> (sort :: sort :: sorts, entry :: entry :: terms)
        | (Read | Own), _ -> (sort :: sorts, entry :: terms))
      arg_modes_and_types ([], [])
  in
  let sorts, terms =
    if Types.equal result_type Types.unit then
      (callee_sort :: interleaved_sorts, callee_term :: interleaved_terms)
    else
      ( callee_sort :: (interleaved_sorts @ [ Encoding.sort_of result_type ]),
        callee_term :: (interleaved_terms @ [ result_term ]) )
  in
  Logic.Apply (Logic.Symbol.Callback_ensures sorts, terms)

and verify_lambda (ctx : context) ~body_index ~captures ~lam_ty ~lam_term ~cb_opt ~lam_origin :
    Vc.block =
  let env = Theory.env ctx.theory in
  let symbols = Theory.symbols ctx.theory in
  let location = Env.locate env ctx.source lam_origin in
  if body_index >= Array.length ctx.lambdas then
    Env.raise_unsupported location Unreadable_function_value;
  let lambda_body = ctx.lambdas.(body_index) in
  let lambda_uses, lambda_inputs, lambda_output =
    match lam_ty with
    | Types.Function { uses; inputs; output; _ } -> (uses, inputs, output)
    | _ -> (env.available, [], Option.value lambda_body.value_type ~default:Types.unit)
  in
  let lambda_theory = Theory.with_available ctx.theory lambda_uses in
  let lam_store =
    List.fold_left
      (fun acc (cap_local, cap_ty, cap_term, is_valid) ->
        let key = Locals.Core_local cap_local in
        let acc = Store.bind acc key cap_ty cap_term in
        if is_valid then Store.note_valid acc cap_ty cap_term else acc)
      Store.empty captures
  in
  let param_entries =
    List.mapi
      (fun index param_local ->
        let info = lambda_body.locals.(param_local) in
        let ty = Encoding.substitute_type env ctx.substitution info.type_ in
        let mode =
          match List.nth_opt lambda_inputs index with
          | Some (mode, _) -> mode
          | None -> ( match info.kind with Source { mode; _ } -> mode | _ -> Language.Mode.Read)
        in
        let key = Locals.make_key lambda_body.locals param_local in
        let sym = Symbols.fresh symbols "lam_param" (Encoding.sort_of ty) in
        let term = Logic.Symbol sym in
        (param_local, mode, key, ty, sym, term))
      lambda_body.parameters
  in
  let param_vc, lam_store =
    List.fold_left
      (fun (vc, acc) (_, _, key, ty, _, term) ->
        let valid = Theory.make_validity lambda_theory ty term in
        (vc @ Vc.assume valid, Store.note_valid (Store.bind acc key ty term) ty term))
      ([], lam_store) param_entries
  in
  let lam_store = Store.snapshot_old lam_store in
  let cb_req_vc =
    match cb_opt with
    | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback)) ->
        let base_ctx =
          Calls.bind_clauses_context lambda_theory clauses ~substitution:clause_sub
            ~entries:call_entries ~exits:call_entries ~result:None ()
        in
        let locals, types =
          List.fold_left
            (fun (locals, types) (cb_local, (_, _, _, ty, _, term)) ->
              let key = Locals.Core_local cb_local in
              (Locals.add key term locals, Locals.add key ty types))
            (base_ctx.locals, base_ctx.types)
            (List.combine
               (List.take (min (List.length cb.inputs) (List.length param_entries)) cb.inputs)
               (List.take (min (List.length cb.inputs) (List.length param_entries)) param_entries))
        in
        let req_ctx = { base_ctx with locals; types; old_locals = locals } in
        List.concat_map
          (fun (req : Mir.formula) ->
            let ev = Spec.eval req_ctx req in
            Vc.assume_all ev.assumptions @ Vc.assume ev.term)
          cb.requires
    | None -> []
  in
  let ret_paths = ref [] in
  let lam_on_return (exit_store : Store.t) returned return_origin =
    let ret_loc = Env.locate env ctx.source return_origin in
    let ret_term = Option.value returned ~default:(Logic.Apply (Logic.Symbol.Unit, [])) in
    let exit_muts =
      List.filter_map
        (fun (_, mode, key, ty, _, entry_term) ->
          if mode <> Language.Mode.Mut then None
          else
            let exit_term =
              Option.value (Locals.find_opt key exit_store.locals) ~default:entry_term
            in
            Some (key, ty, exit_term))
        param_entries
    in
    ret_paths := (exit_muts, ret_term) :: !ret_paths;
    let ret_valid_vc =
      if
        Theory.has_invariants lambda_theory lambda_output
        && not (Store.is_known_valid exit_store lambda_output ret_term)
      then
        let goal, assumes =
          Theory.make_validity_with_assumptions lambda_theory lambda_output ret_term
        in
        match goal with
        | Logic.Boolean true -> []
        | goal ->
            Vc.assume_all assumes
            @ Vc.assert_check
                (Vc.make_check ret_loc
                   (Invariant_may_fail { type_ = lambda_output; moment = Lambda_result })
                   goal)
      else []
    in
    let mut_valid_vc =
      List.concat_map
        (fun (_, mode, key, ty, _, _) ->
          if mode <> Language.Mode.Mut || not (Theory.has_invariants lambda_theory ty) then []
          else
            match Locals.find_opt key exit_store.locals with
            | Some term when not (Store.is_known_valid exit_store ty term) -> (
                let goal, assumes = Theory.make_validity_with_assumptions lambda_theory ty term in
                match goal with
                | Logic.Boolean true -> []
                | goal ->
                    Vc.assume_all assumes
                    @ Vc.assert_check
                        (Vc.make_check ret_loc
                           (Invariant_may_fail { type_ = ty; moment = Lambda_mut_parameter })
                           goal))
            | _ -> [])
        param_entries
    in
    let cb_ens_vc =
      match cb_opt with
      | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback)) ->
          let base_ctx =
            Calls.bind_clauses_context lambda_theory clauses ~substitution:clause_sub
              ~entries:call_entries ~exits:call_entries ~result:(Some ret_term) ()
          in
          let locals, old_locals, types =
            List.fold_left
              (fun (locals, old_locals, types) (cb_local, (_, _, key, ty, _, entry_term)) ->
                let cb_key = Locals.Core_local cb_local in
                let exit_term =
                  Option.value (Locals.find_opt key exit_store.locals) ~default:entry_term
                in
                ( Locals.add cb_key exit_term locals,
                  Locals.add cb_key entry_term old_locals,
                  Locals.add cb_key ty types ))
              (base_ctx.locals, base_ctx.old_locals, base_ctx.types)
              (List.combine
                 (List.take (min (List.length cb.inputs) (List.length param_entries)) cb.inputs)
                 (List.take (min (List.length cb.inputs) (List.length param_entries)) param_entries))
          in
          let ens_ctx = { base_ctx with locals; old_locals; types } in
          List.concat_map
            (fun (ens : Mir.formula) ->
              let ev = Spec.eval ens_ctx ens in
              Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
              @ Vc.assert_check
                  (Vc.make_check ~cited:(clauses.callee.key, ens.origin) ret_loc
                     (Lambda_promise { promise = Env.quote clauses.callee ens.origin })
                     ev.term))
            cb.ensures
      | None -> []
    in
    ret_valid_vc @ mut_valid_vc @ cb_ens_vc
  in
  let lam_ctx =
    {
      ctx with
      theory = lambda_theory;
      is_update_step = false;
      termination = None;
      infos = lambda_body.locals;
      provided_mut = [];
      on_return = lam_on_return;
      on_yield = None;
      on_continue = None;
    }
  in
  let lam_body_vc, _ = lower_statements lam_ctx lam_store lambda_body.code.statements in
  let relation_vc =
    let q_params =
      List.mapi
        (fun idx (_, mode, key, ty, _, _) ->
          let var = Symbols.fresh_name symbols ("lam_in_" ^ string_of_int idx) in
          (mode, key, ty, var, Logic.Symbol var))
        param_entries
    in
    let q_mut_outs =
      List.filter_map
        (fun (mode, key, ty, _, _) ->
          if mode <> Language.Mode.Mut then None
          else
            let var = Symbols.fresh_name symbols "lam_mut_out" in
            Some (key, ty, var, Logic.Symbol var))
        q_params
    in
    let q_res_var = Symbols.fresh_name symbols "lam_res" in
    let q_res_term = Logic.Symbol q_res_var in
    let decls_before = List.length (Symbols.list_declarations symbols) in
    let rel_store =
      List.fold_left
        (fun acc (cap_local, cap_ty, cap_term, is_valid) ->
          let key = Locals.Core_local cap_local in
          let acc = Store.bind acc key cap_ty cap_term in
          if is_valid then Store.note_valid acc cap_ty cap_term else acc)
        Store.empty captures
    in
    let rel_store =
      List.fold_left
        (fun acc (_, key, ty, _, term) -> Store.note_valid (Store.bind acc key ty term) ty term)
        rel_store q_params
    in
    let rel_store = Store.snapshot_old rel_store in
    let return_marker = Logic.Symbol (Symbols.fresh_name symbols "lam_return_marker") in
    let rel_on_return (exit_store : Store.t) returned _ =
      let ret_term = Option.value returned ~default:(Logic.Apply (Logic.Symbol.Unit, [])) in
      let mut_eqs =
        List.map
          (fun (key, _, _, out_term) ->
            let actual = Option.value (Locals.find_opt key exit_store.locals) ~default:out_term in
            Logic.equal out_term actual)
          q_mut_outs
      in
      let res_eq =
        if Types.equal lambda_output Types.unit then [] else [ Logic.equal q_res_term ret_term ]
      in
      Vc.assume return_marker @ Vc.assume (Logic.conjunction (mut_eqs @ res_eq))
    in
    let rel_ctx = { lam_ctx with on_return = rel_on_return } in
    let rel_body_vc, _ = lower_statements rel_ctx rel_store lambda_body.code.statements in
    let new_decls =
      let all = Symbols.list_declarations symbols in
      List.drop decls_before all
    in
    let local_constants =
      List.filter_map
        (function Logic.Constant (sym, sort) -> Some (sym, sort) | _ -> None)
        new_decls
    in
    match extract_vc_relation ~return_marker rel_body_vc with
    | None -> []
    | Some raw_rel ->
        let renamed_locals =
          List.map
            (fun (sym, sort) -> (sym, Symbols.fresh_name symbols "lam_sk", sort))
            local_constants
        in
        let substituted_rel =
          if renamed_locals = [] then raw_rel
          else
            Logic.map_bottom_up
              (fun term ->
                match term with
                | Logic.Symbol sym -> (
                    match List.find_opt (fun (orig, _, _) -> orig = sym) renamed_locals with
                    | Some (_, replacement, _) -> Logic.Symbol replacement
                    | None -> term)
                | _ -> term)
              raw_rel
        in
        let closed_rel =
          match renamed_locals with
          | [] -> substituted_rel
          | locals ->
              Logic.Exists (List.map (fun (_, var, sort) -> (var, sort)) locals, substituted_rel)
        in
        let arg_specs =
          List.map
            (fun (mode, key, ty, _, in_term) ->
              let out_opt =
                List.find_map
                  (fun (m_key, _, _, out_term) -> if m_key = key then Some out_term else None)
                  q_mut_outs
              in
              (mode, ty, in_term, out_opt))
            q_params
        in
        let cb_ens_app =
          make_callback_ensures_term lam_term (Encoding.sort_of lam_ty) arg_specs lambda_output
            q_res_term
        in
        let all_binders =
          List.map (fun (_, _, ty, var, _) -> (var, Encoding.sort_of ty)) q_params
          @ List.map (fun (_, ty, var, _) -> (var, Encoding.sort_of ty)) q_mut_outs
          @
          if Types.equal lambda_output Types.unit then []
          else [ (q_res_var, Encoding.sort_of lambda_output) ]
        in
        let is_deterministic =
          renamed_locals = [] && Env.remove_panic lambda_uses = Types.no_capabilities
        in
        let cb_ens_axiom =
          let body =
            if is_deterministic then
              let valid_inputs =
                Logic.conjunction
                  (List.map
                     (fun (_, _, ty, _, t) -> Theory.make_validity lambda_theory ty t)
                     q_params)
              in
              Logic.(valid_inputs ==> equal cb_ens_app closed_rel)
            else Logic.( ==> ) cb_ens_app closed_rel
          in
          Logic.forall ~trigger:[ cb_ens_app ] (all_binders, body)
        in
        let apply_axioms =
          let has_mut = q_mut_outs <> [] in
          if has_mut || Env.remove_panic lambda_uses <> Types.no_capabilities then []
          else
            let in_sorts = List.map (fun (_, _, ty, _, _) -> Encoding.sort_of ty) q_params in
            let out_sort = Encoding.sort_of lambda_output in
            let applied =
              Logic.Apply
                ( Logic.Symbol.Apply (in_sorts @ [ out_sort ]),
                  lam_term :: List.map (fun (_, _, _, _, t) -> t) q_params )
            in
            let apply_binders =
              List.map (fun (_, _, ty, var, _) -> (var, Encoding.sort_of ty)) q_params
            in
            let single_rel =
              Logic.map_bottom_up
                (fun term -> if term = q_res_term then applied else term)
                closed_rel
            in
            let valid_inputs =
              Logic.conjunction
                (List.map
                   (fun (_, _, ty, _, t) -> Theory.make_validity lambda_theory ty t)
                   q_params)
            in
            [
              Logic.forall ~trigger:[ applied ]
                (apply_binders, Logic.( ==> ) valid_inputs single_rel);
            ]
        in
        Vc.assume_all (cb_ens_axiom :: apply_axioms)
  in
  Vc.scope (param_vc @ cb_req_vc @ lam_body_vc) @ relation_vc

and verify_function_ref (ctx : context) ~path ~instantiation ~fn_ty ~fn_val ~cb_opt ~origin :
    Vc.block =
  let env = Theory.env ctx.theory in
  let symbols = Theory.symbols ctx.theory in
  let location = Env.locate env ctx.source origin in
  let callee =
    Callee.resolve env ctx.substitution
      (Core.Function { path; instantiation })
      ~lends:None ~uses:Types.no_capabilities
  in
  match (callee.target, fn_ty) with
  | ( Callee.Definition ({ contract = Some contract; _ } as definition),
      Types.Function { inputs; output; _ } ) ->
      let entry_clauses = Contracts.select_precondition_clauses contract in
      let entry_sub = definition.substitution_of entry_clauses in
      let param_vars =
        List.mapi
          (fun idx (mode, ty) ->
            let var = Symbols.fresh_name symbols ("fn_arg_" ^ string_of_int idx) in
            let mut_out =
              if mode = Language.Mode.Mut then
                Some (Symbols.fresh_name symbols ("fn_mut_" ^ string_of_int idx))
              else None
            in
            (idx, mode, ty, var, Logic.Symbol var, mut_out))
          inputs
      in
      let res_var = Symbols.fresh_name symbols "fn_res" in
      let res_term = Logic.Symbol res_var in
      let entries = List.map (fun (idx, _, _, _, term, _) -> (idx, term)) param_vars in
      let exits =
        List.map
          (fun (idx, _, _, _, term, mut_out) ->
            (idx, match mut_out with Some v -> Logic.Symbol v | None -> term))
          param_vars
      in
      let fn_req_ctx =
        Calls.bind_clauses_context ctx.theory entry_clauses ~substitution:entry_sub ~entries
          ~exits:entries ~result:None ()
      in
      let fn_ens_terms =
        List.concat_map
          (fun (clauses : Contracts.clauses) ->
            let sub = definition.substitution_of clauses in
            let ens_ctx =
              Calls.bind_clauses_context ctx.theory clauses ~substitution:sub ~entries ~exits
                ~result:(Some res_term) ()
            in
            List.filter_map
              (fun (ens : Mir.formula) ->
                try
                  let ev = Spec.eval ens_ctx ens in
                  Some (Logic.conjunction (ev.assumptions @ [ ev.term ]))
                with Env.Unsupported _ -> None)
              clauses.ensures)
          (Contracts.list_clause_sets contract)
      in
      let check_vc =
        let check_params =
          List.mapi
            (fun idx (mode, ty) ->
              let sym =
                Symbols.fresh symbols ("fn_chk_" ^ string_of_int idx) (Encoding.sort_of ty)
              in
              let out_sym =
                if mode = Language.Mode.Mut then
                  Some
                    (Symbols.fresh symbols
                       ("fn_chk_out_" ^ string_of_int idx)
                       (Encoding.sort_of ty))
                else None
              in
              (idx, mode, ty, Logic.Symbol sym, Option.map (fun s -> Logic.Symbol s) out_sym))
            inputs
        in
        let chk_res = Logic.Symbol (Symbols.fresh symbols "fn_chk_res" (Encoding.sort_of output)) in
        let chk_entries = List.map (fun (idx, _, _, t, _) -> (idx, t)) check_params in
        let chk_exits =
          List.map (fun (idx, _, _, t, out) -> (idx, Option.value out ~default:t)) check_params
        in
        let valid_inputs_vc =
          List.concat_map
            (fun (_, _, ty, t, _) -> Vc.assume (Theory.make_validity ctx.theory ty t))
            check_params
        in
        let cb_req_vc =
          match cb_opt with
          | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback)) ->
              let base_ctx =
                Calls.bind_clauses_context ctx.theory clauses ~substitution:clause_sub
                  ~entries:call_entries ~exits:call_entries ~result:None ()
              in
              let locals, types =
                List.fold_left
                  (fun (locals, types) (cb_local, (_, _, ty, t, _)) ->
                    let key = Locals.Core_local cb_local in
                    (Locals.add key t locals, Locals.add key ty types))
                  (base_ctx.locals, base_ctx.types)
                  (List.combine
                     (List.take (min (List.length cb.inputs) (List.length check_params)) cb.inputs)
                     (List.take
                        (min (List.length cb.inputs) (List.length check_params))
                        check_params))
              in
              let r_ctx = { base_ctx with locals; types; old_locals = locals } in
              List.concat_map
                (fun (req : Mir.formula) ->
                  let ev = Spec.eval r_ctx req in
                  Vc.assume_all ev.assumptions @ Vc.assume ev.term)
                cb.requires
          | None -> []
        in
        let chk_fn_req_ctx =
          Calls.bind_clauses_context ctx.theory entry_clauses ~substitution:entry_sub
            ~entries:chk_entries ~exits:chk_entries ~result:None ()
        in
        let req_checks_vc =
          List.concat_map
            (fun (req : Mir.requirement) ->
              let ev = Spec.eval chk_fn_req_ctx req.clause in
              Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
              @ Vc.assert_check
                  (Vc.make_check
                     ~cited:(entry_clauses.callee.key, req.clause.origin)
                     location
                     (Function_requirement
                        {
                          function_ = Named_function definition.path;
                          use =
                            (if Option.is_some cb_opt then Passed_for_parameter
                             else Used_as_value fn_ty);
                          clause = Env.quote entry_clauses.callee req.clause.origin;
                        })
                     ev.term))
            entry_clauses.requires
        in
        let cb_ens_checks_vc =
          match cb_opt with
          | Some ((clauses : Contracts.clauses), clause_sub, call_entries, (cb : Mir.callback))
            when cb.ensures <> [] ->
              let fn_ens_assumes =
                List.concat_map
                  (fun (cls : Contracts.clauses) ->
                    let sub = definition.substitution_of cls in
                    let e_ctx =
                      Calls.bind_clauses_context ctx.theory cls ~substitution:sub
                        ~entries:chk_entries ~exits:chk_exits ~result:(Some chk_res) ()
                    in
                    List.concat_map
                      (fun (ens : Mir.formula) ->
                        try
                          let ev = Spec.eval e_ctx ens in
                          Vc.assume_all ev.assumptions @ Vc.assume ev.term
                        with Env.Unsupported _ -> [])
                      cls.ensures)
                  (Contracts.list_clause_sets contract)
              in
              let base_ctx =
                Calls.bind_clauses_context ctx.theory clauses ~substitution:clause_sub
                  ~entries:call_entries ~exits:call_entries ~result:(Some chk_res) ()
              in
              let locals, old_locals, types =
                List.fold_left
                  (fun (locals, old_locals, types) (cb_local, (_, _, ty, entry_t, exit_opt)) ->
                    let key = Locals.Core_local cb_local in
                    ( Locals.add key (Option.value exit_opt ~default:entry_t) locals,
                      Locals.add key entry_t old_locals,
                      Locals.add key ty types ))
                  (base_ctx.locals, base_ctx.old_locals, base_ctx.types)
                  (List.combine
                     (List.take (min (List.length cb.inputs) (List.length check_params)) cb.inputs)
                     (List.take
                        (min (List.length cb.inputs) (List.length check_params))
                        check_params))
              in
              let cb_ens_ctx = { base_ctx with locals; old_locals; types } in
              let ens_checks =
                List.concat_map
                  (fun (ens : Mir.formula) ->
                    let ev = Spec.eval cb_ens_ctx ens in
                    Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
                    @ Vc.assert_check
                        (Vc.make_check ~cited:(clauses.callee.key, ens.origin) location
                           (Callback_promise
                              {
                                promise = Env.quote clauses.callee ens.origin;
                                unpromised = Ensures_may_not_promise definition.path;
                              })
                           ev.term))
                  cb.ensures
              in
              Vc.assume (Theory.make_validity ctx.theory output chk_res)
              @ fn_ens_assumes @ ens_checks
          | _ -> []
        in
        if req_checks_vc = [] && cb_ens_checks_vc = [] then []
        else Vc.scope (valid_inputs_vc @ cb_req_vc @ req_checks_vc @ cb_ens_checks_vc)
      in
      let axioms_vc =
        let arg_specs =
          List.map
            (fun (_, mode, ty, _, term, mut_out) ->
              (mode, ty, term, Option.map (fun v -> Logic.Symbol v) mut_out))
            param_vars
        in
        let cb_ens_app =
          make_callback_ensures_term fn_val (Encoding.sort_of fn_ty) arg_specs output res_term
        in
        let all_binders =
          List.concat_map
            (fun (_, _, ty, var, _, mut_out) ->
              let sort = Encoding.sort_of ty in
              match mut_out with Some mv -> [ (var, sort); (mv, sort) ] | None -> [ (var, sort) ])
            param_vars
          @ if Types.equal output Types.unit then [] else [ (res_var, Encoding.sort_of output) ]
        in
        let cb_ens_axiom =
          if fn_ens_terms = [] then []
          else
            [
              Logic.forall ~trigger:[ cb_ens_app ]
                (all_binders, Logic.( ==> ) cb_ens_app (Logic.conjunction fn_ens_terms));
            ]
        in
        let apply_axiom =
          if not contract.is_logic_function then []
          else
            let fn_sym =
              Logic.Symbol.Function
                { callee = definition.path; type_arguments = definition.type_arguments }
            in
            let can_call_sym =
              Logic.Symbol.Can_call
                { callee = definition.path; type_arguments = definition.type_arguments }
            in
            let in_sorts = List.map (fun (_, _, ty, _, _, _) -> Encoding.sort_of ty) param_vars in
            let out_sort = Encoding.sort_of output in
            Symbols.declare symbols (Logic.Function (fn_sym, in_sorts, out_sort));
            Symbols.declare symbols (Logic.Function (can_call_sym, in_sorts, Logic.Bool));
            Theory.ensure_contract_axiom ctx.theory definition contract fn_sym can_call_sym;
            let arg_terms = List.map (fun (_, _, _, _, t, _) -> t) param_vars in
            let applied =
              Logic.Apply (Logic.Symbol.Apply (in_sorts @ [ out_sort ]), fn_val :: arg_terms)
            in
            let direct = Logic.Apply (fn_sym, arg_terms) in
            let binders =
              List.map (fun (_, _, ty, var, _, _) -> (var, Encoding.sort_of ty)) param_vars
            in
            let _ = fn_req_ctx in
            [
              Logic.forall ~trigger:[ applied ]
                (binders, Logic.(equal applied direct &&& Apply (can_call_sym, arg_terms)));
            ]
        in
        Vc.assume_all (cb_ens_axiom @ apply_axiom)
      in
      check_vc @ axioms_vc
  | _ -> []

and check_callback_contract_subtyping (ctx : context) (store : Store.t) ~origin ~fn_ty ~arg_cb_opt
    ~expected_cb:(clauses, clause_sub, call_entries, (cb : Mir.callback)) : Vc.block =
  let env = Theory.env ctx.theory in
  let symbols = Theory.symbols ctx.theory in
  let location = Env.locate env ctx.source origin in
  match fn_ty with
  | Types.Function { inputs; output; _ } ->
      let check_params =
        List.mapi
          (fun idx (mode, ty) ->
            let sym = Symbols.fresh symbols ("cb_sub_" ^ string_of_int idx) (Encoding.sort_of ty) in
            let out_sym =
              if mode = Language.Mode.Mut then
                Some
                  (Symbols.fresh symbols ("cb_sub_out_" ^ string_of_int idx) (Encoding.sort_of ty))
              else None
            in
            (mode, ty, Logic.Symbol sym, Option.map (fun s -> Logic.Symbol s) out_sym))
          inputs
      in
      let chk_res = Logic.Symbol (Symbols.fresh symbols "cb_sub_res" (Encoding.sort_of output)) in
      let valid_inputs_vc =
        List.concat_map
          (fun (_, ty, t, _) -> Vc.assume (Theory.make_validity ctx.theory ty t))
          check_params
      in
      let base_req_ctx =
        Calls.bind_clauses_context ctx.theory clauses ~substitution:clause_sub ~entries:call_entries
          ~exits:call_entries ~result:None ()
      in
      let bind_inputs base (target_inputs : Core.local list) ~use_exit =
        let count = min (List.length target_inputs) (List.length check_params) in
        let locals, old_locals, types =
          List.fold_left
            (fun (locals, old_locals, types) (cb_local, (_, ty, entry_t, exit_opt)) ->
              let key = Locals.Core_local cb_local in
              let cur_t = if use_exit then Option.value exit_opt ~default:entry_t else entry_t in
              ( Locals.add key cur_t locals,
                Locals.add key entry_t old_locals,
                Locals.add key ty types ))
            (base.Spec.locals, base.old_locals, base.types)
            (List.combine (List.take count target_inputs) (List.take count check_params))
        in
        { base with locals; old_locals; types }
      in
      let expected_req_ctx = bind_inputs base_req_ctx cb.inputs ~use_exit:false in
      let expected_req_vc =
        List.concat_map
          (fun (req : Mir.formula) ->
            let ev = Spec.eval expected_req_ctx req in
            Vc.assume_all ev.assumptions @ Vc.assume ev.term)
          cb.requires
      in
      let arg_req_checks_vc, arg_ens_assumes_vc, unpromised =
        match arg_cb_opt with
        | Some (arg_name, (arg_cb : Mir.callback)) ->
            let arg_base =
              Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution
                store
            in
            let arg_req_ctx = bind_inputs arg_base arg_cb.inputs ~use_exit:false in
            let req_checks =
              List.concat_map
                (fun (req : Mir.formula) ->
                  let ev = Spec.eval arg_req_ctx req in
                  Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
                  @ Vc.assert_check
                      (Vc.make_check location
                         (Function_requirement
                            {
                              function_ = Callback_parameter arg_name;
                              use = Passed_for_parameter;
                              clause = Env.quote ctx.source req.origin;
                            })
                         ev.term))
                arg_cb.requires
            in
            let arg_ens_ctx =
              bind_inputs { arg_base with result = Some chk_res } arg_cb.inputs ~use_exit:true
            in
            let ens_assumes =
              List.concat_map
                (fun (ens : Mir.formula) ->
                  let ev = Spec.eval arg_ens_ctx ens in
                  Vc.assume_all ev.assumptions @ Vc.assume ev.term)
                arg_cb.ensures
            in
            (req_checks, ens_assumes, Catalog.Prover.Type_may_not_promise arg_name)
        | None -> ([], [], Catalog.Prover.Nothing_promises)
      in
      let expected_ens_checks_vc =
        if cb.ensures = [] then []
        else
          let base_ens_ctx =
            Calls.bind_clauses_context ctx.theory clauses ~substitution:clause_sub
              ~entries:call_entries ~exits:call_entries ~result:(Some chk_res) ()
          in
          let expected_ens_ctx = bind_inputs base_ens_ctx cb.inputs ~use_exit:true in
          Vc.assume (Theory.make_validity ctx.theory output chk_res)
          @ arg_ens_assumes_vc
          @ List.concat_map
              (fun (ens : Mir.formula) ->
                let ev = Spec.eval expected_ens_ctx ens in
                Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
                @ Vc.assert_check
                    (Vc.make_check ~cited:(clauses.callee.key, ens.origin) location
                       (Callback_promise
                          { promise = Env.quote clauses.callee ens.origin; unpromised })
                       ev.term))
              cb.ensures
      in
      if arg_req_checks_vc = [] && expected_ens_checks_vc = [] then []
      else Vc.scope (valid_inputs_vc @ expected_req_vc @ arg_req_checks_vc @ expected_ens_checks_vc)
  | _ -> []

and verify_callback_arguments (ctx : context) (store : Store.t) (callee : Callee.t)
    (call : Mir.call) (values : Calls.passed list) : Vc.block =
  let env = Theory.env ctx.theory in
  match callee.target with
  | Callee.Definition ({ contract = Some contract; _ } as definition) ->
      let call_entries = List.map (fun (p : Calls.passed) -> (p.position, p.term)) values in
      let find_cb_for position =
        List.find_map
          (fun (clauses : Contracts.clauses) ->
            Option.map
              (fun cb -> (clauses, definition.substitution_of clauses, call_entries, cb))
              (List.assoc_opt position clauses.callbacks))
          (Contracts.list_clause_sets contract)
      in
      List.concat_map
        (fun ((position, (argument : Mir.argument)), (passed : Calls.passed)) ->
          let knowledge =
            match argument.value with
            | Use { place = { root = Local local; projections = [] }; _ }
            | Take { place = { root = Local local; projections = [] }; _ }
            | Borrow { place = { root = Local local; projections = [] }; _ } ->
                Store.find_callable store (Locals.make_key ctx.infos local)
            | _ -> None
          in
          let cb_opt = find_cb_for position in
          match (argument.function_, knowledge) with
          | Some (Lambda_expression { body; origin; type_ }), Some (Lambda_body { captures; _ }) ->
              let lam_ty = Encoding.substitute_type env ctx.substitution type_ in
              verify_lambda ctx ~body_index:body ~captures ~lam_ty ~lam_term:passed.term ~cb_opt
                ~lam_origin:origin
          | Some (Lambda_expression { body; origin; type_ }), _ ->
              let lam_ty = Encoding.substitute_type env ctx.substitution type_ in
              verify_lambda ctx ~body_index:body ~captures:[] ~lam_ty ~lam_term:passed.term ~cb_opt
                ~lam_origin:origin
          | ( Some (Function_reference { path; origin }),
              Some (Named_function { instantiation; type_; _ }) ) ->
              verify_function_ref ctx ~path ~instantiation ~fn_ty:type_ ~fn_val:passed.term ~cb_opt
                ~origin
          | Some (Function_reference { path; origin }), _ ->
              verify_function_ref ctx ~path
                ~instantiation:{ type_arguments = []; capability_arguments = [] }
                ~fn_ty:passed.type_ ~fn_val:passed.term ~cb_opt ~origin
          | None, Some (Lambda_body { body; captures; type_ }) ->
              verify_lambda ctx ~body_index:body ~captures ~lam_ty:type_ ~lam_term:passed.term
                ~cb_opt ~lam_origin:call.origin
          | None, Some (Named_function { path; instantiation; type_ }) ->
              verify_function_ref ctx ~path ~instantiation ~fn_ty:type_ ~fn_val:passed.term ~cb_opt
                ~origin:call.origin
          | None, Some (Callback_parameter { name; contract = arg_cb }) -> (
              match cb_opt with
              | Some expected_cb ->
                  check_callback_contract_subtyping ctx store ~origin:call.origin
                    ~fn_ty:passed.type_
                    ~arg_cb_opt:(Some (name, arg_cb))
                    ~expected_cb
              | None -> [])
          | None, (Some Unknown_callable | None) -> (
              match cb_opt with
              | Some expected_cb ->
                  check_callback_contract_subtyping ctx store ~origin:call.origin
                    ~fn_ty:passed.type_ ~arg_cb_opt:None ~expected_cb
              | None -> []))
        (List.combine (List.mapi (fun i a -> (i, a)) call.arguments) values)
  | _ -> []

and lower_lend (ctx : context) (store : Store.t) ~(part : Mir.local) (call : Mir.call) :
    Vc.block * outcome =
  let env = Theory.env ctx.theory in
  let part_key = Locals.make_key ctx.infos part in
  let part_type = Encoding.substitute_type env ctx.substitution ctx.infos.(part).type_ in
  let lend_mode =
    match ctx.infos.(part).kind with
    | Lent mode -> mode
    | Source { mode; _ } -> mode
    | Temporary -> Language.Mode.Read
  in
  let callee =
    Callee.resolve env ctx.substitution call.callee.target ~lends:(Some lend_mode)
      ~uses:call.callee.uses
  in
  let args_vc, values =
    List.fold_left
      (fun (vc, acc) (position, (argument : Mir.argument)) ->
        let arg_vc, term = read_operand ctx store argument.value in
        let passed_place =
          match (argument.mode, argument.value) with
          | Mut, Borrow { place; _ } -> Some (make_passed_place ctx ~marks_changed:false place)
          | _ -> None
        in
        let ty =
          Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type argument.value)
        in
        let passed : Calls.passed =
          { position; mode = argument.mode; passed_place; is_step_self = false; type_ = ty; term }
        in
        (vc @ arg_vc, acc @ [ passed ]))
      ([], [])
      (List.mapi (fun i a -> (i, a)) call.arguments)
  in
  let callback_args_vc = verify_callback_arguments ctx store callee call values in
  let term_vc =
    match ctx.termination with
    | Some termination -> Termination.check_call termination ~origin:call.origin callee values
    | None -> []
  in
  let lend_vc, store, lent_term =
    Calls.apply_lend ctx.theory ~source:ctx.source ~substitution:ctx.substitution
      ~is_ghost:ctx.is_ghost store ~origin:call.origin ~part_key ~part_type ~mode:lend_mode callee
      values
  in
  let store =
    match (callee.target, call.arguments) with
    | ( Intrinsic { operation = Lend Storage_at; _ },
        [
          { value = Borrow { place = { root = Local root_local; _ }; _ }; _ }; { value = idx_op; _ };
        ] ) ->
        let _, idx_term = read_operand ctx store idx_op in
        Store.record_element_access store
          {
            node = call.node;
            root = Locals.make_key ctx.infos root_local;
            region = Single idx_term;
            guard = Logic.Boolean true;
            origin = call.origin;
          }
    | _ -> store
  in
  let prov_vc, store =
    if ctx.provided_mut <> [] && Env.remove_panic callee.uses <> Types.no_capabilities then
      havoc_provided_mut ctx store
    else ([], store)
  in
  let alias_vc = check_disjoint_accesses ctx store in
  let store = Store.bind store part_key part_type lent_term in
  (args_vc @ callback_args_vc @ term_vc @ lend_vc @ prov_vc @ alias_vc, continue_with store)

and lower_call (ctx : context) (store : Store.t) ~destination (call : Mir.call) : Vc.block * outcome
    =
  let env = Theory.env ctx.theory in
  let result_type =
    match destination with
    | Some target -> Encoding.compute_place_type env ctx.substitution ctx.infos target
    | None -> Types.unit
  in
  let callee =
    Callee.resolve env ctx.substitution call.callee.target ~lends:None ~uses:call.callee.uses
  in
  let is_step = Callee.is_update_step env callee in
  let args_vc, values =
    List.fold_left
      (fun (vc, acc) (position, (argument : Mir.argument)) ->
        let arg_vc, term = read_operand ctx store argument.value in
        let passed_place =
          match (argument.mode, argument.value) with
          | Mut, Borrow { place; _ } ->
              Some (make_passed_place ctx ~marks_changed:(position = 0 && is_step) place)
          | _ -> None
        in
        let ty =
          Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type argument.value)
        in
        let passed : Calls.passed =
          {
            position;
            mode = argument.mode;
            passed_place;
            is_step_self = position = 0 && is_step;
            type_ = ty;
            term;
          }
        in
        (vc @ arg_vc, acc @ [ passed ]))
      ([], [])
      (List.mapi (fun i a -> (i, a)) call.arguments)
  in
  let callback_args_vc = verify_callback_arguments ctx store callee call values in
  let term_vc =
    match ctx.termination with
    | Some termination -> Termination.check_call termination ~origin:call.origin callee values
    | None -> []
  in
  let call_vc, store, result =
    match (callee.target, call.callee.target) with
    | Callee.Function_value, Core.Indirect callee_op ->
        let location = Env.locate env ctx.source call.origin in
        let callee_vc, callee_term = read_operand ctx store callee_op in
        let callee_ty =
          Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type callee_op)
        in
        let callback_entry =
          match callee_op with
          | Use { place = { root = Local local; projections = [] }; _ }
          | Borrow { place = { root = Local local; projections = [] }; _ }
          | Take { place = { root = Local local; projections = [] }; _ } ->
              let key = Locals.make_key ctx.infos local in
              List.find_opt (fun (cb_key, _, _) -> cb_key = key) ctx.callbacks
          | _ -> None
        in
        let bind_cb (cb : Mir.callback) entry_vals exit_vals result_opt =
          let count = min (List.length cb.inputs) (List.length entry_vals) in
          let locals, old_locals, types =
            List.fold_left
              (fun (locals, old_locals, types) (input_local, ((entry_p : Calls.passed), exit_t)) ->
                let key = Locals.Core_local input_local in
                ( Locals.add key exit_t locals,
                  Locals.add key entry_p.term old_locals,
                  Locals.add key entry_p.type_ types ))
              (store.locals, store.old_locals, store.types)
              (List.combine (List.take count cb.inputs)
                 (List.combine (List.take count entry_vals) (List.take count exit_vals)))
          in
          {
            Spec.theory = ctx.theory;
            source = ctx.source;
            substitution = ctx.substitution;
            locals;
            types;
            old_locals;
            self = store.self;
            old_self = store.old_self;
            self_type = store.self_type;
            result = result_opt;
            final_result = None;
            visited = store.visited;
            lambdas = [||];
            binders = [];
            holds_when = [];
          }
        in
        let cb_req_vc =
          match callback_entry with
          | Some (_, cb_name, cb) ->
              let entry_terms = List.map (fun (p : Calls.passed) -> p.term) values in
              List.concat_map
                (fun (req : Mir.formula) ->
                  let ev = Spec.eval (bind_cb cb values entry_terms None) req in
                  Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions
                  @ Vc.assert_check
                      (Vc.make_check location
                         (Callback_precondition
                            {
                              clause = Env.quote ctx.source req.origin;
                              call = { at = location; callee = None };
                              name = cb_name;
                            })
                         ev.term))
                cb.requires
          | None -> []
        in
        let has_mut =
          List.exists (fun (passed : Calls.passed) -> passed.mode = Language.Mode.Mut) values
        in
        let havoc_vc, store, exit_values =
          if not has_mut then
            ([], store, List.map (fun (p : Calls.passed) -> (p.position, p.term)) values)
          else
            List.fold_left
              (fun (vc, store, exits) (passed : Calls.passed) ->
                if passed.mode <> Language.Mode.Mut then
                  (vc, store, exits @ [ (passed.position, passed.term) ])
                else
                  match passed.passed_place with
                  | Some place ->
                      let fresh =
                        Logic.Symbol
                          (Symbols.fresh (Theory.symbols ctx.theory) "cb_mut"
                             (Encoding.sort_of passed.type_))
                      in
                      let valid = Theory.make_validity ctx.theory passed.type_ fresh in
                      let write_vc, store = place.write store fresh in
                      ( vc @ Vc.assume valid @ write_vc,
                        Store.note_valid store passed.type_ fresh,
                        exits @ [ (passed.position, fresh) ] )
                  | None -> (vc, store, exits @ [ (passed.position, passed.term) ]))
              ([], store, []) values
        in
        let exit_terms = List.map snd exit_values in
        let result =
          if has_mut || Env.remove_panic callee.uses <> Types.no_capabilities then
            Logic.Symbol
              (Symbols.fresh (Theory.symbols ctx.theory) "cb_result" (Encoding.sort_of result_type))
          else
            let arg_sorts = List.map (fun (p : Calls.passed) -> Encoding.sort_of p.type_) values in
            let apply_sym = Logic.Symbol.Apply (arg_sorts @ [ Encoding.sort_of result_type ]) in
            Logic.Apply
              (apply_sym, callee_term :: List.map (fun (p : Calls.passed) -> p.term) values)
        in
        let cb_ens_vc =
          match callback_entry with
          | Some (_, _, cb) ->
              List.concat_map
                (fun (ens : Mir.formula) ->
                  let ev = Spec.eval (bind_cb cb values exit_terms (Some result)) ens in
                  Vc.assume_all ev.assumptions @ Vc.assume ev.term)
                cb.ensures
          | None -> []
        in
        let cb_rel_vc =
          let arg_specs =
            List.map2
              (fun (p : Calls.passed) (_, exit_t) ->
                (p.mode, p.type_, p.term, if p.mode = Language.Mode.Mut then Some exit_t else None))
              values exit_values
          in
          Vc.assume
            (make_callback_ensures_term callee_term (Encoding.sort_of callee_ty) arg_specs
               result_type result)
        in
        let res_valid = Theory.make_validity ctx.theory result_type result in
        let store = Store.note_valid store result_type result in
        ( callee_vc @ cb_req_vc @ havoc_vc @ Vc.assume res_valid @ cb_ens_vc @ cb_rel_vc,
          store,
          result )
    | _ ->
        Calls.apply ctx.theory ~source:ctx.source ~substitution:ctx.substitution
          ~is_ghost:ctx.is_ghost store ~origin:call.origin ~result_type callee values
  in
  let prov_vc, store =
    if ctx.provided_mut <> [] && Env.remove_panic callee.uses <> Types.no_capabilities then
      havoc_provided_mut ctx store
    else ([], store)
  in
  let alias_vc = check_disjoint_accesses ctx store in
  match destination with
  | Some target ->
      let write_vc, store = write_place ctx store target result in
      ( args_vc @ callback_args_vc @ term_vc @ call_vc @ prov_vc @ alias_vc @ write_vc,
        continue_with store )
  | None ->
      (args_vc @ callback_args_vc @ term_vc @ call_vc @ prov_vc @ alias_vc, continue_with store)

and lower_statement (ctx : context) (store : Store.t) (statement : Mir.statement) :
    Vc.block * outcome =
  let env = Theory.env ctx.theory in
  let location = Env.locate env ctx.source statement.origin in
  match statement.kind with
  | Basic
      (Assign
         {
           target = { root = Local local; projections = [] };
           value = Operand (Borrow { place; mode = Language.Mode.Mut; _ });
         }) ->
      let key = Locals.make_key ctx.infos local in
      let ty = Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_ in
      let store =
        {
          store with
          aliases = Locals.add key [ (Logic.Boolean true, place) ] store.aliases;
          types = Locals.add key ty store.types;
        }
      in
      ([], continue_with store)
  | Basic (Assign { target; value = Lambda { body = body_index; captures; is_argument } }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let symbols = Theory.symbols ctx.theory in
      let capture_vc, eval_captures =
        List.fold_left
          (fun (vc, acc) (capture : Mir.capture) ->
            let c_vc, term = read_place ctx store capture.place in
            let ty = Encoding.substitute_type env ctx.substitution capture.type_ in
            let is_valid = Store.is_known_valid store ty term in
            (vc @ c_vc, acc @ [ (capture.local, ty, term, is_valid) ]))
          ([], []) captures
      in
      let lam_term = Logic.Symbol (Symbols.fresh symbols "lambda" (Encoding.sort_of result_type)) in
      let write_vc, store = write_place ctx store target lam_term in
      let store =
        match target with
        | { root = Local local; projections = [] } ->
            Store.record_callable store (Locals.make_key ctx.infos local)
              (Lambda_body { body = body_index; captures = eval_captures; type_ = result_type })
        | _ -> store
      in
      if is_argument then (capture_vc @ write_vc, continue_with store)
      else
        let lam_vc =
          verify_lambda ctx ~body_index ~captures:eval_captures ~lam_ty:result_type ~lam_term
            ~cb_opt:None ~lam_origin:statement.origin
        in
        (capture_vc @ lam_vc @ write_vc, continue_with store)
  | Basic (Assign { target; value = Function_value { path; instantiation; is_argument } }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let type_arguments =
        List.map
          (function
            | Types.Type ty -> Types.Type (Encoding.substitute_type env ctx.substitution ty)
            | other -> other)
          instantiation.type_arguments
      in
      let fn_val_sym = Logic.Symbol.Function_value { callee = path; type_arguments } in
      let sort = Encoding.sort_of result_type in
      Symbols.declare (Theory.symbols ctx.theory) (Logic.Constant (fn_val_sym, sort));
      let fn_val = Logic.Symbol fn_val_sym in
      let write_vc, store = write_place ctx store target fn_val in
      let store =
        match target with
        | { root = Local local; projections = [] } ->
            Store.record_callable store (Locals.make_key ctx.infos local)
              (Named_function { path; instantiation; type_ = result_type })
        | _ -> store
      in
      if is_argument then (write_vc, continue_with store)
      else
        let fn_vc =
          verify_function_ref ctx ~path ~instantiation ~fn_ty:result_type ~fn_val ~cb_opt:None
            ~origin:statement.origin
        in
        (fn_vc @ write_vc, continue_with store)
  | Basic (Assign { target; value }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let rv_vc, store, term = lower_rvalue ctx store value ~origin:statement.origin ~result_type in
      let write_vc, store = write_place ctx store target term in
      let store =
        match (target, value) with
        | ( { root = Local dst; projections = [] },
            ( Operand
                ( Use { place = { root = Local src; projections = [] }; _ }
                | Take { place = { root = Local src; projections = [] }; _ }
                | Borrow { place = { root = Local src; projections = [] }; _ } )
            | Convert
                {
                  value =
                    ( Use { place = { root = Local src; projections = [] }; _ }
                    | Take { place = { root = Local src; projections = [] }; _ }
                    | Borrow { place = { root = Local src; projections = [] }; _ } );
                  _;
                } ) ) -> (
            match Store.find_callable store (Locals.make_key ctx.infos src) with
            | Some known -> Store.record_callable store (Locals.make_key ctx.infos dst) known
            | None -> store)
        | _ -> store
      in
      (rv_vc @ write_vc, continue_with store)
  | Basic (Call { destination; call }) -> lower_call ctx store ~destination call
  | Basic (Lend { part; call }) -> lower_lend ctx store ~part call
  | Choose { target; choice } -> (
      let choice_vc, choice_out = lower_choice ctx store choice in
      match choice_out.value with
      | None ->
          ( choice_vc,
            {
              fallthrough = None;
              breaks = choice_out.breaks;
              continues = choice_out.continues;
              cancels = choice_out.cancels;
            } )
      | Some (prefix, next_store, term) ->
          let write_vc, final_store = write_place ctx next_store target term in
          ( choice_vc @ write_vc,
            {
              fallthrough = Some (prefix, final_store);
              breaks = choice_out.breaks;
              continues = choice_out.continues;
              cancels = choice_out.cancels;
            } ))
  | While { loop; condition; body; failed; compared } ->
      lower_while ctx store ~loop ~condition ~body ~failed ~compared
  | For { loop; iteration; part; elements; bindings; body; _ } ->
      lower_for ctx store ~loop ~iteration ~part ~elements ~bindings ~body
  | Basic (Assert condition) ->
      let vc, term = read_operand ctx store condition in
      let obligation : Catalog.Prover.obligation =
        match statement.origin with
        | Written _ -> Assertion_may_fail { clause = Env.quote ctx.source statement.origin }
        | Desugared _ -> Desugared_assertion_may_fail { call = { at = location; callee = None } }
      in
      let check = Vc.make_check location obligation term in
      (vc @ Vc.assert_check check @ Vc.assume term, continue_with store)
  | Basic (Ghost_assert { condition; by_bit_vector }) ->
      let spec_ctx =
        Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution
          ~holds_when:condition.holds_when store
      in
      let ev = Spec.eval spec_ctx condition in
      let obligation : Catalog.Prover.obligation =
        if by_bit_vector then
          Bit_vector_assertion_may_fail { clause = Env.quote ctx.source condition.origin }
        else Assertion_may_fail { clause = Env.quote ctx.source condition.origin }
      in
      let check =
        Vc.make_check ~holds_when:condition.holds_when ~is_bit_vector:by_bit_vector
          (Env.locate env ctx.source condition.origin)
          obligation ev.term
      in
      ( Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check
        @ Vc.assume ev.term,
        continue_with store )
  | Assert_by_bit_vector { condition; code; _ } -> (
      let code_vc, code_out = lower_statements ctx store code.statements in
      match code_out.fallthrough with
      | None -> (code_vc, code_out)
      | Some (_, after_code) ->
          let cond_vc, term = read_operand ctx after_code condition in
          let check =
            Vc.make_check ~is_bit_vector:true location
              (Bit_vector_assertion_may_fail { clause = Env.quote ctx.source statement.origin })
              term
          in
          (code_vc @ cond_vc @ Vc.assert_check check @ Vc.assume term, continue_with store))
  | Basic (Evaluated_assert code) ->
      let condition_id = Core_walk.locate_origin statement.origin in
      let eval_symbol =
        Logic.Symbol.Evaluated (Assertion { definition = env.current; condition = condition_id })
      in
      Symbols.declare (Theory.symbols ctx.theory) (Logic.Constant (eval_symbol, Logic.Bool));
      let eval_term = Logic.Symbol eval_symbol in
      let check_vc =
        Vc.assert_check
          (Vc.make_check ~is_proven_by_evaluation:true location
             (Assertion_may_fail { clause = Env.quote ctx.source statement.origin })
             eval_term)
      in
      let returned_term = ref None in
      let eval_ctx =
        {
          ctx with
          is_ghost = true;
          infos = code.body.locals;
          on_return =
            (fun _ returned _ ->
              returned_term := returned;
              []);
        }
      in
      let body_vc, _ = lower_statements eval_ctx store code.body.code.statements in
      let learned_vc = match !returned_term with Some term -> Vc.assume term | None -> [] in
      (Vc.scope body_vc @ check_vc @ Vc.assume eval_term @ learned_vc, continue_with store)
  | Basic (Proof code) ->
      let proof_ctx =
        { ctx with is_ghost = true; infos = code.body.locals; on_return = (fun _ _ _ -> []) }
      in
      let proof_vc, _ = lower_statements proof_ctx store code.body.code.statements in
      (proof_vc, continue_with store)
  | Basic (Dead locals) ->
      let checks_vc =
        List.concat_map
          (fun local ->
            if not (Store.is_changed store local) then []
            else
              let info = ctx.infos.(local) in
              let moment : Catalog.Prover.invariant_moment option =
                match info.kind with
                | Temporary -> Some Built_here
                | Source { is_var = true; local; _ } ->
                    Some
                      (At_scope_end
                         (match Mir.find_local_name local with
                         | Some name -> Named name
                         | None -> Compiler_local))
                | Source { is_var = false; _ } | Lent _ -> None
              in
              match (moment, Locals.find_opt (Locals.make_key ctx.infos local) store.locals) with
              | Some moment, Some term -> (
                  let ty = Encoding.substitute_type env ctx.substitution info.type_ in
                  if
                    (not (Theory.has_invariants ctx.theory ty))
                    || Store.is_known_valid store ty term
                  then []
                  else
                    let goal, assumes = Theory.make_validity_with_assumptions ctx.theory ty term in
                    match goal with
                    | Logic.Boolean true -> []
                    | goal ->
                        Vc.assume_all assumes
                        @ Vc.assert_check
                            (Vc.make_check
                               (Env.locate env ctx.source info.origin)
                               (Invariant_may_fail { type_ = ty; moment })
                               goal))
              | _ -> [])
          locals
      in
      let keys = List.map (Locals.make_key ctx.infos) locals in
      let lend_end_vc, store = Store.finish_lends_for_locals store keys in
      (lend_end_vc @ checks_vc, continue_with (Store.remove_locals store keys))
  | Basic (Loan_start { loan; borrowed; _ }) ->
      let store =
        match borrowed with
        | Borrow { place = { root = Local local; projections = [] }; _ }
        | Use { place = { root = Local local; projections = [] }; _ } ->
            Store.attach_loan store loan (Locals.make_key ctx.infos local)
        | _ -> store
      in
      ([], continue_with store)
  | Basic (Loan_end loans) ->
      let lend_end_vc, store = Store.finish_lends_for_loans store loans in
      (lend_end_vc, continue_with store)
  | Basic (Live _ | Echo _) -> ([], continue_with store)
  | Jump (Return returned) ->
      let ret_vc, ret_term =
        match returned with
        | Some operand ->
            let vc, term = read_operand ctx store operand in
            (vc, Some term)
        | None -> ([], None)
      in
      let prov_vc, store = havoc_provided_mut ctx store in
      let lend_end_vc, store = Store.finish_all_lends store in
      (ret_vc @ prov_vc @ lend_end_vc @ ctx.on_return store ret_term statement.origin, terminated)
  | Yield { mode; part } ->
      let yield_vc, lent_term, write_back = eval_yielded ctx store part in
      let on_yield_vc =
        match ctx.on_yield with
        | Some on_yield -> on_yield store mode lent_term write_back statement.origin
        | None -> []
      in
      (yield_vc @ on_yield_vc, terminated)
  | Jump Break ->
      ([], { fallthrough = None; breaks = [ { path = []; store } ]; continues = []; cancels = [] })
  | Jump Continue ->
      let vc = match ctx.on_continue with Some check -> check store | None -> [] in
      (vc, terminated)
  | Jump Unreachable -> ([], terminated)
  | Jump Written_unreachable ->
      ( Vc.assert_check (Vc.make_check location Unreachable_reached (Logic.Boolean false)),
        terminated )
  | Jump Todo ->
      Theory.add_hole ctx.theory (ctx.source.key, location);
      ([], terminated)
  | Provide { target; provided; body; _ } -> (
      let provided_vc =
        List.concat_map (fun (p : Mir.provided) -> fst (read_operand ctx store p.value)) provided
      in
      let new_mut_places =
        List.filter_map
          (fun (p : Mir.provided) ->
            if p.mode <> Language.Mode.Mut then None
            else
              match p.value with
              | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> Some place
              | Immediate _ -> None)
          provided
      in
      let body_ctx = { ctx with provided_mut = new_mut_places @ ctx.provided_mut } in
      let body_vc, body_out = lower_block body_ctx store body in
      let havoc_exits exits =
        List.map
          (fun ({ path; store = exit_store } : exit) ->
            let _, havocked = havoc_provided_mut body_ctx exit_store in
            { path; store = havocked })
          exits
      in
      match body_out.value with
      | None ->
          ( provided_vc @ body_vc,
            {
              fallthrough = None;
              breaks = havoc_exits body_out.breaks;
              continues = body_out.continues;
              cancels = havoc_exits body_out.cancels;
            } )
      | Some (prefix, next_store, term) ->
          let prov_vc, next_store = havoc_provided_mut body_ctx next_store in
          let write_vc, final_store = write_place ctx next_store target term in
          ( provided_vc @ body_vc @ prov_vc @ write_vc,
            {
              fallthrough = Some (prefix, final_store);
              breaks = havoc_exits body_out.breaks;
              continues = body_out.continues;
              cancels = havoc_exits body_out.cancels;
            } ))
  | Fork { branches; _ } ->
      let branch_results =
        List.map
          (fun (branch : Mir.block) ->
            let b_vc, b_out =
              lower_statements ctx { store with element_accesses = [] } branch.statements
            in
            let modified = collect_modified_keys ctx store [ branch ] in
            (b_vc, b_out, modified))
          branches
      in
      let fork_vc =
        Vc.branch
          (List.map
             (fun (b_vc, _, _) -> ({ guard = Logic.Boolean true; body = b_vc } : Vc.arm))
             branch_results)
      in
      let all_accesses =
        List.concat_map
          (fun (_, b_out, _) ->
            let ft =
              match b_out.fallthrough with Some (_, s) -> s.Store.element_accesses | None -> []
            in
            let cn =
              List.concat_map
                (fun ({ store = s; _ } : exit) -> s.Store.element_accesses)
                b_out.cancels
            in
            ft @ cn)
          branch_results
      in
      let apply_modified acc (b_store : Store.t) modified =
        List.fold_left
          (fun s key ->
            match key with
            | Locals.Core_local Self -> (
                match (b_store.self, b_store.self_type) with
                | Some term, Some ty ->
                    let s = Store.bind_self s ty term in
                    if Store.is_known_valid b_store ty term then Store.note_valid s ty term else s
                | _ -> s)
            | _ -> (
                match (Locals.find_opt key b_store.locals, Locals.find_opt key b_store.types) with
                | Some term, Some ty ->
                    let s = Store.bind s key ty term in
                    if Store.is_known_valid b_store ty term then Store.note_valid s ty term else s
                | _ -> s))
          acc modified
      in
      let joined_store =
        List.fold_left
          (fun acc (_, b_out, modified) ->
            let acc =
              match b_out.fallthrough with
              | None -> acc
              | Some (_, b_store) -> apply_modified acc b_store modified
            in
            List.fold_left
              (fun acc ({ store = c_store; _ } : exit) -> apply_modified acc c_store modified)
              acc b_out.cancels)
          { store with element_accesses = all_accesses @ store.element_accesses }
          branch_results
      in
      let all_cancels =
        List.concat_map (fun (_, (b_out : outcome), _) -> b_out.cancels) branch_results
      in
      let prov_vc, joined_store =
        if all_cancels <> [] && ctx.provided_mut <> [] then havoc_provided_mut ctx joined_store
        else ([], joined_store)
      in
      let alias_vc = check_disjoint_accesses ctx joined_store in
      let all_terminated =
        all_cancels = []
        && List.for_all (fun (_, b_out, _) -> Option.is_none b_out.fallthrough) branch_results
      in
      if all_terminated then (fork_vc @ prov_vc @ alias_vc, terminated)
      else (fork_vc @ prov_vc @ alias_vc, continue_with joined_store)
  | Resume { winner; exits } -> (
      let winner_vc, winner_term = read_root ctx store (Local winner) in
      let arm_results =
        List.mapi
          (fun index (exit : Mir.early_exit) ->
            let guard = Logic.equal winner_term (Logic.int (index + 1)) in
            let arm_store =
              match exit.returned with
              | Some ret_local ->
                  let key = Locals.make_key ctx.infos ret_local in
                  if Locals.mem key store.locals then store
                  else
                    let ty =
                      Encoding.substitute_type env ctx.substitution ctx.infos.(ret_local).type_
                    in
                    let fresh =
                      Logic.Symbol
                        (Symbols.fresh (Theory.symbols ctx.theory) "resume.ret"
                           (Encoding.sort_of ty))
                    in
                    Store.note_valid (Store.bind store key ty fresh) ty fresh
              | None -> store
            in
            let vc, out = lower_statements ctx arm_store exit.resumed.statements in
            (guard, vc, out))
          exits
      in
      let normal_guard = Logic.equal winner_term (Logic.int 0) in
      let branch_vc =
        Vc.branch
          (List.map (fun (guard, body, _) -> ({ guard; body } : Vc.arm)) arm_results
          @ [ { guard = normal_guard; body = [] } ])
      in
      let live_exits =
        (normal_guard, store)
        :: List.filter_map
             (fun (guard, _, out) ->
               Option.map
                 (fun (prefix, s) -> (Logic.conjunction (guard :: prefix), s))
                 out.fallthrough)
             arm_results
      in
      let breaks =
        List.concat_map
          (fun (guard, _, (out : outcome)) -> guard_exits guard out.breaks)
          arm_results
      in
      let cancels =
        List.concat_map
          (fun (guard, _, (out : outcome)) -> guard_exits guard out.cancels)
          arm_results
      in
      match merge_exit_stores live_exits with
      | None -> (winner_vc @ branch_vc, { fallthrough = None; breaks; continues = []; cancels })
      | Some post_store ->
          let exit_guard = Logic.disjunction (List.map fst live_exits) in
          ( winner_vc @ branch_vc @ Vc.guard exit_guard,
            { fallthrough = Some ([ exit_guard ], post_store); breaks; continues = []; cancels } ))
  | Jump (Cancel { winner; number; returned; _ }) ->
      let ret_vc, cancel_store =
        match returned with
        | Some (op, target_local) ->
            let vc, term = read_operand ctx store op in
            let ty = Encoding.substitute_type env ctx.substitution ctx.infos.(target_local).type_ in
            let key = Locals.make_key ctx.infos target_local in
            (vc, Store.bind store key ty term)
        | None -> ([], store)
      in
      let winner_key = Locals.make_key ctx.infos winner in
      let winner_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(winner).type_ in
      let cancel_store = Store.bind cancel_store winner_key winner_ty (Logic.int number) in
      let prov_vc, cancel_store = havoc_provided_mut ctx cancel_store in
      ( ret_vc @ prov_vc,
        {
          fallthrough = None;
          breaks = [];
          continues = [];
          cancels = [ { path = []; store = cancel_store } ];
        } )

let lower_body theory ~source ~substitution ~is_ghost ~is_update_step ?derived_default_for
    ?(lambdas = [||]) ?(callbacks = []) ~termination ~on_return ?on_yield store (body : Mir.body) =
  let ctx =
    {
      theory;
      source;
      substitution;
      is_ghost;
      is_update_step;
      derived_default_for;
      lambdas;
      callbacks;
      termination;
      infos = body.locals;
      provided_mut = [];
      on_return;
      on_yield;
      on_continue = None;
    }
  in
  let vc, out = lower_statements ctx store body.code.statements in
  match out.fallthrough with
  | None -> vc
  | Some _ -> Env.raise_bug "a body whose end control reaches"
