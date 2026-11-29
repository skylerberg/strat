type context = {
  theory : Theory.t;
  source : Env.source;
  substitution : Types.substitution;
  locals : Logic.term Locals.t;
  types : Types.ty Locals.t;
  old_locals : Logic.term Locals.t;
  self : Logic.term option;
  old_self : Logic.term option;
  self_type : Types.ty option;
  result : Logic.term option;
  final_result : Logic.term option;
  visited : Logic.term option;
  lambdas : Mir.body array;
  binders : (Logic.symbol * Logic.sort * Logic.term) list;
  holds_when : Types.condition;
}

type evaluated = { term : Logic.term; assumptions : Logic.term list; checks : Vc.check list }

let evaluating_requires : Path.t list ref = ref []
let in_axiom_eval : bool ref = ref false

let with_evaluating_requires path run =
  let saved = !evaluating_requires in
  evaluating_requires := path :: saved;
  Fun.protect ~finally:(fun () -> evaluating_requires := saved) run

let remove_temporaries locals =
  Locals.filter
    (fun key _ -> match key with Locals.Mir_local _ -> false | Core_local _ -> true)
    locals

let close_check_under_binder binder sort guard (check : Vc.check) =
  let goal = Logic.forall ([ (binder, sort) ], Logic.( ==> ) guard check.goal) in
  { check with goal }

let close_check_under_condition condition (check : Vc.check) =
  { check with goal = Logic.( ==> ) condition check.goal }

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

let eval_constant (ty : Types.ty) (constant : Mir.constant) =
  match constant with
  | Unit -> Logic.Apply (Logic.Symbol.Unit, [])
  | Integer number -> Logic.Integer number
  | Boolean truth -> Logic.Boolean truth
  | Float number -> (
      match Encoding.find_float_format ty with
      | Some format -> Operations.make_float_literal format number
      | None -> Env.raise_unsupported Whole_definition Float_literal_without_type)

let merge_contexts ~condition (left : context) (right : context) =
  let locals =
    Locals.merge
      (fun _ l r ->
        match (l, r) with
        | Some l, Some r when l == r || l = r -> Some l
        | Some l, Some r -> Some (Logic.ite condition l r)
        | Some v, None | None, Some v -> Some v
        | None, None -> None)
      left.locals right.locals
  in
  let types = Locals.union (fun _ l _ -> Some l) left.types right.types in
  { left with locals; types }

let rec eval_place (ctx : context) (infos : Mir.local_info array) (place : Mir.place) : evaluated =
  let env = Theory.env ctx.theory in
  let root_eval =
    match place.root with
    | Local local -> (
        match Locals.make_key infos local with
        | Core_local Self -> (
            match ctx.self with
            | Some self -> { term = self; assumptions = []; checks = [] }
            | None ->
                Env.raise_bug "`%s` reads `self` outside a method"
                  (Resolve.Names.show_key ctx.source.key))
        | key -> (
            match Locals.find_opt key ctx.locals with
            | Some term -> { term; assumptions = []; checks = [] }
            | None ->
                Env.raise_bug "`%s` reads an unbound local in a specification"
                  (Resolve.Names.show_key ctx.source.key)))
    | Constant { path; substitution } ->
        let combined = Types.substitute_substitution ctx.substitution substitution in
        let term = Theory.evaluate_constant ctx.theory path combined in
        { term; assumptions = []; checks = [] }
    | Literal { value; type_ } ->
        let ty = Encoding.substitute_type env ctx.substitution type_ in
        let term, assumes = Sequences.eval_literal ctx.theory value ty in
        { term; assumptions = assumes; checks = [] }
  in
  let from = ctx.source.definition in
  let _, result =
    List.fold_left
      (fun (prefix, acc) (projection : Mir.projection) ->
        let base = { place with projections = prefix } in
        let base_type = Encoding.compute_place_type ~from env ctx.substitution infos base in
        let projected = { place with projections = prefix @ [ projection ] } in
        let next_prefix = prefix @ [ projection ] in
        match projection with
        | Field field ->
            if Encoding.find_constructors ~from env base_type = None then
              Env.raise_unsupported Whole_definition (Hidden_field_of base_type);
            let field_type =
              Encoding.compute_place_type ~from env ctx.substitution infos projected
            in
            let selected = Encoding.select_field ~from env base_type None field acc.term in
            let range = Encoding.make_in_range field_type selected in
            (next_prefix, { acc with term = selected; assumptions = range :: acc.assumptions })
        | Variant_field { variant; field } ->
            if Encoding.find_constructors ~from env base_type = None then
              Env.raise_unsupported Whole_definition (Hidden_field_of base_type);
            let field_type =
              Encoding.compute_place_type ~from env ctx.substitution infos projected
            in
            let selected =
              Encoding.select_field ~from env base_type (Some variant) field acc.term
            in
            let range = Encoding.make_in_range field_type selected in
            (next_prefix, { acc with term = selected; assumptions = range :: acc.assumptions })
        | Element { index; origin; _ } ->
            let idx_ev = eval_operand ctx infos index in
            let elem_ev =
              Sequences.read_element ctx.theory ~source:ctx.source ~origin ~is_ghost:false base_type
                acc.term idx_ev.term
            in
            ( next_prefix,
              {
                term = elem_ev.term;
                assumptions = acc.assumptions @ idx_ev.assumptions @ elem_ev.assumptions;
                checks = acc.checks @ idx_ev.checks @ elem_ev.checks;
              } )
        | Range { start; stop; origin; _ } ->
            let start_ev = eval_operand ctx infos start in
            let stop_ev = Option.map (eval_operand ctx infos) stop in
            let range_ev =
              Sequences.read_range ctx.theory ~source:ctx.source ~origin ~is_ghost:false base_type
                acc.term start_ev.term
                (Option.map (fun (e : evaluated) -> e.term) stop_ev)
            in
            let stop_assumes =
              Option.fold ~none:[] ~some:(fun (e : evaluated) -> e.assumptions) stop_ev
            in
            let stop_checks =
              Option.fold ~none:[] ~some:(fun (e : evaluated) -> e.checks) stop_ev
            in
            ( next_prefix,
              {
                term = range_ev.term;
                assumptions =
                  acc.assumptions @ start_ev.assumptions @ stop_assumes @ range_ev.assumptions;
                checks = acc.checks @ start_ev.checks @ stop_checks @ range_ev.checks;
              } ))
      ([], root_eval) place.projections
  in
  result

and eval_operand (ctx : context) infos (operand : Mir.operand) : evaluated =
  let env = Theory.env ctx.theory in
  match operand with
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> eval_place ctx infos place
  | Immediate { value; type_ } ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      { term = eval_constant ty value; assumptions = []; checks = [] }

and find_operand_origin : Mir.operand -> Core.origin option = function
  | Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ } -> Some origin
  | Immediate _ -> None

