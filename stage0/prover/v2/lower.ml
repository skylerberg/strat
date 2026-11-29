let close_check_under_binder binder sort guard (check : Vc.check) =
  { check with goal = Logic.forall ([ (binder, sort) ], Logic.( ==> ) guard check.goal) }

let lift_quantified_assumptions binder sort domain match_term match_assumes body_assumes =
  let lift_one ~guarded fact =
    if not (Logic.mentions [ binder ] fact) then fact
    else
      let trigger =
        match fact with
        | Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) ->
            [ Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args) ]
        | _ -> []
      in
      let guard = if guarded then Logic.( &&& ) domain match_term else domain in
      Logic.forall ~trigger ([ (binder, sort) ], Logic.( ==> ) guard fact)
  in
  List.map (lift_one ~guarded:false) match_assumes @ List.map (lift_one ~guarded:true) body_assumes

let remove_temporaries locals =
  Locals.filter (fun key _ -> match key with Locals.Mir_local _ -> false | _ -> true) locals

let with_spec_sort (ctx : Lower_state.context) expected_sort =
  match ctx.spec with
  | Some spec -> { ctx with spec = Some { spec with expected_sort } }
  | None -> ctx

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
          let prefix_facts =
            if rest_out.returns = [] && rest_out.yields = [] then [] else Vc.collect_assumptions vc
          in
          (vc @ rest_vc, Lower_state.sequence_outcome ~prefix_facts out prefix rest_out))

and lower_block (ctx : Lower_state.context) (store : Store.t) (block : Mir.block) :
    Vc.block * Lower_state.block_outcome =
  let wrap_out (out : Lower_state.outcome) value : Lower_state.block_outcome =
    {
      value;
      breaks = out.breaks;
      continues = out.continues;
      returns = out.returns;
      yields = out.yields;
      cancels = out.cancels;
    }
  in
  match ctx.spec with
  | None -> (
      let vc, out = lower_statements ctx store block.statements in
      match out.fallthrough with
      | None -> (vc, wrap_out out None)
      | Some (prefix, next_store) -> (
          match block.value with
          | Some value ->
              let val_vc, term = Lower_state.read_operand ctx next_store value in
              (vc @ val_vc, wrap_out out (Some (prefix, next_store, term)))
          | None -> Env.raise_bug "a block with no value, whose end control reaches"))
  | Some spec -> (
      let block_spec =
        { spec with returned = ref None; hit_todo = ref false; hit_unreachable = ref false }
      in
      let block_ctx = { ctx with spec = Some block_spec } in
      let vc, out = lower_statements block_ctx store block.statements in
      match out.fallthrough with
      | Some (prefix, next_store) -> (
          match block.value with
          | Some value ->
              let val_vc, term = Lower_state.read_operand block_ctx next_store value in
              (vc @ val_vc, wrap_out out (Some (prefix, next_store, term)))
          | None -> Env.raise_unsupported Whole_definition Nonreturning_specification_call)
      | None -> (
          match !(block_spec.returned) with
          | Some term -> (vc, wrap_out out (Some ([], store, term)))
          | None when !(block_spec.hit_todo) ->
              let term =
                match block_spec.expected_sort with
                | Logic.Bool -> Logic.Boolean true
                | sort -> Logic.Symbol (Symbols.fresh (Theory.symbols ctx.theory) "spec_todo" sort)
              in
              (vc, wrap_out out (Some ([], store, term)))
          | None when !(block_spec.hit_unreachable) ->
              let fresh =
                Logic.Symbol
                  (Symbols.fresh (Theory.symbols ctx.theory) "spec_unreach" block_spec.expected_sort)
              in
              (vc, wrap_out out (Some ([], store, fresh)))
          | None -> Env.raise_unsupported Whole_definition Nonreturning_specification_call))

and merge_two_arms ~condition (then_vc, (then_out : Lower_state.block_outcome))
    (else_vc, (else_out : Lower_state.block_outcome)) : Vc.block * Lower_state.block_outcome =
  let not_cond = Logic.not_ condition in
  let breaks =
    Lower_state.guard_exits condition then_out.breaks
    @ Lower_state.guard_exits not_cond else_out.breaks
  in
  let continues =
    Lower_state.guard_exits condition then_out.continues
    @ Lower_state.guard_exits not_cond else_out.continues
  in
  let returns =
    Lower_state.guard_returns condition then_out.returns
    @ Lower_state.guard_returns not_cond else_out.returns
  in
  let yields =
    Lower_state.guard_yields condition then_out.yields
    @ Lower_state.guard_yields not_cond else_out.yields
  in
  let cancels =
    Lower_state.guard_cancels condition then_out.cancels
    @ Lower_state.guard_cancels not_cond else_out.cancels
  in
  let vc, value =
    match (then_out.value, else_out.value) with
    | None, None ->
        ( Vc.branch [ { guard = condition; body = then_vc }; { guard = not_cond; body = else_vc } ],
          None )
    | Some (then_prefix, then_store, then_val), None ->
        ( Vc.branch [ { guard = not_cond; body = else_vc } ] @ Vc.guard condition @ then_vc,
          Some (condition :: then_prefix, then_store, then_val) )
    | None, Some (else_prefix, else_store, else_val) ->
        ( Vc.branch [ { guard = condition; body = then_vc } ] @ Vc.guard not_cond @ else_vc,
          Some (not_cond :: else_prefix, else_store, else_val) )
    | Some (then_prefix, then_store, then_val), Some (else_prefix, else_store, else_val) ->
        let merged_prefix =
          match (then_prefix, else_prefix) with
          | [], [] -> []
          | _ ->
              [
                Logic.(
                  condition &&& conjunction then_prefix ||| (not_cond &&& conjunction else_prefix));
              ]
        in
        ( Vc.branch [ { guard = condition; body = then_vc }; { guard = not_cond; body = else_vc } ],
          Some
            ( merged_prefix,
              Store.merge ~condition then_store else_store,
              Logic.ite condition then_val else_val ) )
  in
  (vc, { value; breaks; continues; returns; yields; cancels })

