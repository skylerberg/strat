type axiom_key =
  | Valid_predicate of Types.ty
  | Contract_axiom of Path.t * Types.argument list
  | Derived_equality of Types.ty
  | Constant_value of Logic.symbol
  | Rank_axioms of Types.ty
  | Trait_laws of Types.trait_reference * Types.ty * Logic.term option
  | Limited_link of Logic.symbol
  | Sequence_axioms of Types.ty
  | Model_axioms of Types.ty
  | Potential_of of Logic.term
  | Method_cost_bound of Logic.symbol
  | Callback_cost_of of Logic.term
  | Potential_credit
  | Array_model_length of Logic.symbol

module Axiom_table = Hashtbl.Make (Structural_key.Make (struct
  type t = axiom_key
end))

module Model_table = Hashtbl.Make (Structural_key.Make (struct
  type t = Types.ty * Types.ty
end))

type lambda_cost_record = {
  captures : Core.local list;
  assumes_recursive_costs : bool;
  bounds : (Language.Metric.t * Logic.term) list;
}

type spec_context = {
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
  evaluating_requires : Path.t list;
}

type t = {
  env : Env.t;
  symbols : Symbols.t;
  eval_spec : spec_evaluator;
  eval_body_cost : body_cost_evaluator;
  eval_initializer : initializer_evaluator;
  axioms : Logic.term list ref;
  emitted : unit Axiom_table.t;
  defined_terms : Logic.term Tables.Term_table.t;
  specified_terms : unit Tables.Term_table.t;
  withheld : Path.t Tables.Symbol_table.t;
  written_quantifiers : unit Tables.Term_table.t;
  holes : (Resolve.Names.key * Obligation.location) list ref;
  evaluated_constants : Path.t list ref;
  has_predicate_cache : bool Tables.Type_table.t;
  powers : (Logic.term * Logic.term) list ref;
  logs : (Logic.term * bool) list ref;
  unbounded_method_costs : (Logic.symbol * (Path.t * Types.ty)) list ref;
  recursive_costs_assumed : int ref;
  model_functions : (Logic.term -> Logic.term) option Model_table.t;
  lambda_costs : lambda_cost_record Tables.Term_table.t;
  limiting : Logic.symbol list ref;
  induction_bound : Logic.term option ref;
  induction_premise : induction_premise_finder option ref;
  check_spec_call : spec_call_checker option ref;
  undecided_conditions : Types.condition list ref;
}

and induction_premise_finder =
  callee:Path.t ->
  Contracts.clauses ->
  substitution:Types.substitution ->
  inputs:Logic.term list ->
  Logic.term option

and spec_call_checker =
  origin:Core.origin -> Callee.t -> (int * Types.ty * Logic.term) list -> Vc.check list

and spec_evaluator = t -> in_axiom:bool -> spec_context -> Mir.formula -> Vc.evaluated

and body_cost_evaluator =
  t ->
  Language.Metric.t ->
  Path.t ->
  substitution:Types.substitution ->
  self_type:Types.ty ->
  Logic.term option

and initializer_evaluator =
  t ->
  source:Env.source ->
  substitution:Types.substitution ->
  Mir.t ->
  (Logic.term * Logic.term list) option

let no_body_cost _ _ _ ~substitution:_ ~self_type:_ = None
let no_initializer _ ~source:_ ~substitution:_ _ = None

let create env ~eval_spec ?(eval_body_cost = no_body_cost) ?(eval_initializer = no_initializer) () =
  {
    env;
    symbols = Symbols.create ();
    eval_spec;
    eval_body_cost;
    eval_initializer;
    axioms = ref [];
    emitted = Axiom_table.create 64;
    defined_terms = Tables.Term_table.create 16;
    specified_terms = Tables.Term_table.create 16;
    withheld = Tables.Symbol_table.create 4;
    written_quantifiers = Tables.Term_table.create 4;
    holes = ref [];
    evaluated_constants = ref [];
    has_predicate_cache = Tables.Type_table.create 16;
    powers = ref [];
    logs = ref [];
    unbounded_method_costs = ref [];
    recursive_costs_assumed = ref 0;
    model_functions = Model_table.create 16;
    lambda_costs = Tables.Term_table.create 8;
    limiting = ref [];
    induction_bound = ref None;
    induction_premise = ref None;
    check_spec_call = ref None;
    undecided_conditions = ref [];
  }