and eval_call (ctx : context) infos (call : Mir.call) ~result_type : evaluated =
  let env = Theory.env ctx.theory in
  let location = Env.locate env ctx.source call.origin in
  let arg_evals =
    List.map (fun (arg : Mir.argument) -> eval_operand ctx infos arg.value) call.arguments
  in
  let arg_terms = List.map (fun e -> e.term) arg_evals in
  let arg_assumes = List.concat_map (fun e -> e.assumptions) arg_evals in
  let arg_checks = List.concat_map (fun e -> e.checks) arg_evals in
  let callee =
    Callee.resolve env ctx.substitution call.callee.target ~lends:None ~uses:call.callee.uses
  in
  match callee.target with
  | Definition
      ({ trait_method = Some { trait; name; receiver; self_type; evidence }; _ } as definition) -> (
      let method_ = Well_known.find_method (Path.Method { owner = trait.trait; name; receiver }) in
      match (method_, evidence, arg_terms) with
      | ( Some
            ( Fixed_width_integer_minimum_value | Fixed_width_integer_maximum_value
            | Fixed_width_integer_bit_width ),
          _,
          [] )
        when Types.find_integer_bits self_type <> None ->
          let term =
            match
              (method_, Types.find_integer_range self_type, Types.find_integer_bits self_type)
            with
            | Some Fixed_width_integer_minimum_value, Some (low, _), _ -> Logic.Integer low
            | Some Fixed_width_integer_maximum_value, Some (_, high), _ -> Logic.Integer high
            | Some Fixed_width_integer_bit_width, _, Some (bits, _) -> Logic.int bits
            | _ -> Env.raise_bug "fixed-width integer method without integer range"
          in
          { term; assumptions = arg_assumes; checks = arg_checks }
      | Some Equal_equal, _, [ left; right ] when Encoding.is_equality_identity env self_type ->
          { term = Logic.equal left right; assumptions = arg_assumes; checks = arg_checks }
      | ( Some Equal_equal,
          (Impl { impl = Derived _; _ } | Derived_for_view { viewed = Derived _; _ }),
          [ left; right ] ) ->
          {
            term = Theory.make_equality ctx.theory self_type left right;
            assumptions = arg_assumes;
            checks = arg_checks;
          }
      | _ ->
          eval_definition_call ctx call.origin location definition callee arg_terms arg_assumes
            arg_checks ~result_type)
  | Definition definition ->
      eval_definition_call ctx call.origin location definition callee arg_terms arg_assumes
        arg_checks ~result_type
  | Function_value -> (
      match call.callee.target with
      | Indirect callee_op ->
          let callee_ev = eval_operand ctx infos callee_op in
          let arg_sorts =
            List.map
              (fun (arg : Mir.argument) ->
                Encoding.sort_of
                  (Encoding.substitute_type env ctx.substitution
                     (Mir.extract_operand_type arg.value)))
              call.arguments
          in
          let apply_sym = Logic.Symbol.Apply (arg_sorts @ [ Encoding.sort_of result_type ]) in
          let term = Logic.Apply (apply_sym, callee_ev.term :: arg_terms) in
          {
            term;
            assumptions =
              callee_ev.assumptions @ arg_assumes @ [ Encoding.make_in_range result_type term ];
            checks = callee_ev.checks @ arg_checks;
          }
      | _ -> Env.raise_unsupported location Unreadable_function_value)
  | Intrinsic { operation = Scalar scalar; type_arguments } ->
      let types =
        match List.filter_map (function Types.Type ty -> Some ty | _ -> None) type_arguments with
        | [] -> (
            match
              List.map
                (fun (arg : Mir.argument) ->
                  Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type arg.value))
                call.arguments
            with
            | [] -> [ result_type ]
            | operand_types -> operand_types)
        | types -> types
      in
      let evaluated =
        Operations.eval_primitive ~is_spec:true ctx.theory ~source:ctx.source ~origin:call.origin
          scalar types arg_terms
          ~arguments:
            (List.map (fun (arg : Mir.argument) -> find_operand_origin arg.value) call.arguments)
          ~fallback:(fun () ->
            Logic.Symbol
              (Symbols.fresh (Theory.symbols ctx.theory) "spec_op" (Encoding.sort_of result_type)))
      in
      {
        term = evaluated.term;
        assumptions = arg_assumes @ evaluated.assumptions;
        checks = arg_checks @ evaluated.checks;
      }
  | Intrinsic { operation = Buffer buffer; type_arguments } ->
      let evaluated =
        Sequences.eval_buffer_intrinsic ctx.theory ~source:ctx.source ~origin:call.origin buffer
          type_arguments result_type arg_terms
      in
      {
        term = evaluated.term;
        assumptions = arg_assumes @ evaluated.assumptions;
        checks = arg_checks @ evaluated.checks;
      }
  | Intrinsic { operation = Runtime runtime; _ } ->
      let evaluated =
        Sequences.eval_runtime_intrinsic ctx.theory ~source:ctx.source ~origin:call.origin runtime
          result_type arg_terms
      in
      {
        term = evaluated.term;
        assumptions = arg_assumes @ evaluated.assumptions;
        checks = arg_checks @ evaluated.checks;
      }
  | Intrinsic { operation; _ } ->
      Env.raise_unsupported location (Intrinsic_at_parameter { operation; parameter = result_type })