and lower_choice (ctx : Lower_state.context) (store : Store.t) (choice : Mir.choice) :
    Vc.block * Lower_state.block_outcome =
  let bool_ctx = with_spec_sort ctx Logic.Bool in
  let bind_block (first_vc, (first_out : Lower_state.block_outcome)) continue =
    match first_out.value with
    | None -> (first_vc, first_out)
    | Some (prefix, next_store, term) ->
        let next_vc, (next_out : Lower_state.block_outcome) = continue next_store term in
        let prefix_facts =
          if next_out.returns = [] && next_out.yields = [] then []
          else Vc.collect_assumptions first_vc
        in
        ( first_vc @ next_vc,
          Lower_state.sequence_block_outcome ~prefix_facts first_out prefix next_out )
  in
  match choice with
  | Conditional { condition; then_; else_ } ->
      bind_block (lower_block bool_ctx store condition) (fun after_cond test ->
          merge_two_arms ~condition:test
            (lower_block ctx after_cond then_)
            (lower_block ctx after_cond else_))
  | Connective { connective; left; right } ->
      bind_block (lower_block bool_ctx store left) (fun after_left left_val ->
          let reads_right =
            match connective with And | Implies -> left_val | Or -> Logic.not_ left_val
          in
          let right_vc, right_out = lower_block bool_ctx after_left right in
          let combine right_val =
            match connective with
            | And -> Logic.( &&& ) left_val right_val
            | Or -> Logic.( ||| ) left_val right_val
            | Implies -> Logic.( ==> ) left_val right_val
          in
          match right_out.value with
          | Some (rp, rs, rv) ->
              let not_reads = Logic.not_ reads_right in
              let merged_prefix =
                match rp with
                | [] -> []
                | _ -> [ Logic.(reads_right &&& conjunction rp ||| not_reads) ]
              in
              ( Vc.branch
                  [ { guard = reads_right; body = right_vc }; { guard = not_reads; body = [] } ],
                {
                  value =
                    Some
                      (merged_prefix, Store.merge ~condition:reads_right rs after_left, combine rv);
                  breaks = Lower_state.guard_exits reads_right right_out.breaks;
                  continues = Lower_state.guard_exits reads_right right_out.continues;
                  returns = Lower_state.guard_returns reads_right right_out.returns;
                  yields = Lower_state.guard_yields reads_right right_out.yields;
                  cancels = Lower_state.guard_cancels reads_right right_out.cancels;
                } )
          | None ->
              let short_circuit : Lower_state.block_outcome =
                {
                  Lower_state.empty_block_outcome with
                  value = Some ([], after_left, Logic.Boolean (connective <> And));
                }
              in
              merge_two_arms ~condition:reads_right (right_vc, right_out) ([], short_circuit))
  | Cases cases ->
      let rec lower_cases current = function
        | [] -> Env.raise_bug "a `match` with no case"
        | [ (case : Mir.case) ] ->
            bind_block (lower_block bool_ctx current case.tests) (fun after_test matched ->
                match case.guard with
                | None ->
                    let val_vc, val_out = lower_block ctx after_test case.value in
                    ( Vc.guard matched @ val_vc,
                      Lower_state.sequence_block_outcome Lower_state.empty_block_outcome [ matched ]
                        val_out )
                | Some guard ->
                    let guard_vc, guard_out = lower_block bool_ctx after_test guard in
                    let guarded_out =
                      Lower_state.sequence_block_outcome Lower_state.empty_block_outcome [ matched ]
                        guard_out
                    in
                    bind_block
                      (Vc.guard matched @ guard_vc, guarded_out)
                      (fun after_guard holds ->
                        let val_vc, val_out = lower_block ctx after_guard case.value in
                        ( Vc.guard holds @ val_vc,
                          Lower_state.sequence_block_outcome Lower_state.empty_block_outcome
                            [ holds ] val_out )))
        | (case : Mir.case) :: later ->
            bind_block (lower_block bool_ctx current case.tests) (fun after_test matched ->
                match case.guard with
                | None ->
                    merge_two_arms ~condition:matched
                      (lower_block ctx after_test case.value)
                      (lower_cases after_test later)
                | Some guard -> (
                    let guard_vc, guard_out = lower_block bool_ctx after_test guard in
                    let guarded =
                      Lower_state.sequence_block_outcome Lower_state.empty_block_outcome [ matched ]
                        guard_out
                    in
                    match guard_out.value with
                    | None ->
                        let rest_vc, rest_out = lower_cases after_test later in
                        let not_matched = Logic.not_ matched in
                        ( Vc.branch [ { guard = matched; body = guard_vc } ]
                          @ Vc.guard not_matched @ rest_vc,
                          Lower_state.sequence_block_outcome guarded [ not_matched ] rest_out )
                    | Some (_, after_guard, holds) ->
                        let is_taken = Logic.( &&& ) matched holds in
                        let not_taken_store =
                          Store.merge ~condition:matched after_guard after_test
                        in
                        let guard_branch_vc =
                          Vc.branch
                            [
                              { guard = matched; body = guard_vc };
                              { guard = Logic.not_ matched; body = [] };
                            ]
                        in
                        let case_vc, merged =
                          merge_two_arms ~condition:is_taken
                            (lower_block ctx after_guard case.value)
                            (lower_cases not_taken_store later)
                        in
                        let prefix_facts =
                          if merged.returns = [] && merged.yields = [] then []
                          else Vc.collect_assumptions guard_branch_vc
                        in
                        ( guard_branch_vc @ case_vc,
                          Lower_state.sequence_block_outcome ~prefix_facts guarded [] merged )))
      in
      lower_cases store cases

and eval_yielded (ctx : Lower_state.context) (store : Store.t) (yielded : Mir.yielded) :
    Vc.block * Logic.term =
  let env = Theory.env ctx.theory in
  match yielded with
  | Part operand -> Lower_state.read_operand ctx store operand
  | Built { variant; fields; type_ } ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      let fields_vc, field_terms =
        List.fold_left
          (fun (vc, acc) (name, sub) ->
            let v, t = eval_yielded ctx store sub in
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
                      Env.raise_bug "a yielded construction of %s without field %s" (Types.show ty)
                        name)
                shaped
            in
            Logic.Apply (Encoding.make_constructor_symbol ty variant, args)
        | None ->
            Logic.Symbol (Symbols.fresh (Theory.symbols ctx.theory) "yielded" (Encoding.sort_of ty))
      in
      (fields_vc, built)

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