let with_available theory available =
  { theory with env = { theory.env with available; declared_uses = None } }

let eval_spec theory ?(in_axiom = false) (spec_ctx : spec_context) (formula : Mir.formula) =
  theory.eval_spec theory ~in_axiom spec_ctx formula

let eval_formula theory ~source ~substitution ~self ~locals ~result ~binders (formula : Mir.formula)
    =
  let local_map =
    List.fold_left (fun map (key, _, term) -> Locals.add key term map) Locals.empty locals
  in
  let type_map =
    List.fold_left (fun map (key, ty, _) -> Locals.add key ty map) Locals.empty locals
  in
  let evaluated =
    eval_spec theory ~in_axiom:true
      {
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
        evaluating_requires = [];
      }
      formula
  in
  (evaluated.term, evaluated.assumptions)

let env theory = theory.env
let symbols theory = theory.symbols
let list_axioms theory = List.rev !(theory.axioms)
let is_written_quantifier theory term = Tables.Term_table.mem theory.written_quantifiers term

let note_written_quantifier theory term =
  Tables.Term_table.replace theory.written_quantifiers term ()

let note_withheld theory symbol callee = Tables.Symbol_table.replace theory.withheld symbol callee
let find_withheld theory symbol = Tables.Symbol_table.find_opt theory.withheld symbol

let add_hole theory hole =
  if not (List.mem hole !(theory.holes)) then theory.holes := hole :: !(theory.holes)

let list_holes theory = List.rev !(theory.holes)
let list_evaluated_constants theory = List.rev !(theory.evaluated_constants)

let add_axiom theory term =
  match term with Logic.Boolean true -> () | fact -> theory.axioms := fact :: !(theory.axioms)

let define_term theory subject value =
  let theorem = Logic.equal subject value in
  if Tables.Term_table.mem theory.specified_terms subject then
    Env.raise_bug "`%s` is defined by `%s` after a fact about it was stated"
      (Logic.show_term subject) (Logic.show_term theorem);
  match Tables.Term_table.find_opt theory.defined_terms subject with
  | Some earlier ->
      if earlier <> theorem then
        Env.raise_bug "`%s` is defined by `%s` and again by `%s`" (Logic.show_term subject)
          (Logic.show_term earlier) (Logic.show_term theorem)
  | None ->
      Tables.Term_table.replace theory.defined_terms subject theorem;
      add_axiom theory theorem

let emit_once theory key make =
  if not (Axiom_table.mem theory.emitted key) then begin
    Axiom_table.replace theory.emitted key ();
    make ()
  end

let has_invariants theory (ty : Types.ty) =
  let ty = Types.erase_views ty in
  match Tables.Type_table.find_opt theory.has_predicate_cache ty with
  | Some result -> result
  | None ->
      let result = Contracts.has_invariants theory.env ty in
      Tables.Type_table.replace theory.has_predicate_cache ty result;
      result

let rec ensure_validity_predicate theory (ty : Types.ty) =
  let ty = Types.erase_views ty in
  emit_once theory (Valid_predicate ty) (fun () ->
      let axioms =
        Validity_theory.axioms_for_valid theory.env ~eval_formula:(eval_formula theory)
          ~on_valid_predicate:(ensure_validity_predicate theory)
          ty
      in
      List.iter (add_axiom theory) axioms)

let make_validity_with_assumptions theory ?(includes_invariants = true) ?(includes_ranges = true)
    ?(deep = true) ty term =
  Validity_theory.expand_validity theory.env ~eval_formula:(eval_formula theory)
    ~on_valid_predicate:(ensure_validity_predicate theory)
    ~validating:[] ~includes_invariants ~includes_ranges ~deep ~binders:[] ty term

let make_validity theory ?(includes_invariants = true) ?(includes_ranges = true) ?(deep = true) ty
    term =
  fst (make_validity_with_assumptions theory ~includes_invariants ~includes_ranges ~deep ty term)