and eval_definition_call (ctx : context) (origin : Core.origin) location
    (definition : Callee.definition) (callee : Callee.t) arg_terms arg_assumes arg_checks
    ~result_type =
  let env = Theory.env ctx.theory in
  (match definition.trait_method with
  | Some { trait; self_type; _ } ->
      Theory.assume_laws_for_bound ctx.theory ~trait ~for_type:self_type
  | None -> ());
  let may_abort = Callee.may_abort env definition in
  let symbols = Theory.symbols ctx.theory in
  let make_fresh_symbol () =
    let sym = Symbols.fresh symbols "spec_call" (Encoding.sort_of result_type) in
    Logic.Symbol sym
  in
  match definition.contract with
  | Some contract
    when contract.is_logic_function && Env.remove_panic callee.uses = Types.no_capabilities ->
      let sequence_at_element =
        match definition.trait_method with
        | Some { trait; name = "at"; self_type; _ } when Well_known.is Index trait.trait ->
            Encoding.find_sequence_type_element self_type
        | _ -> None
      in
      let arg_types =
        List.map
          (fun (parameter : Mir.parameter) ->
            let sub = definition.substitution_of contract.callee_clauses in
            Encoding.substitute_type env sub parameter.type_)
          contract.callee_clauses.parameters
      in
      let arg_sorts = List.map Encoding.sort_of arg_types in
      let fn_symbol, is_limited =
        match sequence_at_element with
        | Some element ->
            Theory.ensure_sequence_axioms ctx.theory element;
            let sym =
              Logic.Symbol.Function
                {
                  callee = Well_known.make_method_path Index_at;
                  type_arguments = [ Types.Type element ];
                }
            in
            Symbols.declare symbols (Logic.Function (sym, arg_sorts, Encoding.sort_of result_type));
            (sym, false)
        | None ->
            Theory.apply_function_or_limited ctx.theory ~callee:definition.path
              ~type_arguments:definition.type_arguments ~sorts:arg_sorts ~result_type
      in
      let can_call_symbol =
        Logic.Symbol.Can_call
          { callee = definition.path; type_arguments = definition.type_arguments }
      in
      Symbols.declare symbols (Logic.Function (can_call_symbol, arg_sorts, Logic.Bool));
      let applied = Logic.Apply (fn_symbol, arg_terms) in
      if may_abort && Option.is_none sequence_at_element then begin
        Theory.note_withheld ctx.theory fn_symbol definition.path;
        { term = applied; assumptions = arg_assumes; checks = arg_checks }
      end
      else if is_limited then
        {
          term = applied;
          assumptions = arg_assumes @ [ Encoding.make_in_range result_type applied ];
          checks = arg_checks;
        }
      else begin
        let term_checks =
          if !in_axiom_eval then []
          else
            let paired =
              List.mapi
                (fun idx (ty, term) -> (idx, ty, term))
                (List.combine
                   (List.take (min (List.length arg_types) (List.length arg_terms)) arg_types)
                   (List.take (min (List.length arg_types) (List.length arg_terms)) arg_terms))
            in
            Theory.check_spec_call ctx.theory ~origin callee paired
        in
        if List.exists (Path.equal definition.path) !evaluating_requires then
          {
            term = applied;
            assumptions = arg_assumes @ [ Encoding.make_in_range result_type applied ];
            checks = arg_checks @ term_checks;
          }
        else begin
          let entry_clauses = Contracts.select_precondition_clauses contract in
          let entry_sub = definition.substitution_of entry_clauses in
          let req_ctx =
            let self = ref None in
            let locals =
              List.fold_left2
                (fun acc (parameter : Mir.parameter) term ->
                  let ty = Encoding.substitute_type env entry_sub parameter.type_ in
                  match parameter.local with
                  | Self ->
                      self := Some (ty, term);
                      acc
                  | local -> Locals.add (Locals.Core_local local) term acc)
                Locals.empty entry_clauses.parameters
                (List.take (List.length entry_clauses.parameters) arg_terms)
            in
            let types =
              List.fold_left
                (fun acc (parameter : Mir.parameter) ->
                  let ty = Encoding.substitute_type env entry_sub parameter.type_ in
                  match parameter.local with
                  | Self -> acc
                  | local -> Locals.add (Locals.Core_local local) ty acc)
                Locals.empty entry_clauses.parameters
            in
            {
              ctx with
              source = entry_clauses.callee;
              substitution = entry_sub;
              locals;
              types;
              old_locals = locals;
              self = Option.map snd !self;
              old_self = Option.map snd !self;
              self_type = Option.map fst !self;
              result = None;
            }
          in
          let entry_pairs = List.mapi (fun position term -> (position, term)) arg_terms in
          let type_names = Fixes.list_type_names entry_sub in
          let saved_eval = !evaluating_requires in
          evaluating_requires := definition.path :: saved_eval;
          let req_evals, cond_use_checks =
            Fun.protect
              ~finally:(fun () -> evaluating_requires := saved_eval)
              (fun () ->
                let reqs =
                  List.filter_map
                    (fun (req : Mir.requirement) ->
                      match Conditions.decide env ~substitution:entry_sub req.clause.holds_when with
                      | Always | In_run _ -> Some (req, eval req_ctx req.clause)
                      | Elsewhere (Some undecided) ->
                          Theory.note_undecided_condition ctx.theory undecided;
                          None
                      | Elsewhere None -> None)
                    entry_clauses.requires
                in
                let cond_uses =
                  List.concat_map
                    (fun (conditional : Mir.conditional_use) ->
                      let capabilities =
                        Types.list_capabilities
                          (Types.substitute_capabilities entry_sub
                             (Types.make_capability_set [ conditional.capability ]))
                      in
                      match capabilities with
                      | [] -> []
                      | capability :: _ ->
                          List.concat_map
                            (fun (req : Mir.requirement) ->
                              match
                                Conditions.decide env ~substitution:entry_sub req.clause.holds_when
                              with
                              | Elsewhere (Some undecided) ->
                                  Theory.note_undecided_condition ctx.theory undecided;
                                  []
                              | Elsewhere None -> []
                              | Always | In_run _ ->
                                  let ev = eval req_ctx req.clause in
                                  let fixes =
                                    Fixes.list_required_fixes ctx.theory ~source:ctx.source
                                      entry_clauses req ev.term entry_pairs ~type_names
                                  in
                                  let check =
                                    Vc.make_check ~is_panic_gated:false ~fixes
                                      ~cited:(entry_clauses.callee.key, req.clause.origin)
                                      ~holds_when:
                                        (Types.substitute_condition entry_sub req.clause.holds_when)
                                      location
                                      (Precondition_may_use
                                         {
                                           capability = Types.find_base capability;
                                           clause = Env.quote entry_clauses.callee req.clause.origin;
                                           call = { at = location; callee = Some definition.path };
                                         })
                                      ev.term
                                  in
                                  ev.checks @ [ check ])
                            conditional.unless)
                    entry_clauses.conditional_uses
                in
                (reqs, cond_uses))
          in
          let req_checks =
            List.concat_map
              (fun ((req : Mir.requirement), ev) ->
                let fixes =
                  Fixes.list_required_fixes ctx.theory ~source:ctx.source entry_clauses req ev.term
                    entry_pairs ~type_names
                in
                let check =
                  Vc.make_check ~fixes
                    ~cited:(entry_clauses.callee.key, req.clause.origin)
                    ~holds_when:(Types.substitute_condition entry_sub req.clause.holds_when)
                    location
                    (Precondition_may_fail
                       {
                         clause = Env.quote entry_clauses.callee req.clause.origin;
                         call = { at = location; callee = Some definition.path };
                       })
                    ev.term
                in
                ev.checks @ [ check ])
              req_evals
          in
          let theorem_ensures =
            if not (Types.equal result_type Types.unit) then []
            else
              List.concat_map
                (fun (clauses : Contracts.clauses) ->
                  let sub = definition.substitution_of clauses in
                  let self_opt = ref None in
                  let locals =
                    List.fold_left2
                      (fun acc (parameter : Mir.parameter) term ->
                        let ty = Encoding.substitute_type env sub parameter.type_ in
                        match parameter.local with
                        | Self ->
                            self_opt := Some (ty, term);
                            acc
                        | local -> Locals.add (Locals.Core_local local) term acc)
                      Locals.empty clauses.parameters
                      (List.take (List.length clauses.parameters) arg_terms)
                  in
                  let types =
                    List.fold_left
                      (fun acc (parameter : Mir.parameter) ->
                        let ty = Encoding.substitute_type env sub parameter.type_ in
                        match parameter.local with
                        | Self -> acc
                        | local -> Locals.add (Locals.Core_local local) ty acc)
                      Locals.empty clauses.parameters
                  in
                  let ens_ctx =
                    {
                      ctx with
                      source = clauses.callee;
                      substitution = sub;
                      locals;
                      types;
                      old_locals = locals;
                      self = Option.map snd !self_opt;
                      old_self = Option.map snd !self_opt;
                      self_type = Option.map fst !self_opt;
                      result = Some applied;
                    }
                  in
                  List.concat_map
                    (fun (ens : Mir.formula) ->
                      try
                        let ev = eval ens_ctx ens in
                        ev.assumptions @ [ ev.term ]
                      with Env.Unsupported _ -> [])
                    clauses.ensures)
                (Contracts.list_clause_sets contract)
          in
          let extra_assumes =
            if Option.is_some sequence_at_element then
              [ Encoding.make_in_range result_type applied ]
            else (
              Theory.ensure_contract_axiom ctx.theory definition contract fn_symbol can_call_symbol;
              Logic.Apply (can_call_symbol, arg_terms)
              :: Encoding.make_in_range result_type applied
              :: theorem_ensures)
          in
          {
            term = applied;
            assumptions = extra_assumes @ arg_assumes;
            checks = arg_checks @ term_checks @ req_checks @ cond_use_checks;
          }
        end
      end
  | _ ->
      let term = make_fresh_symbol () in
      let assumes =
        if may_abort then arg_assumes
        else Theory.make_validity ctx.theory result_type term :: arg_assumes
      in
      { term; assumptions = assumes; checks = arg_checks }