and prepare_call (ctx : Lower_state.context) (store : Store.t) ~lends (call : Mir.call) =
  let env = Theory.env ctx.theory in
  let is_spec = Option.is_some ctx.spec in
  let callee =
    Callee.resolve env ctx.substitution call.callee.target ~lends ~uses:call.callee.uses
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
        let acc_vc, store =
          if is_spec then ([], store)
          else Lower_state.record_operand_accesses ctx store argument.value
        in
        let passed_place =
          if is_spec then None
          else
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
    if is_spec then []
    else Lambdas.verify_callback_arguments ~lower_statements ctx store callee call values
  in
  let term_vc =
    match ctx.spec with
    | Some { in_axiom = false; _ } ->
        let paired = List.map (fun (p : Calls.passed) -> (p.position, p.type_, p.term)) values in
        Vc.assert_all (Theory.check_spec_call ctx.theory ~origin:call.origin callee paired)
    | Some { in_axiom = true; _ } -> []
    | None -> (
        match ctx.termination with
        | Some termination -> Termination.check_call termination ~origin:call.origin callee values
        | None -> [])
  in
  (callee, is_recursive, args_vc @ callback_args_vc @ term_vc, store, values)

and finish_provided_mut (ctx : Lower_state.context) (store : Store.t) (callee : Callee.t) =
  if ctx.provided_mut <> [] && Env.remove_panic callee.uses <> Types.no_capabilities then
    havoc_provided_mut ctx store
  else ([], store)

and lower_lend (ctx : Lower_state.context) (store : Store.t) ~(part : Mir.local) (call : Mir.call) :
    Vc.block * Lower_state.outcome =
  if Option.is_some ctx.spec then
    lower_call ctx store ~destination:(Some { Mir.root = Local part; projections = [] }) call
  else
    let env = Theory.env ctx.theory in
    let part_key = Locals.make_key ctx.infos part in
    let part_declared_type =
      Encoding.substitute_declared_type env ctx.substitution ctx.infos.(part).type_
    in
    let part_type = Types.erase_views part_declared_type in
    let lend_mode =
      match ctx.infos.(part).kind with
      | Lent mode | Source { mode; _ } -> mode
      | Temporary -> Language.Mode.Read
    in
    let callee, is_recursive, prefix_vc, store, values =
      prepare_call ctx store ~lends:(Some lend_mode) call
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
    let prov_vc, store = finish_provided_mut ctx store callee in
    let store = Store.bind store part_key part_type lent_term in
    (prefix_vc @ lend_vc @ alias_vc @ prov_vc, Lower_state.continue_with store)