let with_limiting theory symbols run =
  let saved = !(theory.limiting) in
  theory.limiting := symbols @ saved;
  Fun.protect ~finally:(fun () -> theory.limiting := saved) run

let apply_function_or_limited theory ~callee ~type_arguments ~sorts ~result_type =
  let fn_symbol = Logic.Symbol.Function { callee; type_arguments } in
  let result_sort = Encoding.sort_of result_type in
  if List.mem fn_symbol !(theory.limiting) then (
    let limited = Logic.Symbol.Limited { callee; type_arguments } in
    Symbols.declare theory.symbols (Logic.Function (limited, sorts, result_sort));
    emit_once theory (Limited_link fn_symbol) (fun () ->
        add_axiom theory (Contract_theory.axioms_for_limited_link fn_symbol limited sorts));
    (limited, true))
  else (
    Symbols.declare theory.symbols (Logic.Function (fn_symbol, sorts, result_sort));
    (fn_symbol, false))

let set_induction_bound theory bound = theory.induction_bound := bound
let set_induction_premise theory finder = theory.induction_premise := Some finder

let find_induction_premise theory ~callee clauses ~substitution ~inputs =
  match !(theory.induction_premise) with
  | Some finder -> finder ~callee clauses ~substitution ~inputs
  | None -> Some (Logic.Boolean true)

let set_check_spec_call theory checker = theory.check_spec_call := Some checker

let check_spec_call theory ~origin callee args =
  match !(theory.check_spec_call) with Some checker -> checker ~origin callee args | None -> []

let note_undecided_condition theory condition =
  if condition <> [] && not (List.mem condition !(theory.undecided_conditions)) then
    theory.undecided_conditions := condition :: !(theory.undecided_conditions)

let list_undecided_conditions theory = List.rev !(theory.undecided_conditions)

let rec ensure_rank_axioms theory (ty : Types.ty) =
  let ty = Types.erase_views ty in
  emit_once theory (Rank_axioms ty) (fun () ->
      let deps, axioms =
        Arithmetic_theory.axioms_for_rank theory.env ~declare:(Symbols.declare theory.symbols) ty
      in
      List.iter (ensure_rank_axioms theory) deps;
      List.iter (add_axiom theory) axioms)

let make_rank theory (ty : Types.ty) term =
  let ty = Types.erase_views ty in
  (match Encoding.sort_of ty with Logic.Type_sort _ -> ensure_rank_axioms theory ty | _ -> ());
  Encoding.make_rank_term ty term

let find_law_induction_premise theory (clauses : Contracts.clauses) ~substitution ~inputs =
  Contract_theory.find_law_induction_premise theory.env ~induction_bound:!(theory.induction_bound)
    ~make_rank:(make_rank theory) clauses ~substitution ~inputs

let ensure_contract_axiom theory (definition : Callee.definition) (contract : Contracts.contract)
    (function_symbol : Logic.symbol) (can_call_symbol : Logic.symbol) =
  emit_once theory
    (Contract_axiom (definition.path, definition.type_arguments))
    (fun () ->
      with_limiting theory [ function_symbol ] (fun () ->
          let axioms =
            Contract_theory.axioms_for_contract theory.env ~eval_formula:(eval_formula theory)
              ~make_validity:(make_validity theory) ~make_rank:(make_rank theory)
              ~induction_bound:!(theory.induction_bound)
              ~find_induction_premise:(find_induction_premise theory)
              ~note_undecided:(note_undecided_condition theory) definition contract function_symbol
              can_call_symbol
          in
          List.iter (add_axiom theory) axioms))

let is_closed_term theory term =
  List.for_all
    (function
      | Logic.Symbol.Variable _ as symbol ->
          Option.is_some (Symbols.find_argument_sorts theory.symbols symbol)
      | _ -> true)
    (Logic.list_free_constants term)

let rec make_equality theory (ty : Types.ty) left right =
  let ty = Types.erase_views ty in
  if Encoding.is_equality_identity theory.env ty then Logic.equal left right
  else if Encoding.find_float_format ty <> None then Encoding.make_float_equal left right
  else
    match
      Validity_theory.find_written_equal theory.env ~declare:(Symbols.declare theory.symbols) ty
        left right
    with
    | Some equal -> equal
    | None ->
        emit_once theory (Derived_equality ty) (fun () ->
            let axioms =
              Validity_theory.axioms_for_derived_equality theory.env
                ~make_equality:(make_equality theory) ty
            in
            List.iter (add_axiom theory) axioms);
        Logic.Apply (Logic.Symbol.Equal ty, [ left; right ])