and eval_rvalue (ctx : context) infos (value : Mir.rvalue) ~origin ~result_type : evaluated =
  let env = Theory.env ctx.theory in
  let location = Env.locate env ctx.source origin in
  match value with
  | Operand operand | Copy operand -> eval_operand ctx infos operand
  | Compare { comparison; left; right } ->
      let left_ty = Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type left) in
      let l = eval_operand ctx infos left in
      let r = eval_operand ctx infos right in
      {
        term = Operations.compare_terms left_ty comparison l.term r.term;
        assumptions = l.assumptions @ r.assumptions;
        checks = l.checks @ r.checks;
      }
  | Not inner ->
      let e = eval_operand ctx infos inner in
      { e with term = Logic.not_ e.term }
  | Is_variant { place; variant } ->
      let ty = Encoding.compute_place_type env ctx.substitution infos place in
      if Encoding.find_constructors env ty = None then
        Env.raise_unsupported location (Hidden_variant_of ty);
      let e = eval_place ctx infos place in
      { e with term = Logic.Is (Encoding.make_constructor_symbol ty (Some variant), e.term) }
  | Value_parameter parameter ->
      let symbol = Logic.Symbol.Generic_value { owner = parameter.owner; name = parameter.name } in
      { term = Logic.Symbol symbol; assumptions = []; checks = [] }
  | Convert { conversion = Widen | To_integer | To_view; value; _ } -> eval_operand ctx infos value
  | Convert { conversion = From_integer; value; _ } ->
      let e = eval_operand ctx infos value in
      let c =
        Operations.convert_from_integer ~is_spec:true ctx.theory ~source:ctx.source ~origin
          result_type e.term
      in
      { term = c.term; assumptions = e.assumptions @ c.assumptions; checks = e.checks @ c.checks }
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
      let op_evals = List.map (eval_operand ctx infos) operands in
      let op_terms = List.map (fun e -> e.term) op_evals in
      let op_assumes = List.concat_map (fun e -> e.assumptions) op_evals in
      let op_checks = List.concat_map (fun e -> e.checks) op_evals in
      let res =
        Operations.eval_primitive ~is_spec:true ctx.theory ~source:ctx.source ~origin operation
          types op_terms ~arguments:(List.map find_operand_origin operands) ~fallback:(fun () ->
            Logic.Symbol
              (Symbols.fresh (Theory.symbols ctx.theory) "spec_op" (Encoding.sort_of result_type)))
      in
      {
        term = res.term;
        assumptions = op_assumes @ res.assumptions;
        checks = op_checks @ res.checks;
      }
  | Construct { variant; fields; type_ } ->
      let ty = Encoding.substitute_type env ctx.substitution type_ in
      if Types.equal ty Types.unit then
        { term = Logic.Apply (Logic.Symbol.Unit, []); assumptions = []; checks = [] }
      else
        let field_evals = List.map (fun (name, op) -> (name, eval_operand ctx infos op)) fields in
        let assumes = List.concat_map (fun (_, e) -> e.assumptions) field_evals in
        let checks = List.concat_map (fun (_, e) -> e.checks) field_evals in
        let term =
          match Encoding.find_constructors env ty with
          | Some shape ->
              let shaped = Option.value (List.assoc_opt variant shape) ~default:[] in
              let args =
                List.map
                  (fun (name, _) ->
                    match List.assoc_opt name field_evals with
                    | Some e -> e.term
                    | None ->
                        Env.raise_bug "a construction of %s without its field %s" (Types.show ty)
                          name)
                  shaped
              in
              Logic.Apply (Encoding.make_constructor_symbol ty variant, args)
          | None ->
              Logic.Symbol (Symbols.fresh (Theory.symbols ctx.theory) "built" (Encoding.sort_of ty))
        in
        { term; assumptions = assumes; checks }
  | Specification Result -> (
      match ctx.result with
      | Some result -> { term = result; assumptions = []; checks = [] }
      | None ->
          Env.raise_bug "`%s` reads `result` outside an `ensures`"
            (Resolve.Names.show_key ctx.source.key))
  | Specification (Entry local) -> (
      match Locals.make_key infos local with
      | Core_local Self -> (
          match ctx.old_self with
          | Some self -> { term = self; assumptions = []; checks = [] }
          | None ->
              Env.raise_bug "`%s` reads `old(self)` outside a method"
                (Resolve.Names.show_key ctx.source.key))
      | key -> (
          match Locals.find_opt key ctx.old_locals with
          | Some term -> { term; assumptions = []; checks = [] }
          | None ->
              Env.raise_bug "`%s` reads the entry value of an unbound local"
                (Resolve.Names.show_key ctx.source.key)))
  | Specification (Identical (first, second)) ->
      let l = eval_operand ctx infos first and r = eval_operand ctx infos second in
      let first_ty =
        Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type first)
      in
      let extensionality =
        match Encoding.find_sequence_type_element first_ty with
        | Some element -> [ Theory.make_sequence_extensionality ctx.theory element l.term r.term ]
        | None -> []
      in
      {
        term = Logic.equal l.term r.term;
        assumptions = extensionality @ l.assumptions @ r.assumptions;
        checks = l.checks @ r.checks;
      }
  | Specification (Applied { function_; arguments; unconverted }) -> (
      let arg_evals = List.map (eval_operand ctx infos) arguments in
      let values = List.map (fun e -> e.term) arg_evals in
      let assumes = List.concat_map (fun e -> e.assumptions) arg_evals in
      let checks = List.concat_map (fun e -> e.checks) arg_evals in
      match (function_, values, unconverted) with
      | Log, [ arg ], [ unconverted_ty ] ->
          let ty = Encoding.substitute_type env ctx.substitution unconverted_ty in
          let log = Theory.make_log ctx.theory arg in
          let extra =
            match Encoding.find_bounds ty with
            | Some (_, high) ->
                [ Logic.(less_equal arg (Integer high) ==> less_equal log (int (Z.numbits high))) ]
            | None -> []
          in
          { term = log; assumptions = assumes @ extra; checks }
      | Power, [ base; exponent ], _ ->
          { term = Theory.make_power ctx.theory base exponent; assumptions = assumes; checks }
      | Callback_cost metric, [ fn_term ], _ ->
          let fn_ty =
            Encoding.substitute_type env ctx.substitution
              (Mir.extract_operand_type (List.hd arguments))
          in
          let bound = List.map (fun (sym, _, _) -> sym) ctx.binders in
          {
            term = Method_costs.make_callback_cost ctx.theory ~bound metric fn_ty fn_term;
            assumptions = assumes;
            checks;
          }
      | Callback_ensures, _ :: _, _ ->
          let sorts =
            List.map
              (fun operand ->
                Encoding.sort_of
                  (Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type operand)))
              arguments
          in
          {
            term = Logic.Apply (Logic.Symbol.Callback_ensures sorts, values);
            assumptions = assumes;
            checks;
          }
      | _ -> Env.raise_unsupported location Specification_function)
  | Specification (Quantified { quantifier; range; parameter; matches; body }) ->
      eval_quantifier ctx infos quantifier range ~parameter ~matches ~body
  | Array elements ->
      let elem_evals = List.map (eval_operand ctx infos) elements in
      let term, assumes =
        Sequences.build_array ctx.theory result_type (List.map (fun e -> e.term) elem_evals)
      in
      {
        term;
        assumptions = assumes @ List.concat_map (fun e -> e.assumptions) elem_evals;
        checks = List.concat_map (fun e -> e.checks) elem_evals;
      }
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
      let bridge =
        match Contracts.find_function_contract env path with
        | Some contract when contract.is_logic_function -> (
            let entry_clauses = Contracts.select_precondition_clauses contract in
            match result_type with
            | Types.Function { inputs; output; _ } ->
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
                let direct = Logic.Apply (fn_sym, arg_terms) in
                let _ = entry_clauses in
                [ Logic.forall ~trigger:[ applied ] (binders, Logic.equal applied direct) ]
            | _ -> [])
        | _ -> []
      in
      { term = fn_val; assumptions = bridge; checks = [] }
  | Lambda { body = body_index; captures; _ } -> (
      match result_type with
      | Types.Function _ when body_index < Array.length ctx.lambdas ->
          let lambda_body = ctx.lambdas.(body_index) in
          let capture_evals =
            List.map
              (fun (capture : Mir.capture) ->
                ( capture.local,
                  Encoding.substitute_type env ctx.substitution capture.type_,
                  eval_place ctx infos capture.place ))
              captures
          in
          let capture_values =
            List.map (fun (local, ty, ev) -> (local, ty, ev.term)) capture_evals
          in
          let lam_term, closed_body_assumes =
            build_canonical_lambda ctx ~lambda_body ~captures:capture_values ~result_type
          in
          {
            term = lam_term;
            assumptions =
              closed_body_assumes @ List.concat_map (fun (_, _, ev) -> ev.assumptions) capture_evals;
            checks = List.concat_map (fun (_, _, ev) -> ev.checks) capture_evals;
          }
      | _ -> Env.raise_unsupported location Unreadable_function_value)
  | Specification Visited -> (
      match ctx.visited with
      | Some visited -> { term = visited; assumptions = []; checks = [] }
      | None ->
          Env.raise_bug "`%s` reads `visited` outside a `for` loop"
            (Resolve.Names.show_key ctx.source.key))
  | Specification (Map entries) ->
      let evaluated_entries =
        List.map
          (fun (key, value) ->
            let k = eval_operand ctx infos key and v = eval_operand ctx infos value in
            let key_origin = Option.value (find_operand_origin key) ~default:origin in
            (k, v, key_origin))
          entries
      in
      let map_ev =
        Sequences.eval_map ctx.theory ~source:ctx.source ~origin result_type
          (List.map (fun (k, v, o) -> (k.term, v.term, o)) evaluated_entries)
      in
      {
        term = map_ev.term;
        assumptions =
          List.concat_map (fun (k, v, _) -> k.assumptions @ v.assumptions) evaluated_entries
          @ map_ev.assumptions;
        checks =
          List.concat_map (fun (k, v, _) -> k.checks @ v.checks) evaluated_entries @ map_ev.checks;
      }
  | Specification Final_result -> (
      match ctx.final_result with
      | Some final -> { term = final; assumptions = []; checks = [] }
      | None ->
          Env.raise_bug "`%s` reads `final(result)` outside a lending `ensures`"
            (Resolve.Names.show_key ctx.source.key))
  | Specification (Method_cost { metric; method_ }) ->
      let callee =
        Callee.resolve env ctx.substitution method_ ~lends:None ~uses:Types.no_capabilities
      in
      {
        term = Method_costs.compute_method_cost ctx.theory metric callee;
        assumptions = [];
        checks = [];
      }