and lower_call (ctx : Lower_state.context) (store : Store.t) ~destination (call : Mir.call) :
    Vc.block * Lower_state.outcome =
  let env = Theory.env ctx.theory in
  let declared_result_type =
    match (destination : Mir.place option) with
    | Some { root = Local local; projections = [] } ->
        Encoding.substitute_declared_type env ctx.substitution ctx.infos.(local).type_
    | Some target -> Encoding.compute_place_type env ctx.substitution ctx.infos target
    | None -> Types.unit
  in
  let result_type = Types.erase_views declared_result_type in
  let callee, is_recursive, prefix_vc, store, values = prepare_call ctx store ~lends:None call in
  let call_vc, store, result =
    match (ctx.spec, callee.target, call.callee.target) with
    | Some _, Callee.Function_value, Core.Indirect callee_op ->
        let callee_vc, callee_term = Lower_state.read_operand ctx store callee_op in
        let arg_sorts = List.map (fun (p : Calls.passed) -> Encoding.sort_of p.type_) values in
        let out_sort = Encoding.sort_of result_type in
        let apply_sym = Logic.Symbol.Apply (arg_sorts @ [ out_sort ]) in
        let term =
          Logic.Apply (apply_sym, callee_term :: List.map (fun (p : Calls.passed) -> p.term) values)
        in
        (callee_vc @ Vc.assume (Encoding.make_in_range result_type term), store, term)
    | Some spec, _, _ ->
        let arg_origins =
          List.map
            (fun (arg : Mir.argument) -> Lower_state.find_operand_origin arg.value)
            call.arguments
        in
        Calls.apply ctx.theory ~is_recursive ~is_spec:true ~spec_binders:spec.binders ~arg_origins
          ~source:ctx.source ~substitution:ctx.substitution ~is_ghost:true store ~origin:call.origin
          ~result_type ~declared_result_type callee values
    | None, Callee.Function_value, Core.Indirect callee_op ->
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
        let cb_base =
          Store.to_spec_context ctx.theory ~source:ctx.source ~substitution:ctx.substitution store
        in
        let cb_req_vc =
          match callback_entry with
          | Some (_, cb_name, cb) ->
              let params = List.map (fun (p : Calls.passed) -> (p.type_, p.term, None)) values in
              let req_ctx = Lambdas.bind_callback_inputs cb_base cb.inputs params ~use_exit:false in
              List.concat_map
                (fun (req : Mir.formula) ->
                  let ev = Spec.eval req_ctx req in
                  Vc.of_evaluated ev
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
        let havoc_vc, finalize_muts, store, written =
          Calls.havoc_mut ctx.theory store values ~list_modified:(fun _ -> None)
        in
        let exit_values =
          List.map
            (fun (p : Calls.passed) ->
              (p.position, Option.value (List.assoc_opt p.position written) ~default:p.term))
            values
        in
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
              let params =
                List.map2
                  (fun (p : Calls.passed) (_, exit_t) -> (p.type_, p.term, Some exit_t))
                  values exit_values
              in
              let ens_ctx =
                Lambdas.bind_callback_inputs
                  { cb_base with result = Some result }
                  cb.inputs params ~use_exit:true
              in
              List.concat_map
                (fun (ens : Mir.formula) ->
                  let ev = Spec.eval ens_ctx ens in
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
              Charges.spend_indirect_call tracker ~before:store ~after:after_cb_store ~location
                fn_ty callee_term (Calls.to_charge_passed values) ~changed:exit_values
                ~result_type:declared_result_type ~result
          | _ -> ([], after_cb_store)
        in
        ( callee_vc @ cb_req_vc @ havoc_vc @ Vc.assume res_valid @ cb_ens_vc @ cb_rel_vc @ fin_vc
          @ cost_vc,
          after_cb_store,
          result )
    | None, _, _ ->
        Calls.apply ctx.theory ?charges:ctx.charges ~is_recursive ~source:ctx.source
          ~substitution:ctx.substitution ~is_ghost:ctx.is_ghost store ~origin:call.origin
          ~result_type ~declared_result_type callee values
  in
  let prov_vc, store =
    if Option.is_some ctx.spec then ([], store) else finish_provided_mut ctx store callee
  in
  match destination with
  | Some target ->
      let write_vc, store =
        match (ctx.spec, target) with
        | Some _, { root = Local _; projections = _ :: _ } -> ([], store)
        | _ -> Lower_state.write_place ctx store target result
      in
      (prefix_vc @ call_vc @ prov_vc @ write_vc, Lower_state.continue_with store)
  | None -> (prefix_vc @ call_vc @ prov_vc, Lower_state.continue_with store)

and eval_spec_block (ctx : Lower_state.context) (store : Store.t) ~expected_sort (block : Mir.block)
    : Store.t * Vc.evaluated =
  let vc, out = lower_block (with_spec_sort ctx expected_sort) store block in
  match out.value with
  | Some (_, next_store, term) -> (next_store, Vc.flatten_to_evaluated vc term)
  | None -> Env.raise_unsupported Whole_definition Nonreturning_specification_call

and eval_quantifier (ctx : Lower_state.context) (store : Store.t) (spec : Lower_state.spec_state)
    (quantifier : Language.Quantifier.t) (range : Mir.quantifier_range) ~parameter
    ~(matches : Mir.block) ~(body : Mir.block) : Vc.evaluated =
  let env = Theory.env ctx.theory in
  let range_vc, ty, make_domain =
    match range with
    | Over_type ty ->
        let ty = Encoding.substitute_type env ctx.substitution ty in
        ([], ty, fun term -> Theory.make_validity ctx.theory ty term)
    | Over_range { start; stop; inclusive } ->
        let start_ty =
          Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type start)
        in
        let s_vc, s_term = Lower_state.read_operand ctx store start in
        let e_vc, e_term = Lower_state.read_operand ctx store stop in
        ( s_vc @ e_vc,
          start_ty,
          fun term -> Encoding.make_in_values start_ty term ~low:s_term ~high:e_term ~inclusive )
  in
  let range_ev = Vc.flatten_to_evaluated range_vc (Logic.Boolean true) in
  let binder = Symbols.fresh_name (Theory.symbols ctx.theory) "quant" in
  let sort = Encoding.sort_of ty in
  let binder_term = Logic.Symbol binder in
  let domain = make_domain binder_term in
  let key = Locals.make_key ctx.infos parameter in
  let inner_ctx =
    { ctx with spec = Some { spec with binders = (binder, sort, domain) :: spec.binders } }
  in
  let inner_store = Store.bind store key ty binder_term in
  let after_match_store, match_eval =
    eval_spec_block inner_ctx inner_store ~expected_sort:Logic.Bool matches
  in
  let _, body_eval = eval_spec_block inner_ctx after_match_store ~expected_sort:Logic.Bool body in
  let match_guard = Logic.conjunction (range_ev.assumptions @ (domain :: match_eval.assumptions)) in
  let body_guard =
    Logic.conjunction
      (range_ev.assumptions
      @ (domain :: match_eval.assumptions)
      @ [ match_eval.term ] @ body_eval.assumptions)
  in
  let wrapped_checks =
    List.map (close_check_under_binder binder sort match_guard) match_eval.checks
    @ List.map (close_check_under_binder binder sort body_guard) body_eval.checks
  in
  let pure_guard = Logic.( &&& ) domain match_eval.term in
  let term =
    match quantifier with
    | Forall -> Logic.forall ([ (binder, sort) ], Logic.( ==> ) pure_guard body_eval.term)
    | Exists -> Logic.Exists ([ (binder, sort) ], Logic.( &&& ) pure_guard body_eval.term)
  in
  let lifted_assumes =
    lift_quantified_assumptions binder sort domain match_eval.term match_eval.assumptions
      body_eval.assumptions
  in
  Theory.note_written_quantifier ctx.theory term;
  {
    term;
    assumptions = range_ev.assumptions @ lifted_assumes;
    checks = range_ev.checks @ wrapped_checks;
  }

and build_canonical_lambda (ctx : Lower_state.context) ~(lambda_body : Mir.body)
    ~(captures : (Core.local * Types.ty * Logic.term) list) ~(result_type : Types.ty) :
    Logic.term * Logic.term list =
  let env = Theory.env ctx.theory in
  let symbols = Theory.symbols ctx.theory in
  let in_sorts, out_sort =
    match result_type with
    | Types.Function { inputs; output; _ } ->
        (List.map (fun (_, ty) -> Encoding.sort_of ty) inputs, Encoding.sort_of output)
    | _ -> Env.raise_unsupported Whole_definition Unreadable_function_value
  in
  let outer_binders, in_axiom =
    match ctx.spec with Some spec -> (spec.binders, spec.in_axiom) | None -> ([], false)
  in
  let depth = List.length outer_binders in
  let param_binders =
    List.mapi
      (fun index param_local ->
        let ty =
          Encoding.substitute_type env ctx.substitution lambda_body.locals.(param_local).type_
        in
        let sym = Symbols.make_variable "lam" ~numbers:[ depth; index ] in
        (param_local, sym, ty, Encoding.sort_of ty))
      lambda_body.parameters
  in
  let lam_store =
    List.fold_left
      (fun acc (local, ty, term) -> Store.bind acc (Locals.Core_local local) ty term)
      Store.empty captures
  in
  let lam_store =
    List.fold_left
      (fun acc (param_local, sym, ty, _) ->
        Store.bind acc (Locals.make_key lambda_body.locals param_local) ty (Logic.Symbol sym))
      lam_store param_binders
  in
  let lam_store = Store.snapshot_old lam_store in
  let binders =
    List.map
      (fun (_, sym, ty, sort) -> (sym, sort, Theory.make_validity ctx.theory ty (Logic.Symbol sym)))
      param_binders
  in
  let lam_spec : Lower_state.spec_state =
    {
      in_axiom;
      result = None;
      final_result = None;
      binders = binders @ outer_binders;
      holds_when = [];
      expected_sort = out_sort;
      returned = ref None;
      hit_todo = ref false;
      hit_unreachable = ref false;
    }
  in
  let lam_ctx : Lower_state.context =
    {
      ctx with
      is_ghost = true;
      spec = Some lam_spec;
      infos = lambda_body.locals;
      charges = None;
      termination = None;
      provided_mut = [];
    }
  in
  let _, body_ev = eval_spec_block lam_ctx lam_store ~expected_sort:out_sort lambda_body.code in
  let param_syms = List.map (fun (_, sym, _, _) -> sym) param_binders in
  let lifted_vars = ref [] in
  let lookup_sort sym =
    match List.find_opt (fun (b_sym, _, _) -> b_sym = sym) outer_binders with
    | Some (_, sort, _) -> Some sort
    | None -> Symbols.find_constant_sort symbols sym
  in
  Logic.iter_subterms
    (fun ~bound term ->
      match term with
      | Logic.Symbol (Logic.Symbol.Variable _ as sym)
        when (not (List.mem_assoc sym bound))
             && (not (List.mem sym param_syms))
             && not (List.mem_assoc sym !lifted_vars) ->
          Option.iter (fun sort -> lifted_vars := (sym, sort) :: !lifted_vars) (lookup_sort sym)
      | _ -> ())
    body_ev.term;
  let captured_vars = List.rev !lifted_vars in
  let all_vars = captured_vars @ List.map (fun (_, sym, _, sort) -> (sym, sort)) param_binders in
  let renamed =
    List.mapi
      (fun idx (sym, sort) ->
        let canonical = Symbols.make_variable "lam.b" ~numbers:[ idx ] in
        ((sym, Logic.Symbol canonical), (canonical, sort)))
      all_vars
  in
  let canonical_subst = List.map fst renamed in
  let canonical_all_vars = List.map snd renamed in
  let cap_count = List.length captured_vars in
  let canonical_cap_vars = List.take cap_count canonical_all_vars in
  let canonical_param_vars = List.drop cap_count canonical_all_vars in
  let canonical_body = Logic.substitute canonical_subst body_ev.term in
  let closed_body_assumes, param_body_assumes =
    List.partition (fun fact -> not (Logic.mentions param_syms fact)) body_ev.assumptions
  in
  let canonical_body_assumes =
    List.filter_map
      (fun fact ->
        let rewritten = Logic.substitute canonical_subst fact in
        let has_unbound = ref false in
        Logic.iter_subterms
          (fun ~bound term ->
            match term with
            | Logic.Symbol (Logic.Symbol.Variable _ as sym) when not (List.mem_assoc sym bound) ->
                if
                  not
                    (List.exists (fun (v, _) -> v = sym) canonical_all_vars
                    || Option.is_some (Symbols.find_constant_sort symbols sym))
                then has_unbound := true
            | _ -> ())
          rewritten;
        if !has_unbound then None else Some rewritten)
      param_body_assumes
  in
  let cap_sorts = List.map snd captured_vars in
  let lam_sym =
    Logic.Symbol.Lambda { sorts = cap_sorts @ in_sorts @ [ out_sort ]; definition = canonical_body }
  in
  let result_sort = Encoding.sort_of result_type in
  let lam_term, canonical_lam_term =
    match captured_vars with
    | [] ->
        Symbols.declare symbols (Logic.Constant (lam_sym, result_sort));
        (Logic.Symbol lam_sym, Logic.Symbol lam_sym)
    | captured ->
        Symbols.declare symbols (Logic.Function (lam_sym, cap_sorts, result_sort));
        ( Logic.Apply (lam_sym, List.map (fun (sym, _) -> Logic.Symbol sym) captured),
          Logic.Apply (lam_sym, List.map (fun (sym, _) -> Logic.Symbol sym) canonical_cap_vars) )
  in
  let applied_canon =
    Logic.Apply
      ( Logic.Symbol.Apply (in_sorts @ [ out_sort ]),
        canonical_lam_term :: List.map (fun (sym, _) -> Logic.Symbol sym) canonical_param_vars )
  in
  Theory.add_axiom ctx.theory
    (Logic.forall ~trigger:[ applied_canon ]
       ( canonical_all_vars,
         Logic.conjunction (Logic.equal applied_canon canonical_body :: canonical_body_assumes) ));
  (lam_term, closed_body_assumes)

and lower_statement (ctx : Lower_state.context) (store : Store.t) (statement : Mir.statement) :
    Vc.block * Lower_state.outcome =
  let env = Theory.env ctx.theory in
  let location = Env.locate env ctx.source statement.origin in
  match (ctx.spec, statement.kind) with
  | ( Some spec,
      Basic
        (Assign
           {
             target = { root = Local local; projections = [] };
             value = Specification (Quantified { quantifier; range; parameter; matches; body });
           }) ) ->
      let ev = eval_quantifier ctx store spec quantifier range ~parameter ~matches ~body in
      let ty = Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_ in
      let store = Store.bind store (Locals.make_key ctx.infos local) ty ev.term in
      (Vc.of_evaluated ev, Lower_state.continue_with store)
  | ( Some _,
      Basic
        (Assign
           {
             target = { root = Local local; projections = [] };
             value = Lambda { body = body_index; captures; _ };
           }) ) -> (
      let result_type = Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_ in
      match result_type with
      | Types.Function _ when body_index < Array.length ctx.lambdas ->
          let lambda_body = ctx.lambdas.(body_index) in
          let capture_vc, capture_values =
            List.fold_left
              (fun (vc, acc) (capture : Mir.capture) ->
                let c_vc, term = Lower_state.read_place ctx store capture.place in
                let ty = Encoding.substitute_type env ctx.substitution capture.type_ in
                (vc @ c_vc, acc @ [ (capture.local, ty, term) ]))
              ([], []) captures
          in
          let lam_term, closed_assumes =
            build_canonical_lambda ctx ~lambda_body ~captures:capture_values ~result_type
          in
          let store = Store.bind store (Locals.make_key ctx.infos local) result_type lam_term in
          (capture_vc @ Vc.assume_all closed_assumes, Lower_state.continue_with store)
      | _ -> Env.raise_unsupported location Unreadable_function_value)
  | ( Some _,
      Basic
        (Assign
           { target = { root = Local local; projections = [] }; value = Function_value _ as rvalue })
    ) ->
      let result_type = Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_ in
      let rv_vc, store, fn_val =
        Lower_state.lower_rvalue ctx store rvalue ~origin:statement.origin ~result_type
      in
      let store = Store.bind store (Locals.make_key ctx.infos local) result_type fn_val in
      (rv_vc, Lower_state.continue_with store)
  | Some _, Basic (Assign { target = { projections = _ :: _; _ }; _ }) ->
      Env.raise_unsupported Whole_definition Nonreturning_specification_call
  | Some _, Choose { target = { root = Local local; projections = [] }; choice } -> (
      let target_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(local).type_ in
      let choice_vc, choice_out =
        lower_choice (with_spec_sort ctx (Encoding.sort_of target_ty)) store choice
      in
      match choice_out.value with
      | None -> Env.raise_unsupported Whole_definition Nonreturning_specification_call
      | Some (prefix, next_store, term) ->
          let store = Store.bind next_store (Locals.make_key ctx.infos local) target_ty term in
          ( choice_vc,
            {
              fallthrough = Some (prefix, store);
              breaks = choice_out.breaks;
              continues = choice_out.continues;
              returns = choice_out.returns;
              yields = choice_out.yields;
              cancels = choice_out.cancels;
            } ))
  | ( Some spec,
      For
        {
          loop = { quantified = Some { quantifier; decides }; _ };
          iteration = Range { start; stop; inclusive };
          part;
          elements;
          bindings;
          body;
        } ) ->
      let start_vc, start_term = Lower_state.read_operand ctx store start in
      let stop_ev =
        match elements with
        | Some { count; _ } -> snd (eval_spec_block ctx store ~expected_sort:Logic.Int count)
        | None ->
            let stop_vc, stop_term = Lower_state.read_operand ctx store stop in
            Vc.flatten_to_evaluated stop_vc stop_term
      in
      let start_ev = Vc.flatten_to_evaluated start_vc start_term in
      let part_ty = Encoding.substitute_type env ctx.substitution ctx.infos.(part).type_ in
      let binder = Symbols.fresh_name (Theory.symbols ctx.theory) "spec_q" in
      let sort = Encoding.sort_of part_ty in
      let binder_term = Logic.Symbol binder in
      let domain =
        Encoding.make_in_values part_ty binder_term ~low:start_ev.term ~high:stop_ev.term ~inclusive
      in
      let inner_ctx =
        { ctx with spec = Some { spec with binders = (binder, sort, domain) :: spec.binders } }
      in
      let inner_store = Store.bind store (Locals.make_key ctx.infos part) part_ty binder_term in
      let bind_vc, bind_out = lower_statements inner_ctx inner_store bindings.statements in
      let after_bind_store =
        match bind_out.fallthrough with Some (_, s) -> s | None -> inner_store
      in
      let body_vc, body_out = lower_statements inner_ctx after_bind_store body.statements in
      let after_body_store =
        match body_out.fallthrough with Some (_, s) -> s | None -> after_bind_store
      in
      let bind_ev = Vc.flatten_to_evaluated bind_vc (Logic.Boolean true) in
      let body_ev = Vc.flatten_to_evaluated body_vc (Logic.Boolean true) in
      let decides_key = Locals.make_key ctx.infos decides in
      let holds =
        match Locals.find_opt decides_key after_body_store.locals with
        | Some term -> term
        | None -> Logic.Boolean (quantifier = Forall)
      in
      let lifted_assumes =
        lift_quantified_assumptions binder sort domain (Logic.Boolean true) bind_ev.assumptions
          body_ev.assumptions
      in
      let formula =
        match quantifier with
        | Forall -> Logic.forall ([ (binder, sort) ], Logic.( ==> ) domain holds)
        | Exists -> Logic.Exists ([ (binder, sort) ], Logic.( &&& ) domain holds)
      in
      Theory.note_written_quantifier ctx.theory formula;
      let bind_check_guard =
        Logic.conjunction (start_ev.assumptions @ stop_ev.assumptions @ [ domain ])
      in
      let body_check_guard =
        Logic.conjunction
          (start_ev.assumptions @ stop_ev.assumptions @ (domain :: bind_ev.assumptions))
      in
      let wrapped_checks =
        List.map (close_check_under_binder binder sort bind_check_guard) bind_ev.checks
        @ List.map (close_check_under_binder binder sort body_check_guard) body_ev.checks
      in
      let store = Store.bind store decides_key Types.bool formula in
      ( Vc.assert_all (start_ev.checks @ stop_ev.checks @ wrapped_checks)
        @ Vc.assume_all (start_ev.assumptions @ stop_ev.assumptions @ lifted_assumes),
        Lower_state.continue_with store )
  | ( Some _,
      Basic
        ( Live _ | Dead _ | Loan_start _ | Loan_end _ | Echo _ | Assert _ | Ghost_assert _ | Proof _
        | Evaluated_assert _ ) ) ->
      ([], Lower_state.continue_with store)
  | Some spec, Jump (Return returned) ->
      let ret_vc, term =
        match returned with
        | Some operand -> Lower_state.read_operand ctx store operand
        | None -> ([], Logic.Apply (Logic.Symbol.Unit, []))
      in
      spec.returned := Some term;
      (ret_vc, Lower_state.terminated)
  | Some spec, Jump (Unreachable | Written_unreachable) ->
      spec.hit_unreachable := true;
      (Vc.assume (Logic.Boolean false), Lower_state.terminated)
  | Some spec, Jump Todo ->
      Theory.add_hole ctx.theory (ctx.source.key, Obligation.Node statement.origin);
      spec.hit_todo := true;
      ([], Lower_state.terminated)
  | ( Some _,
      ( Choose _ | Assert_by_bit_vector _ | While _ | For _ | Fork _ | Provide _ | Resume _ | Yield _
      | Jump (Break | Continue | Cancel _) ) ) ->
      Env.raise_unsupported Whole_definition Nonreturning_specification_call
  | ( None,
      Basic
        (Assign
           {
             target = { root = Local local; projections = [] };
             value = Operand (Borrow { place; mode = Language.Mode.Mut; _ });
           }) ) ->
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
  | None, Basic (Assign { target; value = Lambda { body = body_index; captures; is_argument } }) ->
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
                   && List.for_all (fun (mode, _) -> mode <> Language.Mode.Mut) inputs -> (
                let capture_values =
                  List.map (fun (local, ty, term, _) -> (local, ty, term)) eval_captures
                in
                try
                  Some
                    (fst
                       (build_canonical_lambda ctx ~lambda_body ~captures:capture_values
                          ~result_type))
                with Env.Unsupported _ -> None)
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
  | ( None,
      Basic
        (Assign { target; value = Function_value { path; instantiation; is_argument } as rvalue }) )
    ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let rv_vc, store, fn_val =
        Lower_state.lower_rvalue ctx store rvalue ~origin:statement.origin ~result_type
      in
      let write_vc, store = Lower_state.write_place ctx store target fn_val in
      let store =
        match target with
        | { root = Local local; projections = [] } ->
            Store.record_callable store (Locals.make_key ctx.infos local)
              (Named_function { path; instantiation; type_ = result_type })
        | _ -> store
      in
      let fn_vc =
        if is_argument then []
        else
          Lambdas.verify_function_ref ctx ~path ~instantiation ~fn_ty:result_type ~fn_val
            ~cb_opt:None ~origin:statement.origin
      in
      (rv_vc @ fn_vc @ write_vc, Lower_state.continue_with store)
  | _, Basic (Assign { target; value }) ->
      let result_type = Encoding.compute_place_type env ctx.substitution ctx.infos target in
      let rv_vc, store, term =
        Lower_state.lower_rvalue ctx store value ~origin:statement.origin ~result_type
      in
      let write_vc, store = Lower_state.write_place ctx store target term in
      let store =
        if Option.is_some ctx.spec then store
        else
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
  | _, Basic (Call { destination; call }) -> lower_call ctx store ~destination call
  | _, Basic (Lend { part; call }) -> lower_lend ctx store ~part call
  | None, Choose { target; choice } -> (
      let choice_vc, choice_out = lower_choice ctx store choice in
      match choice_out.value with
      | None ->
          ( choice_vc,
            {
              fallthrough = None;
              breaks = choice_out.breaks;
              continues = choice_out.continues;
              returns = choice_out.returns;
              yields = choice_out.yields;
              cancels = choice_out.cancels;
            } )
      | Some (prefix, next_store, term) ->
          let write_vc, final_store = Lower_state.write_place ctx next_store target term in
          ( choice_vc @ write_vc,
            {
              fallthrough = Some (prefix, final_store);
              breaks = choice_out.breaks;
              continues = choice_out.continues;
              returns = choice_out.returns;
              yields = choice_out.yields;
              cancels = choice_out.cancels;
            } ))
  | None, While { loop; condition; body; failed; compared } ->
      Loops.lower_while ~lower_statements ~lower_block ctx store ~loop ~condition ~body ~failed
        ~compared
  | None, For { loop; iteration; part; elements; bindings; body; _ } ->
      Loops.lower_for ~lower_statements ~lower_block ctx store ~loop ~iteration ~part ~elements
        ~bindings ~body
  | None, Basic (Assert condition) ->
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
  | None, Basic (Ghost_assert { condition; by_bit_vector }) ->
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
  | None, Assert_by_bit_vector { condition; code; _ } -> (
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
  | None, Basic (Evaluated_assert code) ->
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
      let eval_ctx = { ctx with is_ghost = true; infos = code.body.locals } in
      let body_vc, body_out = lower_statements eval_ctx store code.body.code.statements in
      let learned_vc =
        match body_out.returns with
        | [ { value = Some term; _ } ] -> Vc.assume term
        | returns ->
            Vc.assume_all
              (List.filter_map
                 (fun (ret : Lower_state.return_exit) ->
                   Option.map
                     (fun term -> Logic.( ==> ) (Logic.conjunction ret.path) term)
                     ret.value)
                 returns)
      in
      ( Vc.scope body_vc @ check_vc @ Vc.assume eval_term @ learned_vc,
        Lower_state.continue_with store )
  | None, Basic (Proof code) ->
      let proof_ctx = { ctx with is_ghost = true; infos = code.body.locals } in
      let proof_vc, proof_out = lower_statements proof_ctx store code.body.code.statements in
      if proof_out.returns <> [] then (proof_vc, Lower_state.continue_with store)
      else (proof_vc, Lower_state.terminated)
  | None, Basic (Dead locals) ->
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
              | Some moment, Some term ->
                  let ty = Encoding.substitute_type env ctx.substitution info.type_ in
                  fst
                    (Calls.assert_type_invariant ctx.theory store
                       ~location:(Env.locate env ctx.source info.origin)
                       ~moment ty term)
              | _ -> [])
          locals
      in
      let keys = List.map (Locals.make_key ctx.infos) locals in
      let lend_end_vc, store = Store.finish_lends_for_locals store keys in
      (lend_end_vc @ checks_vc, Lower_state.continue_with (Store.remove_locals store keys))
  | None, Basic (Loan_start { loan; borrowed; _ }) ->
      let store =
        match borrowed with
        | Borrow { place = { root = Local local; projections = [] }; _ }
        | Use { place = { root = Local local; projections = [] }; _ } ->
            Store.attach_loan store loan (Locals.make_key ctx.infos local)
        | _ -> store
      in
      ([], Lower_state.continue_with store)
  | None, Basic (Loan_end loans) ->
      let lend_end_vc, store = Store.finish_lends_for_loans store loans in
      (lend_end_vc, Lower_state.continue_with store)
  | None, Basic (Live _ | Echo _) -> ([], Lower_state.continue_with store)
  | None, Jump (Return returned) ->
      let ret_vc, ret_term =
        match returned with
        | Some operand ->
            let vc, term = Lower_state.read_operand ctx store operand in
            (vc, Some term)
        | None -> ([], None)
      in
      let prov_vc, store = havoc_provided_mut ctx store in
      let lend_end_vc, store = Store.finish_all_lends store in
      let exit_vc = ret_vc @ prov_vc @ lend_end_vc in
      ( exit_vc,
        {
          Lower_state.terminated with
          returns =
            [
              {
                path = [];
                facts = Vc.collect_assumptions exit_vc;
                store;
                value = ret_term;
                origin = statement.origin;
              };
            ];
        } )
  | None, Yield { mode; part } ->
      let yield_vc, lent_term = eval_yielded ctx store part in
      ( yield_vc,
        {
          Lower_state.terminated with
          yields =
            [
              {
                path = [];
                facts = Vc.collect_assumptions yield_vc;
                store;
                mode;
                value = lent_term;
                yielded = part;
                origin = statement.origin;
              };
            ];
        } )
  | None, Jump Break -> ([], { Lower_state.terminated with breaks = [ { path = []; store } ] })
  | None, Jump Continue -> ([], { Lower_state.terminated with continues = [ { path = []; store } ] })
  | None, Jump Unreachable -> ([], Lower_state.terminated)
  | None, Jump Written_unreachable ->
      ( Vc.assert_check (Vc.make_check location Unreachable_reached (Logic.Boolean false)),
        Lower_state.terminated )
  | None, Jump Todo ->
      Theory.add_hole ctx.theory (ctx.source.key, location);
      ([], Lower_state.terminated)
  | None, Provide { target; provided; body; _ } -> (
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
      let provided_facts =
        if body_out.returns = [] && body_out.yields = [] then []
        else Vc.collect_assumptions provided_vc
      in
      let returns =
        List.map
          (fun (ret : Lower_state.return_exit) ->
            { ret with store = pop_provided ret.store; facts = provided_facts @ ret.facts })
          body_out.returns
      in
      let yields =
        List.map
          (fun (y : Lower_state.yield_exit) ->
            { y with store = pop_provided y.store; facts = provided_facts @ y.facts })
          body_out.yields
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
              returns;
              yields;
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
              returns;
              yields;
              cancels = havoc_cancels body_out.cancels;
            } ))
  | None, Fork { concurrent; branches; _ } -> (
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
  | None, Resume { winner; exits } -> (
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
      let returns =
        List.concat_map
          (fun (guard, _, (out : Lower_state.outcome)) ->
            Lower_state.guard_returns guard out.returns)
          arm_results
      in
      let yields =
        List.concat_map
          (fun (guard, _, (out : Lower_state.outcome)) -> Lower_state.guard_yields guard out.yields)
          arm_results
      in
      let cancels =
        List.concat_map
          (fun (guard, _, (out : Lower_state.outcome)) ->
            Lower_state.guard_cancels guard out.cancels)
          arm_results
      in
      match Lower_state.merge_exit_stores live_exits with
      | None ->
          ( winner_vc @ branch_vc,
            { fallthrough = None; breaks; continues = []; returns; yields; cancels } )
      | Some post_store ->
          let exit_guard = Logic.disjunction (List.map fst live_exits) in
          ( winner_vc @ branch_vc @ Vc.guard exit_guard,
            {
              fallthrough = Some ([ exit_guard ], post_store);
              breaks;
              continues = [];
              returns;
              yields;
              cancels;
            } ))
  | None, Jump (Cancel { winner; number; returned; _ }) ->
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
          Lower_state.terminated with
          cancels = [ { path = []; winner; number; store = cancel_store } ];
        } )