let ensure_sequence_axioms theory (element : Types.ty) =
  let element = Types.erase_views element in
  emit_once theory (Sequence_axioms element) (fun () ->
      let axioms =
        Sequence_theory.axioms_for_sequence theory.env ~make_validity:(make_validity theory) element
      in
      List.iter (add_axiom theory) axioms)

let ensure_model_axioms theory (ty : Types.ty) =
  let ty = Types.erase_views ty in
  emit_once theory (Model_axioms ty) (fun () ->
      let element_opt, axioms = Sequence_theory.axioms_for_model theory.env ty in
      Option.iter (ensure_sequence_axioms theory) element_opt;
      List.iter (add_axiom theory) axioms)

let make_sequence_extensionality theory (element : Types.ty) left right =
  ensure_sequence_axioms theory element;
  Sequence_theory.make_extensionality theory.symbols element left right

let make_power theory base exponent =
  let add exponent =
    if not (List.mem (base, exponent) !(theory.powers)) then begin
      List.iter
        (fun (other_base, other) ->
          if other_base = base then
            add_axiom theory (Arithmetic_theory.make_power_order base exponent other))
        !(theory.powers);
      theory.powers := (base, exponent) :: !(theory.powers);
      let facts, step = Arithmetic_theory.make_power_facts base exponent in
      List.iter (add_axiom theory) facts;
      Some step
    end
    else None
  in
  (if is_closed_term theory base && is_closed_term theory exponent then
     match add exponent with
     | Some (step, previous) ->
         add_axiom theory step;
         ignore (add previous)
     | None -> ());
  (match (base, exponent) with
  | Logic.Integer base_value, Logic.Integer exponent_value
    when Z.sign exponent_value >= 0 && Z.leq exponent_value (Z.of_int 256) ->
      define_term theory
        (Logic.Apply (Logic.Symbol.Integer_power, [ base; exponent ]))
        (Logic.Integer (Z.pow base_value (Z.to_int exponent_value)))
  | _ -> ());
  Logic.Apply (Logic.Symbol.Integer_power, [ base; exponent ])

let make_log theory log_argument =
  let rec add log_argument ~halving =
    match List.assoc_opt log_argument !(theory.logs) with
    | Some true -> ()
    | Some false when not halving -> ()
    | seen ->
        if seen = None then
          List.iter
            (fun (other, _) ->
              add_axiom theory (Arithmetic_theory.make_log_order log_argument other))
            !(theory.logs);
        theory.logs := (log_argument, halving) :: List.remove_assoc log_argument !(theory.logs);
        let facts, half = Arithmetic_theory.make_log_facts log_argument ~halving in
        List.iter (add_axiom theory) facts;
        Option.iter (fun half -> add half ~halving:false) half
  in
  if is_closed_term theory log_argument then add log_argument ~halving:true;
  (match log_argument with
  | Logic.Integer limit ->
      define_term theory
        (Logic.Apply (Logic.Symbol.Integer_log, [ log_argument ]))
        (Logic.int (if Z.sign limit <= 0 then 0 else Z.numbits limit))
  | _ -> ());
  Logic.Apply (Logic.Symbol.Integer_log, [ log_argument ])

