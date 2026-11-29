type on_return = Store.t -> Logic.term option -> Core.origin -> Vc.block

type context = {
  theory : Theory.t;
  source : Env.source;
  substitution : Types.substitution;
  is_ghost : bool;
  infos : Mir.local_info array;
  on_return : on_return;
}

type outcome = Continue of Store.t | Terminated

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
                ( Vc.assume_all assumes
                  @ Vc.assert_check
                      (Vc.make_check location
                         (Invariant_may_fail { type_ = ty; moment = Built_here })
                         goal)
                  @ Vc.assume (Theory.make_validity ctx.theory ty built),
                  Store.note_valid store ty built )
        in
        (fields_vc @ valid_vc, store, built)
  | Array _ -> Env.raise_unsupported location (Literal_of result_type)
  | Function_value _ | Lambda _ -> Env.raise_unsupported location Unreadable_function_value
  | Specification _ -> Env.raise_unsupported location Specification_function

let rec lower_statements (ctx : context) (store : Store.t) (statements : Mir.statement list) :
    Vc.block * outcome =
  match statements with
  | [] -> ([], Continue store)
  | statement :: rest -> (
      let vc, outcome = lower_statement ctx store statement in
      match outcome with
      | Terminated -> (vc, Terminated)
      | Continue next_store ->
          let rest_vc, final_outcome = lower_statements ctx next_store rest in
          (vc @ rest_vc, final_outcome))

and lower_block (ctx : context) (store : Store.t) (block : Mir.block) :
    Vc.block * (Store.t * Logic.term) option =
  let vc, outcome = lower_statements ctx store block.statements in
  match outcome with
  | Terminated -> (vc, None)
  | Continue next_store -> (
      match block.value with
      | Some value ->
          let val_vc, term = read_operand ctx next_store value in
          (vc @ val_vc, Some (next_store, term))
      | None -> Env.raise_bug "a block with no value, whose end control reaches")

and merge_two_arms ~condition (then_vc, then_out) (else_vc, else_out) :
    Vc.block * (Store.t * Logic.term) option =
  match (then_out, else_out) with
  | None, None ->
      ( Vc.branch
          [
            { guard = condition; body = then_vc }; { guard = Logic.not_ condition; body = else_vc };
          ],
        None )
  | Some (then_store, then_val), None ->
      ( Vc.branch [ { guard = Logic.not_ condition; body = else_vc } ] @ Vc.guard condition @ then_vc,
        Some (then_store, then_val) )
  | None, Some (else_store, else_val) ->
      ( Vc.branch [ { guard = condition; body = then_vc } ]
        @ Vc.guard (Logic.not_ condition)
        @ else_vc,
        Some (else_store, else_val) )
  | Some (then_store, then_val), Some (else_store, else_val) ->
      ( Vc.branch
          [
            { guard = condition; body = then_vc }; { guard = Logic.not_ condition; body = else_vc };
          ],
        Some (Store.merge ~condition then_store else_store, Logic.ite condition then_val else_val)
      )

