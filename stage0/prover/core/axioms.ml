type contract_entry = {
  definition : Callee.definition;
  contract : Contracts.contract;
  function_symbol : Logic.symbol;
  can_call_symbol : Logic.symbol;
}

type constant_entry = { path : Path.t; substitution : Types.substitution; try_inline : bool }

module Law_request_table = Hashtbl.Make (Structural_key.Make (struct
  type t = Types.trait_reference * Types.ty * Logic.term option
end))

module Power_table = Hashtbl.Make (Structural_key.Make (struct
  type t = Logic.term * Logic.term
end))

module Potential_table = Hashtbl.Make (Structural_key.Make (struct
  type t = Types.ty * Logic.term
end))

module Callback_cost_table = Hashtbl.Make (Structural_key.Make (struct
  type t = Language.Metric.t * Logic.sort * Logic.term
end))

type t = {
  runner : Spec.runner;
  lambda_costs : Charges.lambda_costs;
  contracts : contract_entry Tables.Symbol_table.t;
  constants : constant_entry Tables.Symbol_table.t;
  withheld : Path.t Tables.Symbol_table.t;
  unbounded_method_costs : (Path.t * Types.ty) Tables.Symbol_table.t;
  symbol_cache : (Logic.term list * Logic.term list) Tables.Symbol_table.t;
  potential_cache : Logic.term list Potential_table.t;
  callback_cost_cache : Logic.term list Callback_cost_table.t;
  law_cache : (Logic.term * Logic.symbol list) list Law_request_table.t;
  sequence_elements : unit Tables.Type_table.t;
  quantifier_facts : Logic.term list Tables.Term_table.t;
  mutable law_bounds : (Types.trait_reference * Types.ty) list;
  mutable law_requests : (Types.trait_reference * Types.ty * Logic.term option) list;
  mutable holes : (Resolve.Names.key * Obligation.location) list;
  mutable undecided : Types.condition list;
  mutable evaluated_constants : Path.t list;
}

let add_unique items item = if List.mem item items then items else item :: items

let rec register_note cache (note : Vc.note) =
  match note with
  | Hole (key, location) -> cache.holes <- add_unique cache.holes (key, location)
  | Undecided condition -> cache.undecided <- add_unique cache.undecided condition
  | Withheld (symbol, path) -> Tables.Symbol_table.replace cache.withheld symbol path
  | Register_contract { definition; contract; function_symbol; can_call_symbol } ->
      let entry = { definition; contract; function_symbol; can_call_symbol } in
      if not (Tables.Symbol_table.mem cache.contracts can_call_symbol) then
        Tables.Symbol_table.add cache.contracts can_call_symbol entry;
      if not (Tables.Symbol_table.mem cache.contracts function_symbol) then
        Tables.Symbol_table.add cache.contracts function_symbol entry
  | Register_laws { trait; for_type } -> add_law_bound cache ~trait ~for_type
  | Register_constant { symbol; path; substitution; try_inline } ->
      (match symbol with
      | Logic.Symbol.Evaluated (Constant_value eval_path) ->
          cache.evaluated_constants <- add_unique cache.evaluated_constants eval_path
      | _ -> ());
      if not (Tables.Symbol_table.mem cache.constants symbol) then
        Tables.Symbol_table.add cache.constants symbol { path; substitution; try_inline }
  | Register_sequence_elements element ->
      let element = Types.erase_views element in
      if not (Tables.Type_table.mem cache.sequence_elements element) then begin
        Tables.Type_table.add cache.sequence_elements element ();
        Tables.Symbol_table.remove cache.symbol_cache (Encoding.make_sequence_at_symbol element);
        Tables.Symbol_table.remove cache.symbol_cache (Encoding.make_sequence_length_symbol element)
      end
  | Quantifier_facts (term, facts) -> Tables.Term_table.replace cache.quantifier_facts term facts

