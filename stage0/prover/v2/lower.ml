type on_return = Store.t -> Logic.term option -> Core.origin -> Vc.block

type context = {
  theory : Theory.t;
  source : Env.source;
  substitution : Types.substitution;
  is_ghost : bool;
  is_update_step : bool;
  derived_default_for : Types.ty option;
  termination : Termination.t option;
  infos : Mir.local_info array;
  on_return : on_return;
  on_continue : (Store.t -> Vc.block) option;
}

type exit = { path : Logic.term list; store : Store.t }

type outcome = {
  fallthrough : (Logic.term list * Store.t) option;
  breaks : exit list;
  continues : exit list;
}

type block_outcome = {
  value : (Logic.term list * Store.t * Logic.term) option;
  breaks : exit list;
  continues : exit list;
}

let continue_with store = { fallthrough = Some ([], store); breaks = []; continues = [] }
let terminated = { fallthrough = None; breaks = []; continues = [] }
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

let read_root (ctx : context) (store : Store.t) (root : Mir.root) =
  let env = Theory.env ctx.theory in
  match root with
  | Constant { path; substitution } ->
      let combined = Types.substitute_substitution ctx.substitution substitution in
      Theory.evaluate_constant ctx.theory path combined
  | Literal { value; type_ } ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      Logic.Symbol (Logic.Symbol.Literal { type_ = ty; value })
  | Local local -> (
      match Locals.make_key ctx.infos local with
      | Core_local Self -> (
          match store.self with
          | Some self -> self
          | None ->
              Env.raise_bug "`%s` reads `self` outside a method"
                (Resolve.Names.show_key ctx.source.key))
      | key -> (
          match Locals.find_opt key store.locals with
          | Some term -> term
          | None ->
              Env.raise_bug "`%s` reads an unbound local" (Resolve.Names.show_key ctx.source.key)))

let read_resolved (ctx : context) (store : Store.t) (place : Mir.place) : Vc.block * Logic.term =
  let env = Theory.env ctx.theory in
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
        | Element _ | Range _ -> Env.raise_unsupported Whole_definition (Elements_of base_type))
      ([], [], read_root ctx store place.root)
      place.projections
  in
  (vc, term)

let read_place (ctx : context) (store : Store.t) (place : Mir.place) : Vc.block * Logic.term =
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

let write_resolved (ctx : context) (store : Store.t) (place : Mir.place) (value : Logic.term) :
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
        | [] -> value
        | (projection : Mir.projection) :: rest -> (
            let base = { place with projections = prefix } in
            let base_type = Encoding.compute_place_type env ctx.substitution ctx.infos base in
            let next_prefix = prefix @ [ projection ] in
            match projection with
            | Field field ->
                let inner_before = Encoding.select_field env base_type None field current in
                let inner_after = rebuild next_prefix inner_before rest in
                Encoding.replace_field env base_type None field current inner_after
            | Variant_field { variant; field } ->
                let inner_before =
                  Encoding.select_field env base_type (Some variant) field current
                in
                let inner_after = rebuild next_prefix inner_before rest in
                Encoding.replace_field env base_type (Some variant) field current inner_after
            | Element _ | Range _ -> Env.raise_unsupported Whole_definition (Elements_of base_type))
      in
      let current = read_root ctx store place.root in
      let updated = rebuild [] current projections in
      let store = Store.mark_changed store local in
      let store =
        match key with
        | Core_local Self -> Store.bind_self store root_ty updated
        | _ -> Store.bind store key root_ty updated
      in
      ([], store)

let write_place (ctx : context) (store : Store.t) (place : Mir.place) (value : Logic.term) :
    Vc.block * Store.t =
  match resolve_aliases ctx store place with
  | [ (_, resolved) ] -> write_resolved ctx store resolved value
  | alternatives ->
      List.fold_left
        (fun (vc, store) (condition, resolved) ->
          let write_vc, updated = write_resolved ctx store resolved value in
          (vc @ write_vc, Store.merge ~condition updated store))
        ([], store) alternatives

let read_operand (ctx : context) (store : Store.t) (operand : Mir.operand) : Vc.block * Logic.term =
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
  | Array _ -> Env.raise_unsupported location (Literal_of result_type)
  | Function_value _ | Lambda _ -> Env.raise_unsupported location Unreadable_function_value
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
    | Provide { target; body; _ } ->
        add_place target;
        scan_block body
    | Fork { branches; _ } -> List.iter scan_block branches
    | Resume { exits; _ } ->
        List.iter (fun (exit : Mir.early_exit) -> scan_block exit.resumed) exits
    | Assert_by_bit_vector { code; _ } -> scan_block code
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
            } ))

