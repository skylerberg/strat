type on_return = Lower_state.on_return
type on_yield = Lower_state.on_yield

let rec lower_statements (ctx : Lower_state.context) (store : Store.t)
    (statements : Mir.statement list) : Vc.block * Lower_state.outcome =
  match statements with
  | [] -> ([], Lower_state.continue_with store)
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
                  (fun (rest_prefix, final_store) ->
                    (Lower_state.prepend_path prefix rest_prefix, final_store))
                  rest_out.fallthrough;
              breaks = out.breaks @ Lower_state.prepend_exits prefix rest_out.breaks;
              continues = out.continues @ Lower_state.prepend_exits prefix rest_out.continues;
              cancels = out.cancels @ Lower_state.prepend_cancels prefix rest_out.cancels;
            } ))

and lower_block (ctx : Lower_state.context) (store : Store.t) (block : Mir.block) :
    Vc.block * Lower_state.block_outcome =
  let vc, out = lower_statements ctx store block.statements in
  match out.fallthrough with
  | None ->
      (vc, { value = None; breaks = out.breaks; continues = out.continues; cancels = out.cancels })
  | Some (prefix, next_store) -> (
      match block.value with
      | Some value ->
          let val_vc, term = Lower_state.read_operand ctx next_store value in
          ( vc @ val_vc,
            {
              value = Some (prefix, next_store, term);
              breaks = out.breaks;
              continues = out.continues;
              cancels = out.cancels;
            } )
      | None -> Env.raise_bug "a block with no value, whose end control reaches")

and merge_two_arms ~condition (then_vc, (then_out : Lower_state.block_outcome))
    (else_vc, (else_out : Lower_state.block_outcome)) : Vc.block * Lower_state.block_outcome =
  let breaks =
    Lower_state.guard_exits condition then_out.breaks
    @ Lower_state.guard_exits (Logic.not_ condition) else_out.breaks
  in
  let continues =
    Lower_state.guard_exits condition then_out.continues
    @ Lower_state.guard_exits (Logic.not_ condition) else_out.continues
  in
  let cancels =
    Lower_state.guard_cancels condition then_out.cancels
    @ Lower_state.guard_cancels (Logic.not_ condition) else_out.cancels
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

and lower_choice (ctx : Lower_state.context) (store : Store.t) (choice : Mir.choice) :
    Vc.block * Lower_state.block_outcome =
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
                  (fun (prefix, s, v) -> (Lower_state.prepend_path cond_prefix prefix, s, v))
                  merged.value;
              breaks = cond_out.breaks @ Lower_state.prepend_exits cond_prefix merged.breaks;
              continues =
                cond_out.continues @ Lower_state.prepend_exits cond_prefix merged.continues;
              cancels = cond_out.cancels @ Lower_state.prepend_cancels cond_prefix merged.cancels;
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
                  (fun (prefix, s, v) -> (Lower_state.prepend_path left_prefix prefix, s, v))
                  merged.value;
              breaks = left_out.breaks @ Lower_state.prepend_exits left_prefix merged.breaks;
              continues =
                left_out.continues @ Lower_state.prepend_exits left_prefix merged.continues;
              cancels = left_out.cancels @ Lower_state.prepend_cancels left_prefix merged.cancels;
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
                            breaks =
                              test_out.breaks
                              @ Lower_state.prepend_exits guard_prefix guard_out.breaks;
                            continues =
                              test_out.continues
                              @ Lower_state.prepend_exits guard_prefix guard_out.continues;
                            cancels =
                              test_out.cancels
                              @ Lower_state.prepend_cancels guard_prefix guard_out.cancels;
                          } )
                    | Some (g_prefix, after_guard, holds) ->
                        let val_vc, val_out = lower_block ctx after_guard case.value in
                        let val_prefix = guard_prefix @ g_prefix @ [ holds ] in
                        ( test_vc @ Vc.guard matched @ guard_vc @ Vc.guard holds @ val_vc,
                          {
                            value =
                              Option.map
                                (fun (vp, s, v) -> (Lower_state.prepend_path val_prefix vp, s, v))
                                val_out.value;
                            breaks =
                              test_out.breaks
                              @ Lower_state.prepend_exits guard_prefix guard_out.breaks
                              @ Lower_state.prepend_exits val_prefix val_out.breaks;
                            continues =
                              test_out.continues
                              @ Lower_state.prepend_exits guard_prefix guard_out.continues
                              @ Lower_state.prepend_exits val_prefix val_out.continues;
                            cancels =
                              test_out.cancels
                              @ Lower_state.prepend_cancels guard_prefix guard_out.cancels
                              @ Lower_state.prepend_cancels val_prefix val_out.cancels;
                          } ))
                | None ->
                    let val_vc, val_out = lower_block ctx after_test case.value in
                    let val_prefix = test_prefix @ [ matched ] in
                    ( test_vc @ Vc.guard matched @ val_vc,
                      {
                        value =
                          Option.map
                            (fun (vp, s, v) -> (Lower_state.prepend_path val_prefix vp, s, v))
                            val_out.value;
                        breaks =
                          test_out.breaks @ Lower_state.prepend_exits val_prefix val_out.breaks;
                        continues =
                          test_out.continues
                          @ Lower_state.prepend_exits val_prefix val_out.continues;
                        cancels =
                          test_out.cancels @ Lower_state.prepend_cancels val_prefix val_out.cancels;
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
                            (fun (vp, s, v) -> (Lower_state.prepend_path test_prefix vp, s, v))
                            merged.value;
                        breaks =
                          test_out.breaks @ Lower_state.prepend_exits test_prefix merged.breaks;
                        continues =
                          test_out.continues
                          @ Lower_state.prepend_exits test_prefix merged.continues;
                        cancels =
                          test_out.cancels @ Lower_state.prepend_cancels test_prefix merged.cancels;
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
                                (fun (vp, s, v) -> (Lower_state.prepend_path rest_prefix vp, s, v))
                                rest_out.value;
                            breaks =
                              test_out.breaks
                              @ Lower_state.prepend_exits (test_prefix @ [ matched ])
                                  guard_out.breaks
                              @ Lower_state.prepend_exits rest_prefix rest_out.breaks;
                            continues =
                              test_out.continues
                              @ Lower_state.prepend_exits (test_prefix @ [ matched ])
                                  guard_out.continues
                              @ Lower_state.prepend_exits rest_prefix rest_out.continues;
                            cancels =
                              test_out.cancels
                              @ Lower_state.prepend_cancels (test_prefix @ [ matched ])
                                  guard_out.cancels
                              @ Lower_state.prepend_cancels rest_prefix rest_out.cancels;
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
                                (fun (vp, s, v) -> (Lower_state.prepend_path test_prefix vp, s, v))
                                merged.value;
                            breaks =
                              test_out.breaks
                              @ Lower_state.prepend_exits (test_prefix @ [ matched ])
                                  guard_out.breaks
                              @ Lower_state.prepend_exits test_prefix merged.breaks;
                            continues =
                              test_out.continues
                              @ Lower_state.prepend_exits (test_prefix @ [ matched ])
                                  guard_out.continues
                              @ Lower_state.prepend_exits test_prefix merged.continues;
                            cancels =
                              test_out.cancels
                              @ Lower_state.prepend_cancels (test_prefix @ [ matched ])
                                  guard_out.cancels
                              @ Lower_state.prepend_cancels test_prefix merged.cancels;
                          } ))))
      in
      lower_cases store cases