and add_law_bound cache ~trait ~for_type =
  let for_type = Types.erase_views for_type in
  if not (List.mem (trait, for_type) cache.law_bounds) then begin
    cache.law_bounds <- (trait, for_type) :: cache.law_bounds;
    let requests =
      Contract_theory.list_bound_law_requests cache.runner.env
        ~induction_bound:cache.runner.induction_bound ~trait ~for_type
    in
    List.iter
      (fun (req_trait, req_type, below, record_holes) ->
        if record_holes then
          List.iter
            (fun hole -> cache.holes <- add_unique cache.holes hole)
            (Contract_theory.list_law_holes_for_bound cache.runner.env ~trait:req_trait
               ~for_type:req_type);
        let key = (req_trait, req_type, below) in
        if not (List.mem key cache.law_requests) then
          cache.law_requests <- key :: cache.law_requests)
      requests
  end

let create (runner : Spec.runner) ~lambda_costs =
  let cache =
    {
      runner;
      lambda_costs;
      contracts = Tables.Symbol_table.create 16;
      constants = Tables.Symbol_table.create 16;
      withheld = Tables.Symbol_table.create 4;
      unbounded_method_costs = Tables.Symbol_table.create 8;
      symbol_cache = Tables.Symbol_table.create 64;
      potential_cache = Potential_table.create 16;
      callback_cost_cache = Callback_cost_table.create 8;
      law_cache = Law_request_table.create 16;
      sequence_elements = Tables.Type_table.create 8;
      quantifier_facts = Tables.Term_table.create 8;
      law_bounds = [];
      law_requests = [];
      holes = [];
      undecided = [];
      evaluated_constants = [];
    }
  in
  List.iter
    (fun (trait, for_type) -> add_law_bound cache ~trait ~for_type)
    (Contract_theory.list_assumed_bounds runner.env);
  cache

let make_formula_evaluator cache ?(limiting = []) : Validity_theory.formula_evaluator =
 fun ~source ~substitution ~self ~locals ~result ~binders formula ->
  let term, assumes, notes =
    Spec.eval_formula cache.runner ~in_axiom:true ~limiting ~source ~substitution ~self ~locals
      ~result ~binders formula
  in
  List.iter (register_note cache) notes;
  (term, assumes)

let sequence_axioms cache elem =
  Sequence_theory.axioms_for_sequence cache.runner.env
    ~include_ranges:(Tables.Type_table.mem cache.sequence_elements (Types.erase_views elem))
    elem

let normalize_match_symbol (symbol : Logic.symbol) : Logic.symbol option =
  match symbol with
  | Logic.Symbol.Function { callee; type_arguments }
  | Limited { callee; type_arguments }
  | Can_call { callee; type_arguments } ->
      Some (Logic.Symbol.Function { callee; type_arguments })
  | Constant _ | Evaluated _ | Equal _ | Model _ | Capacity _ | Sequence_range _ | Potential _
  | Potential_measure _ | Method_cost _ | Callback_cost _ ->
      Some symbol
  | _ -> None

let collect_match_symbols term =
  let symbols = ref [] in
  Logic.iter_subterms
    (fun ~bound subterm ->
      let add_sym sym =
        if not (List.exists (fun (bound_sym, _) -> bound_sym = sym) bound) then
          match normalize_match_symbol sym with
          | Some norm -> symbols := add_unique !symbols norm
          | None -> ()
      in
      match subterm with
      | Logic.Symbol sym | Apply (sym, _) | Is (sym, _) -> add_sym sym
      | Integer _ | Boolean _ | Bits _ | Operation _ | Forall _ | Exists _ -> ())
    term;
  !symbols