let lower_body theory ~source ~substitution ~is_ghost ?derived_default_for ?(lambdas = [||])
    ?(callbacks = []) ?charges ~termination store (body : Mir.body) =
  let ctx : Lower_state.context =
    {
      theory;
      source;
      substitution;
      is_ghost;
      spec = None;
      derived_default_for;
      lambdas;
      callbacks;
      charges;
      termination;
      infos = body.locals;
      provided_mut = [];
    }
  in
  let vc, out = lower_statements ctx store body.code.statements in
  match out.fallthrough with
  | None -> (vc, out)
  | Some _ -> Env.raise_bug "a body whose end control reaches"

let lower_body_for_cost theory ~source ~substitution ~counter self_type (body : Mir.body) =
  let tracker =
    Charges.create_tracker theory ~substitution ~locals:Locals.empty ~promises:[] ~body:(Some body)
  in
  let start = Store.init_costs Store.empty [ (counter, []) ] in
  try
    let _, out =
      lower_body theory ~source ~substitution ~is_ghost:false ~charges:tracker ~termination:None
        start body
    in
    List.fold_left
      (fun acc (ret : Lower_state.return_exit) ->
        match ret.value with
        | Some term -> (
            match (List.assoc_opt counter ret.store.costs.spent, counter.resource) with
            | Some spent, Metric Time ->
                Some (Logic.add spent (Potentials.compute_potential theory self_type term))
            | Some spent, Metric (Allocations | Allocated_bytes) -> Some spent
            | _ -> acc)
        | None -> acc)
      None out.returns
  with Env.Unsupported _ -> None