and eval_yielded (ctx : Lower_state.context) (store : Store.t) (yielded : Mir.yielded) :
    Vc.block * Logic.term * (Store.t -> Logic.term -> Vc.block * Store.t) option =
  let env = Theory.env ctx.theory in
  match yielded with
  | Part operand ->
      let vc, term = Lower_state.read_operand ctx store operand in
      let write_back =
        match operand with
        | Borrow { place; _ } | Use { place; _ } | Take { place; _ } ->
            Some (fun end_store final_val -> Lower_state.write_place ctx end_store place final_val)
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

and havoc_provided_mut (ctx : Lower_state.context) (store : Store.t) : Vc.block * Store.t =
  if ctx.provided_mut = [] then ([], store)
  else
    let env = Theory.env ctx.theory in
    let symbols = Theory.symbols ctx.theory in
    List.fold_left
      (fun (vc, store) place ->
        let ty = Encoding.compute_place_type env ctx.substitution ctx.infos place in
        let fresh = Logic.Symbol (Symbols.fresh symbols "provided.mut" (Encoding.sort_of ty)) in
        let valid = Theory.make_validity ctx.theory ty fresh in
        let write_vc, store = Lower_state.write_place ctx store place fresh in
        (vc @ Vc.assume valid @ write_vc, Store.note_valid store ty fresh))
      ([], store) ctx.provided_mut