let compute_law_axioms cache (trait, for_type, below) =
  match Law_request_table.find_opt cache.law_cache (trait, for_type, below) with
  | Some entries -> entries
  | None ->
      Law_request_table.replace cache.law_cache (trait, for_type, below) [];
      let env = cache.runner.env in
      let active_limiting = ref [] in
      let eval_formula ~source ~substitution ~self ~locals ~result ~binders formula =
        make_formula_evaluator cache ~limiting:!active_limiting ~source ~substitution ~self ~locals
          ~result ~binders formula
      in
      let with_limiting symbols action =
        let previous = !active_limiting in
        active_limiting := symbols;
        Fun.protect ~finally:(fun () -> active_limiting := previous) action
      in
      let axioms =
        Contract_theory.axioms_for_trait_laws env ~eval_formula ~with_limiting ?below ~trait
          ~for_type ()
      in
      let entries = List.map (fun axiom -> (axiom, collect_match_symbols axiom)) axioms in
      Law_request_table.replace cache.law_cache (trait, for_type, below) entries;
      entries

let is_sequence_symbol (callee : Path.t) =
  Path.equal callee (Well_known.make_method_path Sequence_length)
  || Path.equal callee (Well_known.make_method_path Index_at)

let compute_symbol_axioms cache (symbol : Logic.symbol) : Logic.term list * Logic.term list =
  match Tables.Symbol_table.find_opt cache.symbol_cache symbol with
  | Some cached -> cached
  | None ->
      Tables.Symbol_table.replace cache.symbol_cache symbol ([], []);
      let env = cache.runner.env in
      let symbols = cache.runner.symbols in
      let eval_formula = make_formula_evaluator cache ~limiting:[] in
      let axioms, extra_scan =
        match symbol with
        | Logic.Symbol.Named_term inner -> ([ Logic.equal (Logic.Symbol symbol) inner ], [])
        | Logic.Symbol.Valid ty -> (Validity_theory.axioms_for_valid env ~eval_formula ty, [])
        | Field { type_; variant = None; field }
          when Tables.Type_table.mem cache.sequence_elements (Types.erase_views type_)
               && not (Contracts.has_invariants env type_) -> (
            let elem = Types.erase_views type_ in
            match Encoding.find_field_type env elem None field with
            | Some field_ty -> (
                let seq_var = Symbols.make_variable "seq.value" in
                let idx_var = Symbols.make_variable "seq.index" in
                let seq_sort = Encoding.sort_of (Encoding.make_sequence_type elem) in
                let at_term =
                  Logic.Apply
                    ( Encoding.make_sequence_at_symbol elem,
                      [ Logic.Symbol seq_var; Logic.Symbol idx_var ] )
                in
                let proj = Encoding.select_field env elem None field at_term in
                match Encoding.make_in_range field_ty proj with
                | Logic.Boolean true -> ([], [])
                | range ->
                    ( [
                        Logic.forall ~trigger:[ proj ]
                          ([ (seq_var, seq_sort); (idx_var, Logic.Int) ], range);
                      ],
                      [] ))
            | None -> ([], []))
        | Rank ty ->
            let _deps, rank_axioms =
              Arithmetic_theory.axioms_for_rank env ~declare:(Symbols.declare symbols) ty
            in
            (rank_axioms, [])
        | Sequence_range elem -> (sequence_axioms cache elem, [])
        | Function { callee; type_arguments = [ Types.Type elem ] } when is_sequence_symbol callee
          ->
            (sequence_axioms cache elem, [])
        | Model ty | Capacity ty ->
            let elem_opt, model_axioms = Sequence_theory.axioms_for_model env ty in
            let seq_axioms = Option.fold ~none:[] ~some:(sequence_axioms cache) elem_opt in
            (model_axioms @ seq_axioms, [])
        | Constant _ | Evaluated (Constant_value _) -> (
            let entry =
              match Tables.Symbol_table.find_opt cache.constants symbol with
              | Some registered -> Some registered
              | None -> (
                  match symbol with
                  | Evaluated (Constant_value path) ->
                      Some { path; substitution = Types.no_substitution; try_inline = false }
                  | _ -> None)
            in
            match entry with
            | Some { path; substitution; try_inline } ->
                let const_axioms, const_notes =
                  Arithmetic_theory.axioms_for_constant env symbols
                    ~eval_initializer:(Body_eval.eval_initializer cache.runner)
                    ~path ~substitution ~try_inline symbol
                in
                List.iter (register_note cache) const_notes;
                (const_axioms, [])
            | None -> ([], []))
        | Can_call _ | Function _ ->
            let array_model_axioms =
              match symbol with
              | Logic.Symbol.Function
                  {
                    callee = Method { owner = Impl _; name = "model"; _ };
                    type_arguments = Types.Type ty :: _;
                  } -> (
                  match Sequence_theory.axioms_for_array_model_symbol symbol ty with
                  | Some (elem, axiom) -> axiom :: sequence_axioms cache elem
                  | None -> [])
              | _ -> []
            in
            let contract_axioms, extra_scan =
              match Tables.Symbol_table.find_opt cache.contracts symbol with
              | Some { definition; contract; function_symbol; can_call_symbol } -> (
                  match Tables.Symbol_table.find_opt cache.symbol_cache function_symbol with
                  | Some cached when symbol <> function_symbol -> cached
                  | _ ->
                      let find_induction_premise =
                        match cache.runner.find_induction_premise with
                        | Some finder -> finder
                        | None ->
                            fun ~callee:_ _ ~substitution:_ ~inputs:_ -> Some (Logic.Boolean true)
                      in
                      let result =
                        Contract_theory.axioms_for_contract env symbols
                          ~eval_formula:(make_formula_evaluator cache ~limiting:[ function_symbol ])
                          ~induction_bound:cache.runner.induction_bound ~find_induction_premise
                          ~note_undecided:(fun condition ->
                            cache.undecided <- add_unique cache.undecided condition)
                          definition contract function_symbol can_call_symbol
                      in
                      Tables.Symbol_table.replace cache.symbol_cache function_symbol result;
                      result)
              | None -> ([], [])
            in
            (array_model_axioms @ contract_axioms, extra_scan)
        | Limited { callee; type_arguments } -> (
            match Symbols.find_argument_sorts symbols symbol with
            | Some arg_sorts ->
                let full_symbol = Logic.Symbol.Function { callee; type_arguments } in
                ( [
                    Contract_theory.axioms_for_limited_link ~fn_symbol:full_symbol
                      ~limited_symbol:symbol arg_sorts;
                  ],
                  [] )
            | None -> ([], []))
        | Potential_measure elem -> (Potentials.axioms_for_potential_measure env symbols elem, [])
        | Method_cost { metric; method_; trait_arguments; self_type } ->
            let cost_axioms, cost_notes, is_unbounded =
              Method_costs.axioms_for_method_cost env symbols ~eval_formula
                ~eval_body_cost:(Body_eval.eval_body_cost cache.runner)
                metric method_ ~trait_arguments self_type
            in
            List.iter (register_note cache) cost_notes;
            if is_unbounded then
              Tables.Symbol_table.replace cache.unbounded_method_costs symbol (method_, self_type);
            (cost_axioms, [])
        | sym when sym = Costs.credit_symbol ->
            (Arithmetic_theory.axioms_for_potential_credit symbols sym, [])
        | _ -> ([], [])
      in
      Tables.Symbol_table.replace cache.symbol_cache symbol (axioms, extra_scan);
      (axioms, extra_scan)

