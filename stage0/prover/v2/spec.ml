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

type evaluated = Vc.evaluated = {
  term : Logic.term;
  assumptions : Logic.term list;
  checks : Vc.check list;
}

type requirement_result = { evaluated : Vc.evaluated; check : Vc.check }

let evaluating_requires : Path.t list ref = ref []

let with_evaluating_requires path run =
  let saved = !evaluating_requires in
  evaluating_requires := path :: saved;
  Fun.protect ~finally:(fun () -> evaluating_requires := saved) run

let is_evaluating_requires path = List.exists (Path.equal path) !evaluating_requires

let bind_clauses theory (clauses : Contracts.clauses) ~substitution ~entries ~exits ~result
    ?final_result ?(binders = []) () : context =
  let env = Theory.env theory in
  let self = ref None in
  let old_self = ref None in
  let self_type = ref None in
  let locals, old_locals, types =
    List.fold_left
      (fun (locals, old_locals, types) (index, (parameter : Mir.parameter)) ->
        let ty = Encoding.substitute_type env substitution parameter.type_ in
        let entry = List.assoc_opt index entries in
        let exit_val = List.assoc_opt index exits in
        match parameter.local with
        | Self ->
            self_type := Some ty;
            old_self := entry;
            self := Option.fold ~none:entry ~some:Option.some exit_val;
            (locals, old_locals, types)
        | local ->
            let key = Locals.Core_local local in
            let types = Locals.add key ty types in
            let old_locals =
              match entry with Some term -> Locals.add key term old_locals | None -> old_locals
            in
            let locals =
              match exit_val with
              | Some term -> Locals.add key term locals
              | None -> (
                  match entry with Some term -> Locals.add key term locals | None -> locals)
            in
            (locals, old_locals, types))
      (Locals.empty, Locals.empty, Locals.empty)
      (List.mapi (fun index parameter -> (index, parameter)) clauses.parameters)
  in
  {
    theory;
    source = clauses.callee;
    substitution;
    locals;
    types;
    old_locals;
    self = !self;
    old_self = !old_self;
    self_type = !self_type;
    result;
    final_result;
    visited = None;
    lambdas = [||];
    binders;
    holds_when = [];
  }

let eval (ctx : context) (formula : Mir.formula) : evaluated =
  Theory.eval_spec ctx.theory ~in_axiom:false
    {
      source = ctx.source;
      substitution = ctx.substitution;
      locals = ctx.locals;
      types = ctx.types;
      old_locals = ctx.old_locals;
      self = ctx.self;
      old_self = ctx.old_self;
      self_type = ctx.self_type;
      result = ctx.result;
      final_result = ctx.final_result;
      visited = ctx.visited;
      lambdas = ctx.lambdas;
      binders = ctx.binders;
      holds_when = ctx.holds_when;
    }
    formula

let eval_requirements theory ~location ~callee_path ~(entry_clauses : Contracts.clauses) ~entry_sub
    ~req_ctx ~filter_capability =
  let env = Theory.env theory in
  let eval_one make_obligation (req : Mir.requirement) =
    match Conditions.decide env ~substitution:entry_sub req.clause.holds_when with
    | Elsewhere (Some undecided) ->
        Theory.note_undecided_condition theory undecided;
        None
    | Elsewhere None -> None
    | Always | In_run _ ->
        let ev = eval req_ctx req.clause in
        let check =
          Vc.make_check
            ~cited:(entry_clauses.callee.key, req.clause.origin)
            ~holds_when:(Types.substitute_condition entry_sub req.clause.holds_when)
            location (make_obligation req) ev.term
        in
        Some { evaluated = ev; check }
  in
  with_evaluating_requires callee_path (fun () ->
      let reqs =
        List.filter_map
          (eval_one (fun req ->
               Catalog.Prover.Precondition_may_fail
                 {
                   clause = Env.quote entry_clauses.callee req.clause.origin;
                   call = { at = location; callee = Some callee_path };
                 }))
          entry_clauses.requires
      in
      let cond_uses =
        List.concat_map
          (fun (conditional : Mir.conditional_use) ->
            let capabilities =
              Types.list_capabilities
                (Types.substitute_capabilities entry_sub
                   (Types.make_capability_set [ conditional.capability ]))
              |> List.filter filter_capability
            in
            match capabilities with
            | [] -> []
            | capability :: _ ->
                List.filter_map
                  (eval_one (fun req ->
                       Catalog.Prover.Precondition_may_use
                         {
                           capability = Types.find_base capability;
                           clause = Env.quote entry_clauses.callee req.clause.origin;
                           call = { at = location; callee = Some callee_path };
                         }))
                  conditional.unless)
          entry_clauses.conditional_uses
      in
      (reqs, cond_uses))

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