and lower_choice (ctx : context) (store : Store.t) (choice : Mir.choice) :
    Vc.block * (Store.t * Logic.term) option =
  match choice with
  | Conditional { condition; then_; else_ } -> (
      let cond_vc, cond_out = lower_block ctx store condition in
      match cond_out with
      | None -> (cond_vc, None)
      | Some (after_cond, test) ->
          let then_res = lower_block ctx after_cond then_ in
          let else_res = lower_block ctx after_cond else_ in
          let branch_vc, merged = merge_two_arms ~condition:test then_res else_res in
          (cond_vc @ branch_vc, merged))
  | Connective { connective; left; right } -> (
      let left_vc, left_out = lower_block ctx store left in
      match left_out with
      | None -> (left_vc, None)
      | Some (after_left, left_val) ->
          let reads_right =
            match connective with And | Implies -> left_val | Or -> Logic.not_ left_val
          in
          let right_vc, right_out = lower_block ctx after_left right in
          let short_circuit_val = Logic.Boolean (connective <> And) in
          let right_combined =
            Option.map
              (fun (right_store, right_val) ->
                let combined =
                  match connective with
                  | And -> Logic.( &&& ) left_val right_val
                  | Or -> Logic.( ||| ) left_val right_val
                  | Implies -> Logic.( ==> ) left_val right_val
                in
                (right_store, combined))
              right_out
          in
          let branch_vc, merged =
            merge_two_arms ~condition:reads_right (right_vc, right_combined)
              ([], Some (after_left, short_circuit_val))
          in
          (left_vc @ branch_vc, merged))
  | Cases cases ->
      let rec lower_cases current = function
        | [] -> Env.raise_bug "a `match` with no case"
        | [ (case : Mir.case) ] -> (
            let test_vc, test_out = lower_block ctx current case.tests in
            match test_out with
            | None -> (test_vc, None)
            | Some (after_test, matched) -> (
                match case.guard with
                | Some guard -> (
                    let guard_vc, guard_out = lower_block ctx after_test guard in
                    match guard_out with
                    | None -> (test_vc @ Vc.guard matched @ guard_vc, None)
                    | Some (after_guard, holds) ->
                        let val_vc, val_out = lower_block ctx after_guard case.value in
                        (test_vc @ Vc.guard matched @ guard_vc @ Vc.guard holds @ val_vc, val_out))
                | None ->
                    let val_vc, val_out = lower_block ctx after_test case.value in
                    (test_vc @ Vc.guard matched @ val_vc, val_out)))
        | (case : Mir.case) :: later -> (
            let test_vc, test_out = lower_block ctx current case.tests in
            match test_out with
            | None -> (test_vc, None)
            | Some (after_test, matched) -> (
                match case.guard with
                | None ->
                    let val_res = lower_block ctx after_test case.value in
                    let rest_res = lower_cases after_test later in
                    let branch_vc, merged = merge_two_arms ~condition:matched val_res rest_res in
                    (test_vc @ branch_vc, merged)
                | Some guard -> (
                    let guard_vc, guard_out = lower_block ctx after_test guard in
                    match guard_out with
                    | None ->
                        let rest_vc, rest_out = lower_cases after_test later in
                        ( test_vc
                          @ Vc.branch [ { guard = matched; body = guard_vc } ]
                          @ Vc.guard (Logic.not_ matched)
                          @ rest_vc,
                          rest_out )
                    | Some (after_guard, holds) ->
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
                        (test_vc @ guard_branch_vc @ case_vc, merged))))
      in
      lower_cases store cases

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
  let call_vc, store, result =
    Calls.apply ctx.theory ~source:ctx.source ~substitution:ctx.substitution ~is_ghost:ctx.is_ghost
      store ~origin:call.origin ~result_type callee values
  in
  match destination with
  | Some target ->
      let write_vc, store = write_place ctx store target result in
      (args_vc @ call_vc @ write_vc, Continue store)
  | None -> (args_vc @ call_vc, Continue store)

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
      ([], Continue store)
  | Basic (Assign { target; value }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let rv_vc, store, term = lower_rvalue ctx store value ~origin:statement.origin ~result_type in
      let write_vc, store = write_place ctx store target term in
      (rv_vc @ write_vc, Continue store)
  | Basic (Call { destination; call }) -> lower_call ctx store ~destination call
  | Choose { target; choice } -> (
      let choice_vc, choice_out = lower_choice ctx store choice in
      match choice_out with
      | None -> (choice_vc, Terminated)
      | Some (next_store, term) ->
          let write_vc, final_store = write_place ctx next_store target term in
          (choice_vc @ write_vc, Continue final_store))
  | Basic (Assert condition) ->
      let vc, term = read_operand ctx store condition in
      let obligation : Catalog.Prover.obligation =
        match statement.origin with
        | Written _ -> Assertion_may_fail { clause = Env.quote ctx.source statement.origin }
        | Desugared _ -> Desugared_assertion_may_fail { call = { at = location; callee = None } }
      in
      let check = Vc.make_check location obligation term in
      (vc @ Vc.assert_check check @ Vc.assume term, Continue store)
  | Basic (Ghost_assert { condition; by_bit_vector = false }) ->
      let spec_ctx =
        Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution
          ~holds_when:condition.holds_when store
      in
      let ev = Spec.eval spec_ctx condition in
      let check =
        Vc.make_check ~holds_when:condition.holds_when
          (Env.locate env ctx.source condition.origin)
          (Assertion_may_fail { clause = Env.quote ctx.source condition.origin })
          ev.term
      in
      ( Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check
        @ Vc.assume ev.term,
        Continue store )
  | Basic (Proof code) ->
      let proof_ctx =
        { ctx with is_ghost = true; infos = code.body.locals; on_return = (fun _ _ _ -> []) }
      in
      let proof_vc, _ = lower_statements proof_ctx store code.body.code.statements in
      (proof_vc, Continue store)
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
      (checks_vc, Continue (Store.remove_locals store keys))
  | Basic (Live _ | Loan_start _ | Loan_end _ | Echo _) -> ([], Continue store)
  | Jump (Return returned) ->
      let ret_vc, ret_term =
        match returned with
        | Some operand ->
            let vc, term = read_operand ctx store operand in
            (vc, Some term)
        | None -> ([], None)
      in
      (ret_vc @ ctx.on_return store ret_term statement.origin, Terminated)
  | Jump Unreachable -> ([], Terminated)
  | Jump Written_unreachable ->
      ( Vc.assert_check (Vc.make_check location Unreachable_reached (Logic.Boolean false)),
        Terminated )
  | Jump Todo ->
      Theory.add_hole ctx.theory (ctx.source.key, location);
      ([], Terminated)
  | Basic (Lend _ | Ghost_assert { by_bit_vector = true; _ } | Evaluated_assert _)
  | Assert_by_bit_vector _ | While _ | For _ | Fork _ | Provide _ | Resume _ | Yield _
  | Jump (Break | Continue | Cancel _) ->
      Env.raise_unsupported location Specification_function

let lower_body theory ~source ~substitution ~is_ghost ~on_return store (body : Mir.body) =
  let ctx = { theory; source; substitution; is_ghost; infos = body.locals; on_return } in
  let vc, outcome = lower_statements ctx store body.code.statements in
  match outcome with
  | Terminated -> vc
  | Continue _ -> Env.raise_bug "a body whose end control reaches"