let compute_potential_axioms cache declared arg =
  match Potential_table.find_opt cache.potential_cache (declared, arg) with
  | Some axioms -> axioms
  | None ->
      Potential_table.replace cache.potential_cache (declared, arg) [];
      let axioms =
        Potentials.axioms_for_potential cache.runner.env cache.runner.symbols
          ~eval_formula:(make_formula_evaluator cache ~limiting:[])
          declared arg
      in
      Potential_table.replace cache.potential_cache (declared, arg) axioms;
      axioms

let compute_callback_cost_axioms cache metric sort arg =
  match Callback_cost_table.find_opt cache.callback_cost_cache (metric, sort, arg) with
  | Some axioms -> axioms
  | None ->
      Callback_cost_table.replace cache.callback_cost_cache (metric, sort, arg) [];
      let axioms =
        Method_costs.axioms_for_callback_cost cache.runner.env
          ~find_lambda_cost:(Charges.find_lambda_cost cache.lambda_costs)
          metric sort arg
      in
      Callback_cost_table.replace cache.callback_cost_cache (metric, sort, arg) axioms;
      axioms

let close cache ~facts ~goal =
  let seen_symbols = Tables.Symbol_table.create 64 in
  let seen_match_symbols = Tables.Symbol_table.create 32 in
  let seen_potentials = Potential_table.create 8 in
  let seen_callback_costs = Callback_cost_table.create 8 in
  let seen_powers = Power_table.create 8 in
  let seen_logs = Tables.Term_table.create 8 in
  let seen_axioms = Tables.Term_table.create 64 in
  let emitted = ref [] in
  let queue = Queue.create () in
  let emit ~scan axiom =
    match axiom with
    | Logic.Boolean true -> ()
    | axiom when not (Tables.Term_table.mem seen_axioms axiom) ->
        Tables.Term_table.add seen_axioms axiom ();
        emitted := axiom :: !emitted;
        if scan then Queue.push axiom queue
    | _ -> ()
  in
  let rec add_power base exponent ~with_step =
    match Power_table.find_opt seen_powers (base, exponent) with
    | Some true -> ()
    | Some false when not with_step -> ()
    | existing -> (
        if existing = None then
          Power_table.iter
            (fun (other_base, other_exp) _ ->
              if other_base = base then
                emit ~scan:false (Arithmetic_theory.make_power_order base exponent other_exp))
            seen_powers;
        Power_table.replace seen_powers (base, exponent) with_step;
        let basic, (step_axiom, previous) = Arithmetic_theory.make_power_facts base exponent in
        if existing = None then List.iter (emit ~scan:false) basic;
        if with_step then begin
          emit ~scan:false step_axiom;
          add_power base previous ~with_step:false
        end;
        match (base, exponent) with
        | Logic.Integer base_value, Logic.Integer exp_value
          when Z.sign exp_value >= 0 && Z.leq exp_value (Z.of_int 256) ->
            emit ~scan:false
              (Logic.equal
                 (Logic.Apply (Logic.Symbol.Integer_power, [ base; exponent ]))
                 (Logic.Integer (Z.pow base_value (Z.to_int exp_value))))
        | _ -> ())
  in
  let rec add_log arg ~halving =
    match Tables.Term_table.find_opt seen_logs arg with
    | Some true -> ()
    | Some false when not halving -> ()
    | existing -> (
        if existing = None then
          Tables.Term_table.iter
            (fun other _ -> emit ~scan:false (Arithmetic_theory.make_log_order arg other))
            seen_logs;
        Tables.Term_table.replace seen_logs arg halving;
        let log_axioms, half = Arithmetic_theory.make_log_facts arg ~halving in
        List.iter (emit ~scan:false) log_axioms;
        Option.iter (fun half -> add_log half ~halving:false) half;
        match arg with
        | Logic.Integer limit ->
            emit ~scan:false
              (Logic.equal
                 (Logic.Apply (Logic.Symbol.Integer_log, [ arg ]))
                 (Logic.int (if Z.sign limit <= 0 then 0 else Z.numbits limit)))
        | _ -> ())
  in
  let scan_term term =
    Logic.iter_subterms
      (fun ~bound subterm ->
        let is_bound sym = List.exists (fun (bound_sym, _) -> bound_sym = sym) bound in
        let is_closed t = not (Logic.mentions (List.map fst bound) t) in
        let visit_symbol sym =
          if not (is_bound sym) then begin
            (match normalize_match_symbol sym with
            | Some norm -> Tables.Symbol_table.replace seen_match_symbols norm ()
            | None -> ());
            if not (Tables.Symbol_table.mem seen_symbols sym) then begin
              Tables.Symbol_table.add seen_symbols sym ();
              let sym_axioms, extra_scan = compute_symbol_axioms cache sym in
              List.iter (emit ~scan:true) sym_axioms;
              List.iter (fun term -> Queue.push term queue) extra_scan
            end
          end
        in
        match subterm with
        | Logic.Symbol sym | Is (sym, _) -> visit_symbol sym
        | Apply (sym, args) -> (
            visit_symbol sym;
            match (sym, args) with
            | Logic.Symbol.Integer_power, [ base; exp ] when is_closed subterm ->
                add_power base exp ~with_step:true
            | Integer_log, [ arg ] when is_closed subterm -> add_log arg ~halving:true
            | Potential declared, [ arg ] when is_closed subterm ->
                if not (Potential_table.mem seen_potentials (declared, arg)) then begin
                  Potential_table.add seen_potentials (declared, arg) ();
                  List.iter (emit ~scan:true) (compute_potential_axioms cache declared arg)
                end
            | Callback_cost { metric; sort }, [ arg ] when is_closed subterm ->
                if not (Callback_cost_table.mem seen_callback_costs (metric, sort, arg)) then begin
                  Callback_cost_table.add seen_callback_costs (metric, sort, arg) ();
                  List.iter (emit ~scan:true) (compute_callback_cost_axioms cache metric sort arg)
                end
            | _ -> ())
        | Integer _ | Boolean _ | Bits _ | Operation _ | Forall _ | Exists _ -> ())
      term
  in
  List.iter (fun fact -> Queue.push fact queue) facts;
  Queue.push goal queue;
  let rec drain () =
    while not (Queue.is_empty queue) do
      scan_term (Queue.pop queue)
    done;
    let added_law = ref false in
    List.iter
      (fun request ->
        List.iter
          (fun (axiom, match_syms) ->
            if
              (not (Tables.Term_table.mem seen_axioms axiom))
              && (match_syms = []
                 || List.exists (Tables.Symbol_table.mem seen_match_symbols) match_syms)
            then begin
              emit ~scan:true axiom;
              added_law := true
            end)
          (compute_law_axioms cache request))
      cache.law_requests;
    if !added_law then drain ()
  in
  drain ();
  List.rev !emitted