and lower_lend (ctx : Lower_state.context) (store : Store.t) ~(part : Mir.local) (call : Mir.call) :
    Vc.block * Lower_state.outcome =
  let env = Theory.env ctx.theory in
  let part_key = Locals.make_key ctx.infos part in
  let part_declared_type =
    Encoding.substitute_declared_type env ctx.substitution ctx.infos.(part).type_
  in
  let part_type = Types.erase_views part_declared_type in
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
  let is_recursive =
    match callee.target with
    | Definition def ->
        List.exists (Path.equal def.path) (env.lookups.list_recursion_group env.current)
    | _ -> false
  in
  let args_vc, store, values =
    List.fold_left
      (fun (vc, store, acc) (position, (argument : Mir.argument)) ->
        let arg_vc, term = Lower_state.read_operand ctx store argument.value in
        let acc_vc, store = Lower_state.record_operand_accesses ctx store argument.value in
        let passed_place =
          match (argument.mode, argument.value) with
          | Mut, Borrow { place; _ } -> Some (Lower_state.make_passed_place ctx place)
          | _ -> None
        in
        let declared_type =
          Encoding.substitute_declared_type env ctx.substitution
            (Mir.extract_operand_type argument.value)
        in
        let ty = Types.erase_views declared_type in
        let passed : Calls.passed =
          { position; mode = argument.mode; passed_place; type_ = ty; declared_type; term }
        in
        (vc @ arg_vc @ acc_vc, store, acc @ [ passed ]))
      ([], store, [])
      (List.mapi (fun i a -> (i, a)) call.arguments)
  in
  let callback_args_vc =
    Lambdas.verify_callback_arguments ~lower_statements ctx store callee call values
  in
  let term_vc =
    match ctx.termination with
    | Some termination -> Termination.check_call termination ~origin:call.origin callee values
    | None -> []
  in
  let lend_vc, store, lent_term =
    Calls.apply_lend ctx.theory ?charges:ctx.charges ~is_recursive ~source:ctx.source
      ~substitution:ctx.substitution ~is_ghost:ctx.is_ghost store ~origin:call.origin ~part_key
      ~part_type ~declared_part_type:part_declared_type ~mode:lend_mode callee values
  in
  let alias_vc, store =
    match (callee.target, call.arguments) with
    | ( Intrinsic { operation = Lend Storage_at; _ },
        [ { value = Borrow { place = { root = Local _; _ }; _ }; _ }; { value = idx_op; _ } ] ) ->
        let _, idx_term = Lower_state.read_operand ctx store idx_op in
        Lower_state.note_element_access ctx store ~node:call.node ~origin:call.origin
          (Store.Single idx_term)
    | _ -> ([], store)
  in
  let prov_vc, store =
    if ctx.provided_mut <> [] && Env.remove_panic callee.uses <> Types.no_capabilities then
      havoc_provided_mut ctx store
    else ([], store)
  in
  let store = Store.bind store part_key part_type lent_term in
  ( args_vc @ callback_args_vc @ term_vc @ lend_vc @ alias_vc @ prov_vc,
    Lower_state.continue_with store )