and eval_quantifier (ctx : context) infos (quantifier : Language.Quantifier.t)
    (range : Mir.quantifier_range) ~parameter ~(matches : Mir.block) ~(body : Mir.block) : evaluated
    =
  let env = Theory.env ctx.theory in
  let range_assumes, range_checks, ty, make_domain =
    match range with
    | Over_type ty ->
        let ty = Encoding.substitute_type env ctx.substitution ty in
        ([], [], ty, fun term -> Theory.make_validity ctx.theory ty term)
    | Over_range { start; stop; inclusive } ->
        let start_ty =
          Encoding.substitute_type env ctx.substitution (Mir.extract_operand_type start)
        in
        let s = eval_operand ctx infos start and e = eval_operand ctx infos stop in
        ( s.assumptions @ e.assumptions,
          s.checks @ e.checks,
          start_ty,
          fun term -> Encoding.make_in_values start_ty term ~low:s.term ~high:e.term ~inclusive )
  in
  let binder = Symbols.fresh_name (Theory.symbols ctx.theory) "quant" in
  let sort = Encoding.sort_of ty in
  let binder_term = Logic.Symbol binder in
  let domain = make_domain binder_term in
  let key = Locals.make_key infos parameter in
  let inner_ctx =
    {
      ctx with
      locals = Locals.add key binder_term ctx.locals;
      types = Locals.add key ty ctx.types;
      binders = (binder, sort, domain) :: ctx.binders;
    }
  in
  let after_match, match_eval = eval_block inner_ctx infos matches in
  let _, body_eval = eval_block after_match infos body in
  let match_guard = Logic.conjunction (range_assumes @ (domain :: match_eval.assumptions)) in
  let body_guard =
    Logic.conjunction
      (range_assumes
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
  { term; assumptions = range_assumes @ lifted_assumes; checks = range_checks @ wrapped_checks }

and eval_choice (ctx : context) infos (choice : Mir.choice) : context * evaluated =
  match choice with
  | Conditional { condition; then_; else_ } ->
      let after_cond, cond = eval_block ctx infos condition in
      let after_then, then_eval = eval_block after_cond infos then_ in
      let after_else, else_eval = eval_block after_cond infos else_ in
      let then_guard = Logic.conjunction (cond.assumptions @ [ cond.term ]) in
      let else_guard = Logic.conjunction (cond.assumptions @ [ Logic.not_ cond.term ]) in
      ( merge_contexts ~condition:cond.term after_then after_else,
        {
          term = Logic.ite cond.term then_eval.term else_eval.term;
          assumptions =
            cond.assumptions
            @ List.map (fun a -> Logic.( ==> ) cond.term a) then_eval.assumptions
            @ List.map (fun a -> Logic.( ==> ) (Logic.not_ cond.term) a) else_eval.assumptions;
          checks =
            cond.checks
            @ List.map (close_check_under_condition then_guard) then_eval.checks
            @ List.map (close_check_under_condition else_guard) else_eval.checks;
        } )
  | Connective { connective; left; right } ->
      let after_left, left_eval = eval_block ctx infos left in
      let reads_right =
        match connective with And | Implies -> left_eval.term | Or -> Logic.not_ left_eval.term
      in
      let after_right, right_eval = eval_block after_left infos right in
      let right_guard = Logic.conjunction (left_eval.assumptions @ [ reads_right ]) in
      let term =
        match connective with
        | And -> Logic.( &&& ) left_eval.term right_eval.term
        | Or -> Logic.( ||| ) left_eval.term right_eval.term
        | Implies -> Logic.( ==> ) left_eval.term right_eval.term
      in
      ( merge_contexts ~condition:reads_right after_right after_left,
        {
          term;
          assumptions =
            left_eval.assumptions
            @ List.map (fun a -> Logic.( ==> ) reads_right a) right_eval.assumptions;
          checks =
            left_eval.checks @ List.map (close_check_under_condition right_guard) right_eval.checks;
        } )
  | Cases cases ->
      let rec eval_cases current acc_guard = function
        | [] -> Env.raise_bug "a `match` with no case in a specification"
        | [ (case : Mir.case) ] ->
            let after_test, test_eval = eval_block current infos case.tests in
            let after_val, val_eval = eval_block after_test infos case.value in
            let val_guard =
              Logic.conjunction ((acc_guard :: test_eval.assumptions) @ [ test_eval.term ])
            in
            ( after_val,
              {
                term = val_eval.term;
                assumptions = test_eval.assumptions @ val_eval.assumptions;
                checks =
                  List.map (close_check_under_condition acc_guard) test_eval.checks
                  @ List.map (close_check_under_condition val_guard) val_eval.checks;
              } )
        | (case : Mir.case) :: rest ->
            let after_test, test_eval = eval_block current infos case.tests in
            let after_guard, guard_eval =
              match case.guard with
              | None -> (after_test, None)
              | Some guard ->
                  let next_ctx, ev = eval_block after_test infos guard in
                  (next_ctx, Some ev)
            in
            let is_taken =
              match guard_eval with
              | None -> test_eval.term
              | Some g -> Logic.( &&& ) test_eval.term g.term
            in
            let after_val, val_eval = eval_block after_guard infos case.value in
            let next_guard = Logic.( &&& ) acc_guard (Logic.not_ is_taken) in
            let rest_start =
              match guard_eval with
              | None -> after_test
              | Some _ -> merge_contexts ~condition:test_eval.term after_guard after_test
            in
            let after_rest, rest_eval = eval_cases rest_start next_guard rest in
            let taken_guard = Logic.( &&& ) acc_guard is_taken in
            let guard_checks =
              match guard_eval with
              | None -> []
              | Some g ->
                  List.map
                    (close_check_under_condition Logic.(acc_guard &&& test_eval.term))
                    g.checks
            in
            let guard_assumes =
              match guard_eval with
              | None -> []
              | Some g -> List.map (fun a -> Logic.( ==> ) test_eval.term a) g.assumptions
            in
            ( merge_contexts ~condition:is_taken after_val after_rest,
              {
                term = Logic.ite is_taken val_eval.term rest_eval.term;
                assumptions =
                  test_eval.assumptions @ guard_assumes
                  @ List.map (fun a -> Logic.( ==> ) is_taken a) val_eval.assumptions
                  @ List.map (fun a -> Logic.( ==> ) (Logic.not_ is_taken) a) rest_eval.assumptions;
                checks =
                  List.map (close_check_under_condition acc_guard) test_eval.checks
                  @ guard_checks
                  @ List.map (close_check_under_condition taken_guard) val_eval.checks
                  @ rest_eval.checks;
              } )
      in
      eval_cases ctx (Logic.Boolean true) cases

and eval_block ?expected_sort (ctx : context) infos (block : Mir.block) : context * evaluated =
  let env = Theory.env ctx.theory in
  let close_under prior_assumes new_checks =
    match (prior_assumes, new_checks) with
    | [], _ | _, [] -> new_checks
    | _, _ -> List.map (close_check_under_condition (Logic.conjunction prior_assumes)) new_checks
  in
  let unreachable = ref false in
  let hit_todo = ref false in
  let returned = ref None in
  let ctx, assumptions, checks =
    List.fold_left
      (fun (ctx, assumes, checks) (statement : Mir.statement) ->
        if !unreachable then (ctx, assumes, checks)
        else
          match statement.kind with
          | Basic (Assign { target = { root = Local local; projections = [] }; value }) ->
              let ty = Encoding.substitute_type env ctx.substitution infos.(local).type_ in
              let ev = eval_rvalue ctx infos value ~origin:statement.origin ~result_type:ty in
              let key = Locals.make_key infos local in
              let ctx =
                {
                  ctx with
                  locals = Locals.add key ev.term ctx.locals;
                  types = Locals.add key ty ctx.types;
                }
              in
              (ctx, assumes @ ev.assumptions, checks @ close_under assumes ev.checks)
          | Basic (Assign _) ->
              Env.raise_unsupported Whole_definition Nonreturning_specification_call
          | Basic (Call { destination; call }) ->
              let result_type =
                match destination with
                | Some target -> Encoding.compute_place_type env ctx.substitution infos target
                | None -> Types.unit
              in
              let ev = eval_call ctx infos call ~result_type in
              let ctx =
                match destination with
                | Some { root = Local local; projections = [] } ->
                    let key = Locals.make_key infos local in
                    {
                      ctx with
                      locals = Locals.add key ev.term ctx.locals;
                      types = Locals.add key result_type ctx.types;
                    }
                | _ -> ctx
              in
              (ctx, assumes @ ev.assumptions, checks @ close_under assumes ev.checks)
          | Basic (Lend { part; call }) ->
              let part_type = Encoding.substitute_type env ctx.substitution infos.(part).type_ in
              let ev = eval_call ctx infos call ~result_type:part_type in
              let key = Locals.make_key infos part in
              let ctx =
                {
                  ctx with
                  locals = Locals.add key ev.term ctx.locals;
                  types = Locals.add key part_type ctx.types;
                }
              in
              (ctx, assumes @ ev.assumptions, checks @ close_under assumes ev.checks)
          | Choose { target = { root = Local local; projections = [] }; choice } ->
              let ty = Encoding.substitute_type env ctx.substitution infos.(local).type_ in
              let ctx, ev = eval_choice ctx infos choice in
              let key = Locals.make_key infos local in
              let ctx =
                {
                  ctx with
                  locals = Locals.add key ev.term ctx.locals;
                  types = Locals.add key ty ctx.types;
                }
              in
              (ctx, assumes @ ev.assumptions, checks @ close_under assumes ev.checks)
          | Choose _ -> Env.raise_unsupported Whole_definition Nonreturning_specification_call
          | Basic
              ( Live _ | Dead _ | Loan_start _ | Loan_end _ | Echo _ | Assert _ | Ghost_assert _
              | Proof _ | Evaluated_assert _ ) ->
              (ctx, assumes, checks)
          | Jump (Unreachable | Written_unreachable) ->
              unreachable := true;
              (ctx, Logic.Boolean false :: assumes, checks)
          | Jump Todo ->
              Theory.add_hole ctx.theory (ctx.source.key, Obligation.Node statement.origin);
              unreachable := true;
              hit_todo := true;
              (ctx, assumes, checks)
          | For
              {
                loop = { quantified = Some { quantifier; decides }; _ };
                iteration = Range { start; stop; inclusive };
                part;
                elements;
                bindings;
                body;
              } ->
              let start_ev = eval_operand ctx infos start in
              let stop_ev =
                match elements with
                | Some { count; _ } -> snd (eval_block ctx infos count)
                | None -> eval_operand ctx infos stop
              in
              let part_ty = Encoding.substitute_type env ctx.substitution infos.(part).type_ in
              let binder = Symbols.fresh_name (Theory.symbols ctx.theory) "spec_q" in
              let sort = Encoding.sort_of part_ty in
              let binder_term = Logic.Symbol binder in
              let domain =
                Encoding.make_in_values part_ty binder_term ~low:start_ev.term ~high:stop_ev.term
                  ~inclusive
              in
              let part_key = Locals.make_key infos part in
              let inner_ctx =
                {
                  ctx with
                  locals = Locals.add part_key binder_term ctx.locals;
                  types = Locals.add part_key part_ty ctx.types;
                  binders = (binder, sort, domain) :: ctx.binders;
                }
              in
              let after_bind, bind_assumes, bind_checks =
                eval_statements_only inner_ctx infos bindings.statements
              in
              let after_body, body_assumes, body_checks =
                eval_statements_only after_bind infos body.statements
              in
              let decides_key = Locals.make_key infos decides in
              let holds =
                match Locals.find_opt decides_key after_body.locals with
                | Some term -> term
                | None -> Logic.Boolean (quantifier = Forall)
              in
              let lifted_assumes =
                lift_quantified_assumptions binder sort domain (Logic.Boolean true) bind_assumes
                  body_assumes
              in
              let formula =
                match quantifier with
                | Forall -> Logic.forall ([ (binder, sort) ], Logic.( ==> ) domain holds)
                | Exists -> Logic.Exists ([ (binder, sort) ], Logic.( &&& ) domain holds)
              in
              Theory.note_written_quantifier ctx.theory formula;
              let ctx =
                {
                  ctx with
                  locals = Locals.add decides_key formula ctx.locals;
                  types = Locals.add decides_key Types.bool ctx.types;
                }
              in
              let bind_check_guard =
                Logic.conjunction (start_ev.assumptions @ stop_ev.assumptions @ [ domain ])
              in
              let body_check_guard =
                Logic.conjunction
                  (start_ev.assumptions @ stop_ev.assumptions @ (domain :: bind_assumes))
              in
              let wrapped_checks =
                List.map (close_check_under_binder binder sort bind_check_guard) bind_checks
                @ List.map (close_check_under_binder binder sort body_check_guard) body_checks
              in
              ( ctx,
                assumes @ start_ev.assumptions @ stop_ev.assumptions @ lifted_assumes,
                checks @ close_under assumes (start_ev.checks @ stop_ev.checks @ wrapped_checks) )
          | Jump (Return op_opt) ->
              let ev =
                match op_opt with
                | Some op -> eval_operand ctx infos op
                | None ->
                    { term = Logic.Apply (Logic.Symbol.Unit, []); assumptions = []; checks = [] }
              in
              returned := Some ev;
              (ctx, assumes @ ev.assumptions, checks @ close_under assumes ev.checks)
          | Assert_by_bit_vector _ | While _ | For _ | Fork _ | Provide _ | Resume _ | Yield _
          | Jump (Break | Continue | Cancel _) ->
              Env.raise_unsupported Whole_definition Nonreturning_specification_call)
      (ctx, [], []) block.statements
  in
  match (block.value, !returned) with
  | Some value, _ ->
      let ev = eval_operand ctx infos value in
      ( ctx,
        { term = ev.term; assumptions = assumptions @ ev.assumptions; checks = checks @ ev.checks }
      )
  | None, Some ev -> (ctx, { term = ev.term; assumptions; checks })
  | None, None when !hit_todo ->
      let term =
        match expected_sort with
        | Some Logic.Bool -> Logic.Boolean true
        | _ ->
            let sort = Option.value expected_sort ~default:Logic.Int in
            Logic.Symbol (Symbols.fresh (Theory.symbols ctx.theory) "spec_todo" sort)
      in
      (ctx, { term; assumptions; checks })
  | None, None when !unreachable ->
      let sort = Option.value expected_sort ~default:Logic.Int in
      let fresh = Logic.Symbol (Symbols.fresh (Theory.symbols ctx.theory) "spec_unreach" sort) in
      (ctx, { term = fresh; assumptions = Logic.Boolean false :: assumptions; checks })
  | None, None -> Env.raise_unsupported Whole_definition Nonreturning_specification_call

and eval_statements_only (ctx : context) infos (statements : Mir.statement list) :
    context * Logic.term list * Vc.check list =
  let env = Theory.env ctx.theory in
  let close_under prior_assumes new_checks =
    match (prior_assumes, new_checks) with
    | [], _ | _, [] -> new_checks
    | _, _ -> List.map (close_check_under_condition (Logic.conjunction prior_assumes)) new_checks
  in
  List.fold_left
    (fun (ctx, assumes, checks) (statement : Mir.statement) ->
      match statement.kind with
      | Basic (Assign { target = { root = Local local; projections = [] }; value }) ->
          let ty = Encoding.substitute_type env ctx.substitution infos.(local).type_ in
          let ev = eval_rvalue ctx infos value ~origin:statement.origin ~result_type:ty in
          let key = Locals.make_key infos local in
          let ctx =
            {
              ctx with
              locals = Locals.add key ev.term ctx.locals;
              types = Locals.add key ty ctx.types;
            }
          in
          (ctx, assumes @ ev.assumptions, checks @ close_under assumes ev.checks)
      | Basic (Call { destination; call }) ->
          let result_type =
            match destination with
            | Some target -> Encoding.compute_place_type env ctx.substitution infos target
            | None -> Types.unit
          in
          let ev = eval_call ctx infos call ~result_type in
          let ctx =
            match destination with
            | Some { root = Local local; projections = [] } ->
                let key = Locals.make_key infos local in
                {
                  ctx with
                  locals = Locals.add key ev.term ctx.locals;
                  types = Locals.add key result_type ctx.types;
                }
            | _ -> ctx
          in
          (ctx, assumes @ ev.assumptions, checks @ close_under assumes ev.checks)
      | Basic (Lend { part; call }) ->
          let part_type = Encoding.substitute_type env ctx.substitution infos.(part).type_ in
          let ev = eval_call ctx infos call ~result_type:part_type in
          let key = Locals.make_key infos part in
          let ctx =
            {
              ctx with
              locals = Locals.add key ev.term ctx.locals;
              types = Locals.add key part_type ctx.types;
            }
          in
          (ctx, assumes @ ev.assumptions, checks @ close_under assumes ev.checks)
      | Choose { target = { root = Local local; projections = [] }; choice } ->
          let ty = Encoding.substitute_type env ctx.substitution infos.(local).type_ in
          let ctx, ev = eval_choice ctx infos choice in
          let key = Locals.make_key infos local in
          let ctx =
            {
              ctx with
              locals = Locals.add key ev.term ctx.locals;
              types = Locals.add key ty ctx.types;
            }
          in
          (ctx, assumes @ ev.assumptions, checks @ close_under assumes ev.checks)
      | Basic
          ( Live _ | Dead _ | Loan_start _ | Loan_end _ | Echo _ | Assert _ | Ghost_assert _
          | Proof _ | Evaluated_assert _ ) ->
          (ctx, assumes, checks)
      | _ -> Env.raise_unsupported Whole_definition Nonreturning_specification_call)
    (ctx, [], []) statements

and eval (ctx : context) (formula : Mir.formula) : evaluated =
  let env = Theory.env ctx.theory in
  let expected_sort =
    Encoding.sort_of (Encoding.substitute_type env ctx.substitution formula.type_)
  in
  let inner_ctx = { ctx with locals = remove_temporaries ctx.locals; lambdas = formula.lambdas } in
  snd (eval_block ~expected_sort inner_ctx formula.locals formula.value)

and build_canonical_lambda (ctx : context) ~(lambda_body : Mir.body)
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
  let depth = List.length ctx.binders in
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
  let locals =
    List.fold_left
      (fun map (local, _, term) -> Locals.add (Locals.Core_local local) term map)
      Locals.empty captures
  in
  let locals =
    List.fold_left
      (fun map (param_local, sym, _, _) ->
        Locals.add (Locals.make_key lambda_body.locals param_local) (Logic.Symbol sym) map)
      locals param_binders
  in
  let types =
    List.fold_left
      (fun map (local, ty, _) -> Locals.add (Locals.Core_local local) ty map)
      Locals.empty captures
  in
  let types =
    List.fold_left
      (fun map (param_local, _, ty, _) ->
        Locals.add (Locals.make_key lambda_body.locals param_local) ty map)
      types param_binders
  in
  let binders =
    List.map
      (fun (_, sym, ty, sort) -> (sym, sort, Theory.make_validity ctx.theory ty (Logic.Symbol sym)))
      param_binders
  in
  let lam_ctx = { ctx with locals; types; old_locals = locals; binders = binders @ ctx.binders } in
  let _, body_ev = eval_block lam_ctx lambda_body.locals lambda_body.code in
  let param_syms = List.map (fun (_, sym, _, _) -> sym) param_binders in
  let lifted_vars = ref [] in
  let lookup_sort sym =
    match List.find_opt (fun (b_sym, _, _) -> b_sym = sym) ctx.binders with
    | Some (_, sort, _) -> Some sort
    | None -> Symbols.find_constant_sort symbols sym
  in
  Logic.iter_subterms
    (fun ~bound term ->
      match term with
      | Logic.Symbol (Logic.Symbol.Variable _ as sym)
        when (not (List.mem_assoc sym bound))
             && (not (List.mem sym param_syms))
             && not (List.mem_assoc sym !lifted_vars) -> (
          match lookup_sort sym with
          | Some sort -> lifted_vars := (sym, sort) :: !lifted_vars
          | None -> ())
      | _ -> ())
    body_ev.term;
  let captured_vars = List.rev !lifted_vars in
  let cap_renamed =
    List.mapi
      (fun idx (sym, sort) ->
        let canonical = Symbols.make_variable "lam.b" ~numbers:[ idx ] in
        ((sym, Logic.Symbol canonical), (canonical, sort)))
      captured_vars
  in
  let cap_count = List.length captured_vars in
  let param_renamed =
    List.mapi
      (fun idx (_, sym, _, sort) ->
        let canonical = Symbols.make_variable "lam.b" ~numbers:[ cap_count + idx ] in
        ((sym, Logic.Symbol canonical), (canonical, sort)))
      param_binders
  in
  let canonical_subst = List.map fst cap_renamed @ List.map fst param_renamed in
  let canonical_cap_vars = List.map snd cap_renamed in
  let canonical_param_vars = List.map snd param_renamed in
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
                    (List.exists (fun (v, _) -> v = sym) canonical_cap_vars
                    || List.exists (fun (v, _) -> v = sym) canonical_param_vars
                    || Option.is_some (Symbols.find_constant_sort symbols sym))
                then has_unbound := true
            | _ -> ())
          rewritten;
        if !has_unbound then None else Some rewritten)
      param_body_assumes
  in
  let canonical_arg_terms = List.map (fun (sym, _) -> Logic.Symbol sym) canonical_param_vars in
  let lam_term, def_axiom =
    match captured_vars with
    | [] ->
        let lam_sym =
          Logic.Symbol.Lambda { sorts = in_sorts @ [ out_sort ]; definition = canonical_body }
        in
        Symbols.declare symbols (Logic.Constant (lam_sym, Encoding.sort_of result_type));
        let lam_term = Logic.Symbol lam_sym in
        let applied =
          Logic.Apply (Logic.Symbol.Apply (in_sorts @ [ out_sort ]), lam_term :: canonical_arg_terms)
        in
        ( lam_term,
          Logic.forall ~trigger:[ applied ]
            ( canonical_param_vars,
              Logic.conjunction (Logic.equal applied canonical_body :: canonical_body_assumes) ) )
    | captured ->
        let cap_sorts = List.map snd captured in
        let cap_terms = List.map (fun (sym, _) -> Logic.Symbol sym) captured in
        let canonical_cap_terms = List.map (fun (sym, _) -> Logic.Symbol sym) canonical_cap_vars in
        let lam_sym =
          Logic.Symbol.Lambda
            { sorts = cap_sorts @ in_sorts @ [ out_sort ]; definition = canonical_body }
        in
        Symbols.declare symbols (Logic.Function (lam_sym, cap_sorts, Encoding.sort_of result_type));
        let lam_term = Logic.Apply (lam_sym, cap_terms) in
        let applied_canon =
          Logic.Apply
            ( Logic.Symbol.Apply (in_sorts @ [ out_sort ]),
              Logic.Apply (lam_sym, canonical_cap_terms) :: canonical_arg_terms )
        in
        ( lam_term,
          Logic.forall ~trigger:[ applied_canon ]
            ( canonical_cap_vars @ canonical_param_vars,
              Logic.conjunction (Logic.equal applied_canon canonical_body :: canonical_body_assumes)
            ) )
  in
  Theory.add_axiom ctx.theory def_axiom;
  (lam_term, closed_body_assumes)