let rec term_of_constant_value theory (ty : Types.ty) (value : Interface.Constants.value) :
    Logic.term option =
  let env = theory.env in
  let ty = Types.erase_views ty in
  match value with
  | Integer number -> Some (Logic.Integer number)
  | Boolean truth -> Some (Logic.Boolean truth)
  | Text text -> (
      match ty with
      | Types.Named { path; arguments = [] } when Well_known.is String path ->
          let element = Types.make_builtin UInt8 in
          let storage_ty =
            Types.Named
              {
                path = Well_known.make_builtin_type_path Storage;
                arguments = [ Types.Type element ];
              }
          in
          ensure_model_axioms theory storage_ty;
          let sym = Symbols.fresh theory.symbols "const.string" (Encoding.sort_of ty) in
          let term = Logic.Symbol sym in
          let storage = Encoding.select_field ~from:path env ty None "storage" term in
          let model = Logic.Apply (Logic.Symbol.Model storage_ty, [ storage ]) in
          let len_sym = Encoding.make_sequence_length_symbol element in
          let at_sym = Encoding.make_sequence_at_symbol element in
          add_axiom theory (make_validity theory ty term);
          add_axiom theory
            (Logic.equal (Logic.Apply (len_sym, [ model ])) (Logic.int (String.length text)));
          String.iteri
            (fun index ch ->
              add_axiom theory
                (Logic.equal
                   (Logic.Apply (at_sym, [ model; Logic.int index ]))
                   (Logic.int (Char.code ch))))
            text;
          Some term
      | _ -> None)
  | Constructed { variant; fields; _ } -> (
      match Encoding.find_constructors env ty with
      | Some shape -> (
          match List.assoc_opt variant shape with
          | Some expected_fields ->
              let arg_opts =
                List.map
                  (fun (name, field_ty) ->
                    Option.bind (List.assoc_opt name fields)
                      (term_of_constant_value theory field_ty))
                  expected_fields
              in
              if List.exists Option.is_none arg_opts then None
              else
                Some
                  (Logic.Apply
                     (Encoding.make_constructor_symbol ty variant, List.filter_map Fun.id arg_opts))
          | None -> None)
      | None -> None)

let evaluate_constant theory path substitution =
  let env = theory.env in
  let ty =
    Encoding.substitute_type env substitution
      (Interface.Definition.read_constant_type env.lookups.interface path)
  in
  let outcome : Interface.Constants.outcome =
    Arithmetic_theory.find_default_constant_value env path
  in
  let declare_and_define ~is_evaluated ~try_inline =
    let symbol : Logic.symbol =
      if is_evaluated && Types.is_empty_substitution substitution then
        Evaluated (Constant_value path)
      else Constant { path; type_arguments = List.map snd (Types.list_arguments substitution) }
    in
    emit_once theory (Constant_value symbol) (fun () ->
        Symbols.declare theory.symbols (Logic.Constant (symbol, Encoding.sort_of ty));
        add_axiom theory (make_validity theory ty (Logic.Symbol symbol));
        if try_inline then
          match Arithmetic_theory.find_constant_initializer env path with
          | Some (Some src, code) when not (Arithmetic_theory.initializer_calls_function env code)
            -> (
              match theory.eval_initializer theory ~source:src ~substitution code with
              | Some (value_term, assumes) ->
                  List.iter (add_axiom theory) assumes;
                  define_term theory (Logic.Symbol symbol) value_term
              | None -> ())
          | _ -> ());
    Logic.Symbol symbol
  in
  match outcome with
  | Known value -> (
      match term_of_constant_value theory ty value with
      | Some term -> term
      | None -> declare_and_define ~is_evaluated:true ~try_inline:true)
  | Calls_function -> declare_and_define ~is_evaluated:true ~try_inline:false
  | Unevaluated ->
      let needs_eval =
        match Mir.read_initializer env.lookups.mir path with
        | Some { form = code; _ } -> Arithmetic_theory.initializer_calls_function env code
        | None -> false
      in
      declare_and_define ~is_evaluated:needs_eval ~try_inline:true
  | Depends_on_itself -> declare_and_define ~is_evaluated:false ~try_inline:false

let emit_trait_laws_below theory ?below ~(trait : Types.trait_reference) ~(for_type : Types.ty) () =
  let for_type = Types.erase_views for_type in
  emit_once theory
    (Trait_laws (trait, for_type, below))
    (fun () ->
      let axioms =
        Contract_theory.axioms_for_trait_laws theory.env ~eval_formula:(eval_formula theory)
          ~with_limiting:(with_limiting theory) ~make_validity:(make_validity theory)
          ~make_rank:(make_rank theory) ?below ~trait ~for_type ()
      in
      List.iter (add_axiom theory) axioms)