and lower_call (ctx : Lower_state.context) (store : Store.t) ~destination (call : Mir.call) :
    Vc.block * Lower_state.outcome =
  let env = Theory.env ctx.theory in
  let declared_result_type =
    match destination with
    | Some (target : Mir.place) -> (
        match target.projections with
        | [] -> (
            match target.root with
            | Local local ->
                Encoding.substitute_declared_type env ctx.substitution ctx.infos.(local).type_
            | _ -> Encoding.compute_place_type env ctx.substitution ctx.infos target)
        | _ -> Encoding.compute_place_type env ctx.substitution ctx.infos target)
    | None -> Types.unit
  in
  let result_type = Types.erase_views declared_result_type in
  let callee =
    Callee.resolve env ctx.substitution call.callee.target ~lends:None ~uses:call.callee.uses
  in
  let is_recursive =
    match callee.target with
    | Definition def ->
        List.exists (Path.equal def.path) (env.lookups.list_recursion_group env.current)
    | _ -> false
  in
  let args_vc, store, values =
    List.fold_left
      (fun (vc, store, acc) (position, (argument : Mir.argument)) ->
        let arg_vc, term = Lower_state.read_operand ctx store argument.value in
        let acc_vc, store = Lower_state.record_operand_accesses ctx store argument.value in
        let passed_place =
          match (argument.mode, argument.value) with
          | Mut, Borrow { place; _ } -> Some (Lower_state.make_passed_place ctx place)
          | _ -> None
        in
        let declared_type =
          Encoding.substitute_declared_type env ctx.substitution
            (Mir.extract_operand_type argument.value)
        in
        let ty = Types.erase_views declared_type in
        let passed : Calls.passed =
          { position; mode = argument.mode; passed_place; type_ = ty; declared_type; term }
        in
        (vc @ arg_vc @ acc_vc, store, acc @ [ passed ]))
      ([], store, [])
      (List.mapi (fun i a -> (i, a)) call.arguments)
  in
  let callback_args_vc =
    Lambdas.verify_callback_arguments ~lower_statements ctx store callee call values
  in
  let term_vc =
    match ctx.termination with
    | Some termination -> Termination.check_call termination ~origin:call.origin callee values
    | None -> []
  in
  let call_vc, store, result =
    match (callee.target, call.callee.target) with
    | Callee.Function_value, Core.Indirect callee_op ->
        let location = Env.locate env ctx.source call.origin in
        let callee_vc, callee_term = Lower_state.read_operand ctx store callee_op in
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
        let havoc_vc, finalize_muts, store, exit_values =
          if not has_mut then
            ( [],
              (fun s -> ([], s)),
              store,
              List.map (fun (p : Calls.passed) -> (p.position, p.term)) values )
          else
            let vc, fins, store, exits =
              List.fold_left
                (fun (vc, fins, store, exits) (passed : Calls.passed) ->
                  if passed.mode <> Language.Mode.Mut then
                    (vc, fins, store, exits @ [ (passed.position, passed.term) ])
                  else
                    match passed.passed_place with
                    | Some place ->
                        let fresh =
                          Logic.Symbol
                            (Symbols.fresh (Theory.symbols ctx.theory) "cb_mut"
                               (Encoding.sort_of passed.type_))
                        in
                        let valid = Theory.make_validity ctx.theory passed.type_ fresh in
                        let stage = place.write store fresh in
                        ( vc @ Vc.assume valid @ stage.setup,
                          stage.finalize :: fins,
                          Store.note_valid stage.store passed.type_ fresh,
                          exits @ [ (passed.position, fresh) ] )
                    | None -> (vc, fins, store, exits @ [ (passed.position, passed.term) ]))
                ([], [], store, []) values
            in
            let finalize_all end_store =
              List.fold_left
                (fun (acc_vc, acc_s) fin ->
                  let f_vc, next_s = fin acc_s in
                  (acc_vc @ f_vc, next_s))
                ([], end_store) (List.rev fins)
            in
            (vc, finalize_all, store, exits)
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
            (Lambdas.make_callback_ensures_term callee_term (Encoding.sort_of callee_ty) arg_specs
               result_type result)
        in
        let res_valid = Theory.make_validity ctx.theory result_type result in
        let fin_vc, after_cb_store = finalize_muts (Store.note_valid store result_type result) in
        let cost_vc, after_cb_store =
          match (ctx.charges, callee_ty) with
          | Some tracker, Types.Function fn_ty when not ctx.is_ghost ->
              let charge_values =
                List.map
                  (fun (p : Calls.passed) : Charges.passed ->
                    {
                      position = p.position;
                      mode = p.mode;
                      type_ = p.type_;
                      declared_type = p.declared_type;
                      term = p.term;
                    })
                  values
              in
              Charges.spend_indirect_call tracker ~before:store ~after:after_cb_store ~location
                fn_ty callee_term charge_values ~changed:exit_values
                ~result_type:declared_result_type ~result
          | _ -> ([], after_cb_store)
        in
        ( callee_vc @ cb_req_vc @ havoc_vc @ Vc.assume res_valid @ cb_ens_vc @ cb_rel_vc @ fin_vc
          @ cost_vc,
          after_cb_store,
          result )
    | _ ->
        Calls.apply ctx.theory ?charges:ctx.charges ~is_recursive ~source:ctx.source
          ~substitution:ctx.substitution ~is_ghost:ctx.is_ghost store ~origin:call.origin
          ~result_type ~declared_result_type callee values
  in
  let prov_vc, store =
    if ctx.provided_mut <> [] && Env.remove_panic callee.uses <> Types.no_capabilities then
      havoc_provided_mut ctx store
    else ([], store)
  in
  match destination with
  | Some target ->
      let write_vc, store = Lower_state.write_place ctx store target result in
      ( args_vc @ callback_args_vc @ term_vc @ call_vc @ prov_vc @ write_vc,
        Lower_state.continue_with store )
  | None ->
      (args_vc @ callback_args_vc @ term_vc @ call_vc @ prov_vc, Lower_state.continue_with store)