let eval_functional_lambda ctx ~lambda_body ~captures ~result_type =
  try Some (fst (build_canonical_lambda ctx ~lambda_body ~captures ~result_type))
  with Env.Unsupported _ -> None

let eval_for_axiom theory ~source ~substitution ~self ~locals ~result ~binders
    (formula : Mir.formula) =
  let local_map =
    List.fold_left (fun map (key, _, term) -> Locals.add key term map) Locals.empty locals
  in
  let type_map =
    List.fold_left (fun map (key, ty, _) -> Locals.add key ty map) Locals.empty locals
  in
  let ctx =
    {
      theory;
      source;
      substitution;
      locals = local_map;
      types = type_map;
      old_locals = local_map;
      self = Option.map snd self;
      old_self = Option.map snd self;
      self_type = Option.map fst self;
      result;
      final_result = None;
      visited = None;
      lambdas = formula.lambdas;
      binders;
      holds_when = formula.holds_when;
    }
  in
  let saved_axiom = !in_axiom_eval in
  in_axiom_eval := true;
  let ev =
    Fun.protect ~finally:(fun () -> in_axiom_eval := saved_axiom) (fun () -> eval ctx formula)
  in
  (ev.term, ev.assumptions)

let inspect_lend_mentions (formula : Mir.formula) =
  let has_final = ref false in
  let has_result = ref false in
  let has_post_self = ref false in
  let check_place (place : Mir.place) =
    match place.root with
    | Local local -> (
        match formula.locals.(local).kind with
        | Source { local = Self; _ } -> has_post_self := true
        | _ -> ())
    | Constant _ | Literal _ -> ()
  in
  let check_operand = function
    | Mir.Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> check_place place
    | Immediate _ -> ()
  in
  Mir.iter_formula
    (fun (statement : Mir.statement) ->
      match statement.kind with
      | Basic (Assign { value = Specification Final_result; _ }) -> has_final := true
      | Basic (Assign { value = Specification Result; _ }) -> has_result := true
      | Basic (Assign { value = Operand op | Copy op | Not op | Convert { value = op; _ }; _ }) ->
          check_operand op
      | Basic (Assign { value = Compare { left; right; _ }; _ }) ->
          check_operand left;
          check_operand right
      | Basic (Assign { value = Operation { operands; _ }; _ }) -> List.iter check_operand operands
      | Basic (Assign { value = Construct { fields; _ }; _ }) ->
          List.iter (fun (_, op) -> check_operand op) fields
      | Basic (Assign { value = Is_variant { place; _ }; _ }) -> check_place place
      | Basic (Assign { value = Specification (Identical (l, r)); _ }) ->
          check_operand l;
          check_operand r
      | Basic (Assign { value = Specification (Applied { arguments; _ }); _ }) ->
          List.iter check_operand arguments
      | Basic (Call { call; _ }) ->
          List.iter (fun (arg : Mir.argument) -> check_operand arg.value) call.arguments
      | _ -> ())
    formula;
  Option.iter check_operand formula.value.value;
  (!has_final, !has_result, !has_post_self)

let holds_where_lent (formula : Mir.formula) =
  let has_final, _, _ = inspect_lend_mentions formula in
  not has_final

let holds_at_lend_end (formula : Mir.formula) =
  let has_final, has_result, has_post_self = inspect_lend_mentions formula in
  has_final || ((not has_result) && has_post_self)