let assume_laws_for_bound theory ~(trait : Types.trait_reference) ~(for_type : Types.ty) =
  List.iter
    (fun (required, target_type, below, record_holes) ->
      if record_holes then
        List.iter (add_hole theory)
          (Contract_theory.list_law_holes_for_bound theory.env ~trait:required ~for_type:target_type);
      emit_trait_laws_below theory ?below ~trait:required ~for_type:target_type ())
    (Contract_theory.list_bound_law_requests theory.env ~induction_bound:!(theory.induction_bound)
       ~trait ~for_type)

let ensure_assumed_laws theory =
  List.iter
    (fun (trait, for_type) -> assume_laws_for_bound theory ~trait ~for_type)
    (Contract_theory.list_assumed_bounds theory.env)

let emit_once_potential theory term make = emit_once theory (Potential_of term) make
let emit_once_method_cost theory symbol make = emit_once theory (Method_cost_bound symbol) make
let emit_once_callback_cost theory term make = emit_once theory (Callback_cost_of term) make

let ensure_potential_credit theory credit_symbol =
  emit_once theory Potential_credit (fun () ->
      List.iter (add_axiom theory)
        (Arithmetic_theory.axioms_for_potential_credit theory.symbols credit_symbol))

let note_unbounded_method_cost theory symbol method_ ~self_type =
  theory.unbounded_method_costs :=
    (symbol, (method_, self_type)) :: !(theory.unbounded_method_costs)

let list_unbounded_method_costs theory amount =
  let symbols = Logic.list_free_constants amount in
  List.sort_uniq compare
    (List.filter_map
       (fun (symbol, method_) -> if List.mem symbol symbols then Some method_ else None)
       !(theory.unbounded_method_costs))

let note_recursive_cost_assumed theory = incr theory.recursive_costs_assumed
let count_recursive_costs_assumed theory = !(theory.recursive_costs_assumed)

let compute_model_function theory (ty : Types.ty) ~(model : Types.ty) =
  match Sequence_theory.find_model_symbol theory.env ty ~model with
  | None -> None
  | Some (symbol, input_sort, output_sort, array_axiom_opt) ->
      Symbols.declare theory.symbols (Logic.Function (symbol, [ input_sort ], output_sort));
      (match array_axiom_opt with
      | Some (element, axiom) ->
          ensure_sequence_axioms theory element;
          emit_once theory (Array_model_length symbol) (fun () -> add_axiom theory axiom)
      | None -> ());
      Some (fun term -> Logic.Apply (symbol, [ term ]))

let find_model_function theory (ty : Types.ty) ~(model : Types.ty) =
  let ty = Types.erase_views ty in
  let model = Types.erase_views model in
  let key = (ty, model) in
  match Model_table.find_opt theory.model_functions key with
  | Some model_fn -> model_fn
  | None ->
      let model_fn = compute_model_function theory ty ~model in
      Model_table.replace theory.model_functions key model_fn;
      model_fn

let note_lambda_cost theory term ~captures ~assumes_recursive_costs ~bounds =
  let updated =
    match Tables.Term_table.find_opt theory.lambda_costs term with
    | None -> { captures; assumes_recursive_costs; bounds }
    | Some existing ->
        let merged_bounds =
          List.fold_left
            (fun acc (metric, bound) -> (metric, bound) :: List.remove_assoc metric acc)
            existing.bounds bounds
        in
        {
          captures;
          assumes_recursive_costs = existing.assumes_recursive_costs || assumes_recursive_costs;
          bounds = merged_bounds;
        }
  in
  Tables.Term_table.replace theory.lambda_costs term updated

let find_lambda_cost theory term metric =
  Option.bind (Tables.Term_table.find_opt theory.lambda_costs term) (fun record ->
      List.assoc_opt metric record.bounds)

let find_lambda_captures theory term =
  Option.map (fun record -> record.captures) (Tables.Term_table.find_opt theory.lambda_costs term)

let lambda_assumes_recursive_costs theory term =
  match Tables.Term_table.find_opt theory.lambda_costs term with
  | Some record -> record.assumes_recursive_costs
  | None -> false

let eval_body_cost theory metric path ~substitution ~self_type =
  theory.eval_body_cost theory metric path ~substitution ~self_type