and lower_statement (ctx : Lower_state.context) (store : Store.t) (statement : Mir.statement) :
    Vc.block * Lower_state.outcome =
  let env = Theory.env ctx.theory in
  let location = Env.locate env ctx.source statement.origin in
  match statement.kind with
  | Basic
      (Assign
         {
           target = { root = Local local; projections = [] };
           value = Operand (Borrow { place; mode = Language.Mode.Mut; _ });
         }) ->
      let alias_vc, store = Lower_state.record_place_accesses ctx store place in
      let key = Locals.make_key ctx.infos local in
      let ty = Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_ in
      let store =
        {
          store with
          aliases = Locals.add key [ (Logic.Boolean true, place) ] store.aliases;
          types = Locals.add key ty store.types;
        }
      in
      (alias_vc, Lower_state.continue_with store)
  | Basic (Assign { target; value = Lambda { body = body_index; captures; is_argument } }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let symbols = Theory.symbols ctx.theory in
      let capture_vc, eval_captures =
        List.fold_left
          (fun (vc, acc) (capture : Mir.capture) ->
            let c_vc, term = Lower_state.read_place ctx store capture.place in
            let ty = Encoding.substitute_type env ctx.substitution capture.type_ in
            let is_valid = Store.is_known_valid store ty term in
            (vc @ c_vc, acc @ [ (capture.local, ty, term, is_valid) ]))
          ([], []) captures
      in
      let lam_term =
        let canonical =
          if body_index < Array.length ctx.lambdas then
            let lambda_body = ctx.lambdas.(body_index) in
            match result_type with
            | Types.Function { uses; inputs; _ }
              when lambda_body.is_functional
                   && Env.remove_panic uses = Types.no_capabilities
                   && List.for_all (fun (mode, _) -> mode <> Language.Mode.Mut) inputs ->
                let spec_ctx =
                  {
                    (Store.to_spec_context ctx.theory ~source:ctx.source
                       ~substitution:ctx.substitution store)
                    with
                    lambdas = ctx.lambdas;
                  }
                in
                let capture_values =
                  List.map (fun (local, ty, term, _) -> (local, ty, term)) eval_captures
                in
                Spec.eval_functional_lambda spec_ctx ~lambda_body ~captures:capture_values
                  ~result_type
            | _ -> None
          else None
        in
        match canonical with
        | Some term -> term
        | None -> Logic.Symbol (Symbols.fresh symbols "lambda" (Encoding.sort_of result_type))
      in
      let write_vc, store = Lower_state.write_place ctx store target lam_term in
      let store =
        match target with
        | { root = Local local; projections = [] } ->
            Store.record_callable store (Locals.make_key ctx.infos local)
              (Lambda_body { body = body_index; captures = eval_captures; type_ = result_type })
        | _ -> store
      in
      if is_argument then (capture_vc @ write_vc, Lower_state.continue_with store)
      else
        let lam_vc =
          Lambdas.verify_lambda ~lower_statements ctx store ~body_index ~captures:eval_captures
            ~lam_ty:result_type ~lam_term ~cb_opt:None ~lam_origin:statement.origin
        in
        (capture_vc @ lam_vc @ write_vc, Lower_state.continue_with store)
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
      let write_vc, store = Lower_state.write_place ctx store target fn_val in
      let store =
        match target with
        | { root = Local local; projections = [] } ->
            Store.record_callable store (Locals.make_key ctx.infos local)
              (Named_function { path; instantiation; type_ = result_type })
        | _ -> store
      in
      if is_argument then (write_vc, Lower_state.continue_with store)
      else
        let fn_vc =
          Lambdas.verify_function_ref ctx ~path ~instantiation ~fn_ty:result_type ~fn_val
            ~cb_opt:None ~origin:statement.origin
        in
        (fn_vc @ write_vc, Lower_state.continue_with store)
  | Basic (Assign { target; value }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let rv_vc, store, term =
        Lower_state.lower_rvalue ctx store value ~origin:statement.origin ~result_type
      in
      let write_vc, store = Lower_state.write_place ctx store target term in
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
      (rv_vc @ write_vc, Lower_state.continue_with store)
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
          let write_vc, final_store = Lower_state.write_place ctx next_store target term in
          ( choice_vc @ write_vc,
            {
              fallthrough = Some (prefix, final_store);
              breaks = choice_out.breaks;
              continues = choice_out.continues;
              cancels = choice_out.cancels;
            } ))
  | While { loop; condition; body; failed; compared } ->
      Loops.lower_while ~lower_statements ~lower_block ctx store ~loop ~condition ~body ~failed
        ~compared
  | For { loop; iteration; part; elements; bindings; body; _ } ->
      Loops.lower_for ~lower_statements ~lower_block ctx store ~loop ~iteration ~part ~elements
        ~bindings ~body
  | Basic (Assert condition) ->
      let vc, term = Lower_state.read_operand ctx store condition in
      let is_test =
        match
          Interface.Definition.find_interface (Theory.env ctx.theory).lookups.interface
            ctx.source.key.path
        with
        | Some (Test_interface _) -> true
        | _ -> false
      in
      if is_test then (vc @ Vc.assume term, Lower_state.continue_with store)
      else
        let obligation : Catalog.Prover.obligation =
          match statement.origin with
          | Written _ -> Assertion_may_fail { clause = Env.quote ctx.source statement.origin }
          | Desugared _ -> Desugared_assertion_may_fail { call = { at = location; callee = None } }
        in
        let check = Vc.make_check location obligation term in
        (vc @ Vc.assert_check check, Lower_state.continue_with store)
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
      let cited =
        if Env.is_home env ctx.source then None else Some (ctx.source.key, condition.origin)
      in
      let check =
        Vc.make_check ?cited ~holds_when:condition.holds_when ~is_bit_vector:by_bit_vector
          (Env.locate env ctx.source condition.origin)
          obligation ev.term
      in
      ( Vc.assert_all ev.checks @ Vc.assume_all ev.assumptions @ Vc.assert_check check,
        Lower_state.continue_with store )
  | Assert_by_bit_vector { condition; code; _ } -> (
      let code_vc, code_out = lower_statements ctx store code.statements in
      match code_out.fallthrough with
      | None -> (code_vc, code_out)
      | Some (_, after_code) ->
          let cond_vc, term = Lower_state.read_operand ctx after_code condition in
          let cited =
            if Env.is_home env ctx.source then None else Some (ctx.source.key, statement.origin)
          in
          let check =
            Vc.make_check ?cited ~is_bit_vector:true location
              (Bit_vector_assertion_may_fail { clause = Env.quote ctx.source statement.origin })
              term
          in
          (code_vc @ cond_vc @ Vc.assert_check check, Lower_state.continue_with store))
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
      ( Vc.scope body_vc @ check_vc @ Vc.assume eval_term @ learned_vc,
        Lower_state.continue_with store )
  | Basic (Proof code) ->
      let returned_any = ref false in
      let proof_ctx =
        {
          ctx with
          is_ghost = true;
          infos = code.body.locals;
          on_return =
            (fun _ _ _ ->
              returned_any := true;
              []);
        }
      in
      let proof_vc, _ = lower_statements proof_ctx store code.body.code.statements in
      if !returned_any then (proof_vc, Lower_state.continue_with store)
      else (proof_vc, Lower_state.terminated)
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
                    let goal, assumes =
                      Theory.make_validity_with_assumptions ctx.theory ~includes_ranges:false ty
                        term
                    in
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
      (lend_end_vc @ checks_vc, Lower_state.continue_with (Store.remove_locals store keys))
  | Basic (Loan_start { loan; borrowed; _ }) ->
      let store =
        match borrowed with
        | Borrow { place = { root = Local local; projections = [] }; _ }
        | Use { place = { root = Local local; projections = [] }; _ } ->
            Store.attach_loan store loan (Locals.make_key ctx.infos local)
        | _ -> store
      in
      ([], Lower_state.continue_with store)
  | Basic (Loan_end loans) ->
      let lend_end_vc, store = Store.finish_lends_for_loans store loans in
      (lend_end_vc, Lower_state.continue_with store)
  | Basic (Live _ | Echo _) -> ([], Lower_state.continue_with store)
  | Jump (Return returned) ->
      let ret_vc, ret_term =
        match returned with
        | Some operand ->
            let vc, term = Lower_state.read_operand ctx store operand in
            (vc, Some term)
        | None -> ([], None)
      in
      let prov_vc, store = havoc_provided_mut ctx store in
      let lend_end_vc, store = Store.finish_all_lends store in
      ( ret_vc @ prov_vc @ lend_end_vc @ ctx.on_return store ret_term statement.origin,
        Lower_state.terminated )
  | Yield { mode; part } ->
      let yield_vc, lent_term, write_back = eval_yielded ctx store part in
      let on_yield_vc =
        match ctx.on_yield with
        | Some on_yield -> on_yield store mode lent_term write_back statement.origin
        | None -> []
      in
      (yield_vc @ on_yield_vc, Lower_state.terminated)
  | Jump Break ->
      ([], { fallthrough = None; breaks = [ { path = []; store } ]; continues = []; cancels = [] })
  | Jump Continue ->
      let vc = match ctx.on_continue with Some check -> check store | None -> [] in
      (vc, { fallthrough = None; breaks = []; continues = [ { path = []; store } ]; cancels = [] })
  | Jump Unreachable -> ([], Lower_state.terminated)
  | Jump Written_unreachable ->
      ( Vc.assert_check (Vc.make_check location Unreachable_reached (Logic.Boolean false)),
        Lower_state.terminated )
  | Jump Todo ->
      Theory.add_hole ctx.theory (ctx.source.key, location);
      ([], Lower_state.terminated)
  | Provide { target; provided; body; _ } -> (
      let provided_vc, provided_terms =
        List.fold_left
          (fun (vc, acc) (p : Mir.provided) ->
            let p_vc, p_term = Lower_state.read_operand ctx store p.value in
            let declared = Encoding.substitute_declared_type env ctx.substitution p.type_ in
            (vc @ p_vc, acc @ [ (declared, p_term) ]))
          ([], []) provided
      in
      let provided_potential =
        lazy
          (List.fold_left
             (fun total (ty, term) ->
               Logic.add total (Potentials.compute_potential ctx.theory ty term))
             Costs.zero provided_terms)
      in
      let store_with_provided =
        Charges.spend_provided (Store.push_provided store provided) provided_potential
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
      let body_vc, body_out = lower_block body_ctx store_with_provided body in
      let pop_provided (s : Store.t) = { s with provided_blocks = store.provided_blocks } in
      let havoc_exits exits =
        List.map
          (fun ({ path; store = exit_store } : Lower_state.exit) ->
            let _, havocked = havoc_provided_mut body_ctx exit_store in
            { Lower_state.path; store = pop_provided havocked })
          exits
      in
      let havoc_cancels cancels =
        List.map
          (fun (cancel : Lower_state.cancel_exit) ->
            let _, havocked = havoc_provided_mut body_ctx cancel.store in
            { cancel with store = pop_provided havocked })
          cancels
      in
      match body_out.value with
      | None ->
          ( provided_vc @ body_vc,
            {
              fallthrough = None;
              breaks = havoc_exits body_out.breaks;
              continues =
                List.map
                  (fun (e : Lower_state.exit) -> { e with store = pop_provided e.store })
                  body_out.continues;
              cancels = havoc_cancels body_out.cancels;
            } )
      | Some (prefix, next_store, term) ->
          let prov_vc, next_store = havoc_provided_mut body_ctx next_store in
          let write_vc, final_store =
            Lower_state.write_place ctx (pop_provided next_store) target term
          in
          ( provided_vc @ body_vc @ prov_vc @ write_vc,
            {
              fallthrough = Some (prefix, final_store);
              breaks = havoc_exits body_out.breaks;
              continues =
                List.map
                  (fun (e : Lower_state.exit) -> { e with store = pop_provided e.store })
                  body_out.continues;
              cancels = havoc_cancels body_out.cancels;
            } ))
  | Fork { concurrent; branches; _ } -> (
      let branch_results =
        List.mapi
          (fun index (branch : Mir.block) ->
            let b_vc, b_out =
              lower_statements ctx { store with element_accesses = [] } branch.statements
            in
            let modified_parts = Lower_state.collect_modified_parts ctx store [ branch ] in
            let modified = List.sort_uniq compare (List.map fst modified_parts) in
            (index, b_vc, b_out, modified_parts, modified))
          branches
      in
      let fork_vc =
        Vc.branch
          (List.map
             (fun (_, b_vc, _, _, _) -> ({ guard = Logic.Boolean true; body = b_vc } : Vc.arm))
             branch_results)
      in
      let all_accesses =
        List.concat_map
          (fun (_, _, (b_out : Lower_state.outcome), _, _) ->
            let ft =
              match b_out.fallthrough with Some (_, s) -> s.Store.element_accesses | None -> []
            in
            let cn =
              List.concat_map
                (fun ({ store = s; _ } : Lower_state.cancel_exit) -> s.Store.element_accesses)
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
      let indexed_cancels =
        List.concat_map
          (fun (index, _, (b_out : Lower_state.outcome), _, _) ->
            List.map (fun cancel -> (index, cancel)) b_out.cancels)
          branch_results
      in
      let all_can_fallthrough =
        List.for_all
          (fun (_, _, (b_out : Lower_state.outcome), _, _) -> Option.is_some b_out.fallthrough)
          branch_results
      in
      let normal_store_opt =
        if not all_can_fallthrough then None
        else
          let guards, normal_store =
            List.fold_left
              (fun (gs, acc) (_, _, (b_out : Lower_state.outcome), _, modified) ->
                match b_out.fallthrough with
                | Some (prefix, b_store) ->
                    let acc = apply_modified acc b_store modified in
                    let acc =
                      Store.spend acc (fun counter ->
                          Costs.since
                            ~start:(Store.lookup_spent store counter)
                            (Store.lookup_spent b_store counter))
                    in
                    (gs @ prefix, acc)
                | None -> (gs, acc))
              ([], store) branch_results
          in
          Some (Logic.conjunction guards, normal_store)
      in
      let cancel_vc, outcome_store_opt =
        match indexed_cancels with
        | [] -> ([], Option.map snd normal_store_opt)
        | (_, ({ winner = winner_local; _ } : Lower_state.cancel_exit)) :: _ ->
            let winner_key = Locals.make_key ctx.infos winner_local in
            let winner_ty =
              Encoding.substitute_type env ctx.substitution ctx.infos.(winner_local).type_
            in
            let winner_sym =
              Logic.Symbol
                (Symbols.fresh (Theory.symbols ctx.theory) "fork.winner"
                   (Encoding.sort_of winner_ty))
            in
            let havoc_vc_acc = ref [] in
            let cancel_outcomes =
              List.map
                (fun (branch_idx, ({ path; number; store = c_store; _ } : Lower_state.cancel_exit))
                   ->
                  let sibling_parts =
                    List.concat_map
                      (fun (other_idx, _, _, other_parts, _) ->
                        if other_idx = branch_idx then []
                        else List.filter (fun (key, _) -> key <> winner_key) other_parts)
                      branch_results
                  in
                  let h_vc, h_store = Store.havoc_parts ctx.theory c_store sibling_parts in
                  let h_store =
                    match ctx.charges with
                    | Some tracker when not ctx.is_ghost ->
                        let sibling_typed =
                          List.filter_map
                            (fun key ->
                              match key with
                              | Locals.Core_local Self ->
                                  Option.map (fun ty -> (key, ty)) store.self_type
                              | _ ->
                                  Option.map (fun ty -> (key, ty)) (Locals.find_opt key store.types))
                            (List.sort_uniq compare (List.map fst sibling_parts))
                        in
                        Charges.spend_forgotten tracker sibling_typed ~before:store ~after:h_store
                    | _ -> h_store
                  in
                  havoc_vc_acc := !havoc_vc_acc @ h_vc;
                  let eq_num = Logic.equal winner_sym (Logic.int number) in
                  ( Logic.conjunction (eq_num :: path),
                    eq_num,
                    Store.bind h_store winner_key winner_ty winner_sym ))
                indexed_cancels
            in
            let normal_outcomes =
              match normal_store_opt with
              | Some (normal_guard, normal_store) ->
                  let eq_zero = Logic.equal winner_sym (Logic.int 0) in
                  [
                    ( Logic.(normal_guard &&& eq_zero),
                      eq_zero,
                      Store.bind normal_store winner_key winner_ty winner_sym );
                  ]
              | None -> []
            in
            let all_outcomes = normal_outcomes @ cancel_outcomes in
            let winner_constraint =
              Vc.assume (Logic.disjunction (List.map (fun (cond, _, _) -> cond) all_outcomes))
            in
            let merged =
              Lower_state.merge_exit_stores
                (List.map (fun (_, eq_cond, s) -> (eq_cond, s)) all_outcomes)
            in
            (!havoc_vc_acc @ winner_constraint, merged)
      in
      match outcome_store_opt with
      | None -> (fork_vc @ cancel_vc, Lower_state.terminated)
      | Some joined_store ->
          let alias_vc, joined_store =
            List.fold_left
              (fun (vc, s) (access : Store.element_access) ->
                let a_vc, s =
                  Lower_state.note_element_access ctx s ~node:access.node ~origin:access.origin
                    ~guard:access.guard access.region
                in
                (vc @ a_vc, s))
              ([], joined_store) (List.rev all_accesses)
          in
          let wait_vc, joined_store =
            match (concurrent, ctx.charges) with
            | true, Some tracker when not ctx.is_ghost ->
                Charges.spend_wait_for_tasks tracker joined_store
            | _ -> ([], joined_store)
          in
          let prov_vc, joined_store =
            if indexed_cancels <> [] && ctx.provided_mut <> [] then
              havoc_provided_mut ctx joined_store
            else ([], joined_store)
          in
          ( fork_vc @ cancel_vc @ wait_vc @ prov_vc @ alias_vc,
            Lower_state.continue_with joined_store ))
  | Resume { winner; exits } -> (
      let winner_vc, winner_term = Lower_state.read_root ctx store (Local winner) in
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
             (fun (guard, _, (out : Lower_state.outcome)) ->
               Option.map
                 (fun (prefix, s) -> (Logic.conjunction (guard :: prefix), s))
                 out.fallthrough)
             arm_results
      in
      let breaks =
        List.concat_map
          (fun (guard, _, (out : Lower_state.outcome)) -> Lower_state.guard_exits guard out.breaks)
          arm_results
      in
      let cancels =
        List.concat_map
          (fun (guard, _, (out : Lower_state.outcome)) ->
            Lower_state.guard_cancels guard out.cancels)
          arm_results
      in
      match Lower_state.merge_exit_stores live_exits with
      | None -> (winner_vc @ branch_vc, { fallthrough = None; breaks; continues = []; cancels })
      | Some post_store ->
          let exit_guard = Logic.disjunction (List.map fst live_exits) in
          ( winner_vc @ branch_vc @ Vc.guard exit_guard,
            { fallthrough = Some ([ exit_guard ], post_store); breaks; continues = []; cancels } ))
  | Jump (Cancel { winner; number; returned; _ }) ->
      let ret_vc, cancel_store =
        match returned with
        | Some (op, target_local) ->
            let vc, term = Lower_state.read_operand ctx store op in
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
          cancels = [ { path = []; winner; number; store = cancel_store } ];
        } )