and lower_block (ctx : context) (store : Store.t) (block : Mir.block) : Vc.block * block_outcome =
  let vc, out = lower_statements ctx store block.statements in
  match out.fallthrough with
  | None -> (vc, { value = None; breaks = out.breaks; continues = out.continues })
  | Some (prefix, next_store) -> (
      match block.value with
      | Some value ->
          let val_vc, term = read_operand ctx next_store value in
          ( vc @ val_vc,
            {
              value = Some (prefix, next_store, term);
              breaks = out.breaks;
              continues = out.continues;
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
  match (then_out.value, else_out.value) with
  | None, None ->
      ( Vc.branch
          [
            { guard = condition; body = then_vc }; { guard = Logic.not_ condition; body = else_vc };
          ],
        { value = None; breaks; continues } )
  | Some (then_prefix, then_store, then_val), None ->
      ( Vc.branch [ { guard = Logic.not_ condition; body = else_vc } ] @ Vc.guard condition @ then_vc,
        { value = Some (condition :: then_prefix, then_store, then_val); breaks; continues } )
  | None, Some (else_prefix, else_store, else_val) ->
      ( Vc.branch [ { guard = condition; body = then_vc } ]
        @ Vc.guard (Logic.not_ condition)
        @ else_vc,
        {
          value = Some (Logic.not_ condition :: else_prefix, else_store, else_val);
          breaks;
          continues;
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
              ([], { value = Some ([], after_left, short_circuit_val); breaks = []; continues = [] })
          in
          ( left_vc @ branch_vc,
            {
              value =
                Option.map
                  (fun (prefix, s, v) -> (prepend_path left_prefix prefix, s, v))
                  merged.value;
              breaks = left_out.breaks @ prepend_exits left_prefix merged.breaks;
              continues = left_out.continues @ prepend_exits left_prefix merged.continues;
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
      let iteration_vc =
        Vc.scope (Vc.guard cond_term @ head_measure_vc @ body_vc @ fallthrough_vc)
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
      let normal_vc = Vc.scope (Vc.guard (Logic.not_ cond_term) @ failed_vc) in
      let prefix_vc =
        entry_inv_vc @ havoc_vc @ assume_inv_vc @ cond_vc @ iteration_vc @ normal_vc
      in
      match merge_exit_stores all_exits with
      | None -> (prefix_vc, terminated)
      | Some post_store ->
          ( prefix_vc @ Vc.guard exit_guard,
            { fallthrough = Some ([ exit_guard ], post_store); breaks = []; continues = [] } ))

and lower_for (ctx : context) (store : Store.t) ~(loop : Mir.loop) ~(iteration : Mir.iteration)
    ~(part : Mir.local) ~(elements : Mir.elements option) ~(bindings : Mir.block)
    ~(body : Mir.block) : Vc.block * outcome =
  let env = Theory.env ctx.theory in
  let symbols = Theory.symbols ctx.theory in
  let loop_location = Env.locate env ctx.source loop.origin in
  let invariants = extract_loop_invariants loop in
  let decreases = extract_loop_decreases loop in
  let part_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(part).type_ in
  let part_key = Locals.make_key ctx.infos part in
  let visited_ty = Encoding.make_sequence_type part_ty in
  let visited_sort = Encoding.sort_of visited_ty in
  let seq_len_sym =
    Logic.Symbol.Function
      {
        callee = Well_known.make_method_path Sequence_length;
        type_arguments = [ Types.Type part_ty ];
      }
  in
  let seq_len term = Logic.Apply (seq_len_sym, [ term ]) in
  let empty_visited = Logic.Symbol (Symbols.fresh symbols "visited.empty" visited_sort) in
  let entry_visited_vc = Vc.assume (Logic.equal (seq_len empty_visited) (Logic.int 0)) in
  let entry_store_with_visited = Store.with_visited store (Some empty_visited) in
  let entry_inv_vc = assert_loop_invariants ctx entry_store_with_visited On_entry invariants in
  let modified_keys =
    let extra =
      match iteration with
      | Pull { cursor = { root = Local cursor_local; _ }; _ } ->
          [ Locals.make_key ctx.infos cursor_local ]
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
  let bind_lent_element iter_store =
    match elements with
    | Some { element = Lent_by_call lent_local; _ } ->
        let lent_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(lent_local).type_ in
        let lent_key = Locals.make_key ctx.infos lent_local in
        let lent_term =
          Logic.Symbol (Symbols.fresh symbols "loop.element" (Encoding.sort_of lent_ty))
        in
        let valid = Theory.make_validity ctx.theory lent_ty lent_term in
        ( Vc.assume valid,
          Store.note_valid (Store.bind iter_store lent_key lent_ty lent_term) lent_ty lent_term )
    | _ -> ([], iter_store)
  in
  let make_back_edge head_measures (next_store : Store.t) =
    let next_visited = Logic.Symbol (Symbols.fresh symbols "visited.next" visited_sort) in
    let step_visited_vc =
      Vc.assume (Logic.equal (seq_len next_visited) (Logic.add head_len (Logic.int 1)))
    in
    let next_store = Store.with_visited next_store (Some next_visited) in
    let inv_vc = assert_loop_invariants ctx next_store After_iteration invariants in
    let term_vc =
      match head_measures with
      | Some (formulas, before_terms) ->
          let m_vc, after_terms = eval_loop_measures ctx next_store formulas in
          m_vc
          @ Vc.assert_check
              (Vc.make_check loop_location Loop_measure_may_not_decrease
                 (Logic.decreases_lexicographically before_terms after_terms))
      | None -> []
    in
    step_visited_vc @ inv_vc @ term_vc
  in
  match iteration with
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
      let visited_bounds_vc =
        Vc.assume Logic.(less_equal (int 0) head_len &&& less_equal head_len total_count)
      in
      let assume_inv_vc = assume_loop_invariants ctx loop_store invariants in
      let has_more = Logic.less head_len total_count in
      let current_part = Logic.add start_term head_len in
      let iter_store =
        Store.note_valid (Store.bind loop_store part_key part_ty current_part) part_ty current_part
      in
      let lent_vc, iter_store = bind_lent_element iter_store in
      let head_measure_vc, head_measures =
        match decreases with
        | Some formulas ->
            let vc, terms = eval_loop_measures ctx iter_store formulas in
            (vc, Some (formulas, terms))
        | None -> ([], None)
      in
      let check_back_edge = make_back_edge head_measures in
      let body_ctx = { ctx with on_continue = Some check_back_edge } in
      let bind_vc, bind_out = lower_statements body_ctx iter_store bindings.statements in
      let body_vc, body_out =
        match bind_out.fallthrough with
        | None -> (bind_vc, bind_out)
        | Some (bind_prefix, after_bind) ->
            let b_vc, b_out = lower_statements body_ctx after_bind body.statements in
            ( bind_vc @ b_vc,
              {
                fallthrough =
                  Option.map (fun (p, s) -> (prepend_path bind_prefix p, s)) b_out.fallthrough;
                breaks = bind_out.breaks @ prepend_exits bind_prefix b_out.breaks;
                continues = [];
              } )
      in
      let fallthrough_vc =
        match body_out.fallthrough with
        | Some (_, next_store) -> check_back_edge next_store
        | None -> []
      in
      let iter_vc =
        Vc.scope
          (Vc.guard has_more
          @ Vc.assume (Encoding.make_in_range part_ty current_part)
          @ lent_vc @ head_measure_vc @ body_vc @ fallthrough_vc)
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
        { fallthrough = Some ([ exit_guard ], post_store); breaks = []; continues = [] } )
  | Pull { cursor; next; next_origin } ->
      let visited_bounds_vc = Vc.assume (Logic.less_equal (Logic.int 0) head_len) in
      let assume_inv_vc = assume_loop_invariants ctx loop_store invariants in
      let cursor_ty = Encoding.compute_place_type env ctx.substitution ctx.infos cursor in
      let option_ty =
        Types.Named { path = Well_known.make_path Option; arguments = [ Types.Type part_ty ] }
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
      let iter_store = Store.bind after_next part_key part_ty pulled_part in
      let lent_vc, iter_store = bind_lent_element iter_store in
      let head_measure_vc, head_measures =
        match decreases with
        | Some formulas ->
            let vc, terms = eval_loop_measures ctx iter_store formulas in
            (vc, Some (formulas, terms))
        | None -> ([], None)
      in
      let check_back_edge = make_back_edge head_measures in
      let body_ctx = { ctx with on_continue = Some check_back_edge } in
      let bind_vc, bind_out = lower_statements body_ctx iter_store bindings.statements in
      let body_vc, body_out =
        match bind_out.fallthrough with
        | None -> (bind_vc, bind_out)
        | Some (bind_prefix, after_bind) ->
            let b_vc, b_out = lower_statements body_ctx after_bind body.statements in
            ( bind_vc @ b_vc,
              {
                fallthrough =
                  Option.map (fun (p, s) -> (prepend_path bind_prefix p, s)) b_out.fallthrough;
                breaks = bind_out.breaks @ prepend_exits bind_prefix b_out.breaks;
                continues = [];
              } )
      in
      let fallthrough_vc =
        match body_out.fallthrough with
        | Some (_, next_store) -> check_back_edge next_store
        | None -> []
      in
      let iter_vc =
        Vc.scope (Vc.guard has_more @ lent_vc @ head_measure_vc @ body_vc @ fallthrough_vc)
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
        entry_visited_vc @ entry_inv_vc @ havoc_vc @ visited_bounds_vc @ assume_inv_vc @ cursor_vc
        @ next_vc @ iter_vc
      in
      let post_store = Option.get (merge_exit_stores all_exits) in
      ( prefix_vc @ Vc.guard exit_guard,
        { fallthrough = Some ([ exit_guard ], post_store); breaks = []; continues = [] } )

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
  let term_vc =
    match ctx.termination with
    | Some termination -> Termination.check_call termination ~origin:call.origin callee values
    | None -> []
  in
  let call_vc, store, result =
    Calls.apply ctx.theory ~source:ctx.source ~substitution:ctx.substitution ~is_ghost:ctx.is_ghost
      store ~origin:call.origin ~result_type callee values
  in
  match destination with
  | Some target ->
      let write_vc, store = write_place ctx store target result in
      (args_vc @ term_vc @ call_vc @ write_vc, continue_with store)
  | None -> (args_vc @ term_vc @ call_vc, continue_with store)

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
  | Basic (Assign { target; value }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let rv_vc, store, term = lower_rvalue ctx store value ~origin:statement.origin ~result_type in
      let write_vc, store = write_place ctx store target term in
      (rv_vc @ write_vc, continue_with store)
  | Basic (Call { destination; call }) -> lower_call ctx store ~destination call
  | Choose { target; choice } -> (
      let choice_vc, choice_out = lower_choice ctx store choice in
      match choice_out.value with
      | None ->
          ( choice_vc,
            { fallthrough = None; breaks = choice_out.breaks; continues = choice_out.continues } )
      | Some (prefix, next_store, term) ->
          let write_vc, final_store = write_place ctx next_store target term in
          ( choice_vc @ write_vc,
            {
              fallthrough = Some (prefix, final_store);
              breaks = choice_out.breaks;
              continues = choice_out.continues;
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
      (checks_vc, continue_with (Store.remove_locals store keys))
  | Basic (Live _ | Loan_start _ | Loan_end _ | Echo _) -> ([], continue_with store)
  | Jump (Return returned) ->
      let ret_vc, ret_term =
        match returned with
        | Some operand ->
            let vc, term = read_operand ctx store operand in
            (vc, Some term)
        | None -> ([], None)
      in
      (ret_vc @ ctx.on_return store ret_term statement.origin, terminated)
  | Jump Break -> ([], { fallthrough = None; breaks = [ { path = []; store } ]; continues = [] })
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
  | Basic (Lend _) | Fork _ | Provide _ | Resume _ | Yield _ | Jump (Cancel _) ->
      Env.raise_unsupported location Specification_function

let lower_body theory ~source ~substitution ~is_ghost ~is_update_step ?derived_default_for
    ~termination ~on_return store (body : Mir.body) =
  let ctx =
    {
      theory;
      source;
      substitution;
      is_ghost;
      is_update_step;
      derived_default_for;
      termination;
      infos = body.locals;
      on_return;
      on_continue = None;
    }
  in
  let vc, out = lower_statements ctx store body.code.statements in
  match out.fallthrough with
  | None -> vc
  | Some _ -> Env.raise_bug "a body whose end control reaches"