let add_quantifier_facts cache term =
  if Tables.Term_table.length cache.quantifier_facts = 0 then term
  else
    let rec walk positive term =
      let facts =
        Option.value ~default:[] (Tables.Term_table.find_opt cache.quantifier_facts term)
      in
      match term with
      | Logic.Forall (symbols, trigger, body) when positive ->
          let body = walk positive body in
          Logic.Forall
            ( symbols,
              trigger,
              match facts with [] -> body | facts -> Logic.( ==> ) (Logic.conjunction facts) body )
      | Logic.Exists (symbols, body) when not positive ->
          let body = walk positive body in
          Logic.Exists
            ( symbols,
              match facts with [] -> body | facts -> Logic.( &&& ) (Logic.conjunction facts) body )
      | Logic.Operation (((And | Or) as operator), parts) ->
          Logic.Operation (operator, List.map (walk positive) parts)
      | Logic.Operation (Implies, [ premise; conclusion ]) ->
          Logic.Operation (Implies, [ walk (not positive) premise; walk positive conclusion ])
      | Logic.Operation (Ite, [ condition; then_; else_ ]) ->
          Logic.Operation (Ite, [ condition; walk positive then_; walk positive else_ ])
      | Logic.Operation (Not, [ inner ]) -> Logic.Operation (Not, [ walk (not positive) inner ])
      | term -> term
    in
    walk true term

let list_holes cache = List.sort_uniq compare cache.holes
let list_undecided cache = List.rev cache.undecided
let list_evaluated_constants cache = List.rev cache.evaluated_constants
let find_withheld cache symbol = Tables.Symbol_table.find_opt cache.withheld symbol

let list_unbounded_method_costs cache term =
  let symbols = Logic.list_free_constants term in
  List.sort_uniq compare
    (List.filter_map (Tables.Symbol_table.find_opt cache.unbounded_method_costs) symbols)