let lower_body theory ~source ~substitution ~is_ghost ?derived_default_for ?(lambdas = [||])
    ?(callbacks = []) ?charges ~termination ~on_return ?on_yield store (body : Mir.body) =
  let ctx : Lower_state.context =
    {
      theory;
      source;
      substitution;
      is_ghost;
      derived_default_for;
      lambdas;
      callbacks;
      charges;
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

let lower_body_for_cost theory ~source ~substitution ~counter self_type (body : Mir.body) =
  let tracker =
    Charges.create_tracker theory ~substitution ~locals:Locals.empty ~promises:[] ~body:(Some body)
  in
  let start = Store.init_costs Store.empty [ (counter, []) ] in
  let result_ref = ref None in
  let on_return (exit_store : Store.t) returned _ =
    (match returned with
    | Some term -> (
        match (List.assoc_opt counter exit_store.costs.spent, counter.resource) with
        | Some spent, Metric Time ->
            result_ref :=
              Some (Logic.add spent (Potentials.compute_potential theory self_type term))
        | Some spent, Metric (Allocations | Allocated_bytes) -> result_ref := Some spent
        | _ -> ())
    | None -> ());
    []
  in
  try
    ignore
      (lower_body theory ~source ~substitution ~is_ghost:false ~charges:tracker ~termination:None
         ~on_return start body);
    !result_ref
  with Env.Unsupported _ -> None