let eval_spec (theory : Theory.t) ~in_axiom (spec_ctx : Theory.spec_context) (formula : Mir.formula)
    : Vc.evaluated =
  let env = Theory.env theory in
  let expected_sort =
    Encoding.sort_of (Encoding.substitute_type env spec_ctx.substitution formula.type_)
  in
  let store : Store.t =
    {
      Store.empty with
      locals = remove_temporaries spec_ctx.locals;
      types = spec_ctx.types;
      old_locals = spec_ctx.old_locals;
      self = spec_ctx.self;
      old_self = spec_ctx.old_self;
      self_type = spec_ctx.self_type;
      visited = spec_ctx.visited;
    }
  in
  let spec : Lower_state.spec_state =
    {
      in_axiom;
      result = spec_ctx.result;
      final_result = spec_ctx.final_result;
      binders = spec_ctx.binders;
      holds_when = spec_ctx.holds_when;
      expected_sort;
      returned = ref None;
      hit_todo = ref false;
      hit_unreachable = ref false;
    }
  in
  let ctx : Lower_state.context =
    {
      theory;
      source = spec_ctx.source;
      substitution = spec_ctx.substitution;
      is_ghost = true;
      spec = Some spec;
      derived_default_for = None;
      lambdas = formula.lambdas;
      callbacks = [];
      charges = None;
      termination = None;
      infos = formula.locals;
      provided_mut = [];
    }
  in
  snd (eval_spec_block ctx store ~expected_sort formula.value)
