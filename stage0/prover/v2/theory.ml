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
  validating : Types.ty list ref;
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
    validating = ref [];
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
  let ev =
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
  (ev.term, ev.assumptions)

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

let add_evaluated_constant theory path =
  if not (List.exists (Path.equal path) !(theory.evaluated_constants)) then
    theory.evaluated_constants := path :: !(theory.evaluated_constants)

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

let rec has_invariants_in theory ~seen (ty : Types.ty) =
  let ty = Types.erase_views ty in
  if List.exists (Types.equal ty) seen then false
  else
    let seen = ty :: seen in
    let has_own =
      match Contracts.list_type_clauses theory.env ty with
      | Some (_, { invariants = _ :: _; _ }) -> true
      | Some _ | None -> false
    in
    has_own
    ||
    match Encoding.find_array_shape ty with
    | Some (element, _) -> has_invariants_in theory ~seen element
    | None -> (
        match Encoding.find_storage_element ty with
        | Some element -> has_invariants_in theory ~seen element
        | None -> (
            match Encoding.find_sequence_type_element ty with
            | Some element -> has_invariants_in theory ~seen element
            | None -> (
                match Encoding.find_constructors theory.env ty with
                | Some shape ->
                    List.exists
                      (fun (_, fields) ->
                        List.exists
                          (fun (_, field_type) -> has_invariants_in theory ~seen field_type)
                          fields)
                      shape
                | None -> (
                    match ty with
                    | Types.Named _ when Types.find_builtin ty = None -> (
                        match Encoding.find_type_interface theory.env ty with
                        | Some (interface, _) when interface.opaque -> true
                        | Some _ | None -> false)
                    | _ -> false))))

let has_invariants theory (ty : Types.ty) =
  let ty = Types.erase_views ty in
  match Tables.Type_table.find_opt theory.has_predicate_cache ty with
  | Some result -> result
  | None ->
      let result = has_invariants_in theory ~seen:[] ty in
      Tables.Type_table.replace theory.has_predicate_cache ty result;
      result

let rec has_deep_validity theory ~seen (ty : Types.ty) =
  let ty = Types.erase_views ty in
  if Encoding.find_bounds ty <> None || has_invariants theory ty then true
  else if List.exists (Types.equal ty) seen then false
  else
    match Encoding.find_array_shape ty with
    | Some (element, _) -> has_deep_validity theory ~seen:(ty :: seen) element
    | None -> (
        match Encoding.find_storage_element ty with
        | Some element -> has_deep_validity theory ~seen:(ty :: seen) element
        | None -> (
            match Encoding.find_sequence_type_element ty with
            | Some element -> has_deep_validity theory ~seen:(ty :: seen) element
            | None -> (
                match Encoding.find_constructors theory.env ty with
                | Some shape ->
                    List.exists
                      (fun (_, fields) ->
                        List.exists
                          (fun (_, field_type) ->
                            has_deep_validity theory ~seen:(ty :: seen) field_type)
                          fields)
                      shape
                | None -> false)))

let find_module (env : Env.t) path =
  Option.map
    (fun (key : Resolve.Names.key) -> key.module_)
    (env.lookups.interface.names.find_key path)

let is_private_to_another_module (env : Env.t) ~current path =
  match env.lookups.interface.names.find_key path with
  | Some key ->
      (env.lookups.interface.names.read_declaration key).visibility = Resolve.Names.Private
      && Some key.module_ <> current
  | None -> false

let names_private_definition (env : Env.t) ~current (clause : Mir.formula) =
  let is_hidden = ref false in
  Mir.iter_formula
    (fun statement ->
      List.iter
        (fun (edge : Mir.Call_edges.edge) ->
          let paths = match edge with Calls path -> [ path ] | Passes { code; _ } -> code in
          if List.exists (is_private_to_another_module env ~current) paths then is_hidden := true)
        (Mir.Call_edges.list_statement_edges env.lookups.interface Types.no_substitution statement))
    clause;
  !is_hidden

let rec ensure_validity_predicate theory (ty : Types.ty) =
  let ty = Types.erase_views ty in
  let symbol = Logic.Symbol.Valid ty in
  emit_once theory (Valid_predicate ty) (fun () ->
      let value_symbol = Symbols.make_variable "valid.value" in
      let value_term = Logic.Symbol value_symbol in
      let sort = Encoding.sort_of ty in
      let applied = Logic.Apply (symbol, [ value_term ]) in
      let saved_validating = !(theory.validating) in
      theory.validating := ty :: saved_validating;
      Fun.protect
        ~finally:(fun () -> theory.validating := saved_validating)
        (fun () ->
          let body, extra_assumes =
            compute_validity_body theory ~includes_invariants:true ~includes_ranges:true ~deep:true
              ~binders:[ (value_symbol, sort, Logic.Boolean true) ]
              ty value_term
          in
          add_axiom theory
            (Logic.forall ~trigger:[ applied ] ([ (value_symbol, sort) ], Logic.equal applied body));
          List.iter
            (fun assume ->
              let conclusion =
                match assume with
                | Logic.Apply (Logic.Symbol.Can_call _, _) -> assume
                | _ -> Logic.( ==> ) applied assume
              in
              add_axiom theory
                (Logic.forall ~trigger:[ applied ] ([ (value_symbol, sort) ], conclusion)))
            extra_assumes;
          match Encoding.find_constructors theory.env ty with
          | Some shape ->
              List.iter
                (fun (variant, fields) ->
                  let guard =
                    match shape with
                    | [ (None, _) ] -> applied
                    | _ ->
                        Logic.(
                          applied &&& Is (Encoding.make_constructor_symbol ty variant, value_term))
                  in
                  List.iter
                    (fun (field, field_type) ->
                      if has_deep_validity theory ~seen:[] field_type then
                        let selected =
                          Encoding.select_field theory.env ty variant field value_term
                        in
                        let field_valid, _ =
                          make_validity_in theory ~includes_invariants:true ~includes_ranges:true
                            ~deep:true
                            ~binders:[ (value_symbol, sort, Logic.Boolean true) ]
                            field_type selected
                        in
                        match field_valid with
                        | Logic.Boolean true -> ()
                        | field_valid ->
                            add_axiom theory
                              (Logic.forall ~trigger:[ selected ]
                                 ([ (value_symbol, sort) ], Logic.( ==> ) guard field_valid)))
                    fields)
                shape
          | None -> ()));
  symbol

and compute_validity_body theory ~includes_invariants ~includes_ranges ~deep ~binders
    (ty : Types.ty) term =
  let ty = Types.erase_views ty in
  let range_part = if includes_ranges then [ Encoding.make_in_range ty term ] else [] in
  let own_invariants, own_assumes =
    if not includes_invariants then ([], [])
    else
      match Contracts.list_type_clauses theory.env ty with
      | Some (source, { invariants; _ }) when invariants <> [] ->
          let substitution =
            match Encoding.find_type_interface theory.env ty with
            | Some (_, substitution) -> substitution
            | None -> Types.no_substitution
          in
          let current_module = find_module theory.env theory.env.current in
          let visible, hidden =
            List.partition
              (fun (requirement : Mir.requirement) ->
                not (names_private_definition theory.env ~current:current_module requirement.clause))
              invariants
          in
          let results =
            List.map
              (fun (requirement : Mir.requirement) ->
                eval_formula theory ~source ~substitution
                  ~self:(Some (ty, term))
                  ~locals:[] ~result:None ~binders requirement.clause)
              visible
          in
          let hidden_part =
            if hidden <> [] then [ Logic.Apply (Logic.Symbol.Hidden_invariants ty, [ term ]) ]
            else []
          in
          (List.map fst results @ hidden_part, List.concat_map snd results)
      | Some _ | None -> ([], [])
  in
  let field_parts, field_assumes =
    if not deep then ([], [])
    else
      match Encoding.find_constructors theory.env ty with
      | Some [ (variant, fields) ] ->
          let parts =
            List.map
              (fun (field, field_type) ->
                let selected = Encoding.select_field theory.env ty variant field term in
                make_validity_in theory ~includes_invariants:true ~includes_ranges ~deep:true
                  ~binders field_type selected)
              fields
          in
          (List.map fst parts, List.concat_map snd parts)
      | Some variants ->
          let arms =
            List.map
              (fun (variant, fields) ->
                let parts =
                  List.map
                    (fun (field, field_type) ->
                      let selected = Encoding.select_field theory.env ty variant field term in
                      make_validity_in theory ~includes_invariants:true ~includes_ranges ~deep:true
                        ~binders field_type selected)
                    fields
                in
                let fields_valid = Logic.conjunction (List.map fst parts) in
                let is_variant = Logic.Is (Encoding.make_constructor_symbol ty variant, term) in
                let assumes = List.map (Logic.( ==> ) is_variant) (List.concat_map snd parts) in
                (Logic.( ==> ) is_variant fields_valid, assumes))
              variants
          in
          ([ Logic.conjunction (List.map fst arms) ], List.concat_map snd arms)
      | None -> (
          match ty with
          | Types.Named _ when Types.find_builtin ty = None -> (
              match Encoding.find_type_interface theory.env ty with
              | Some (interface, _) when interface.opaque && includes_invariants ->
                  ([ Logic.Apply (Logic.Symbol.Hidden_invariants ty, [ term ]) ], [])
              | Some _ | None -> ([], []))
          | _ -> ([], []))
  in
  (Logic.conjunction (range_part @ own_invariants @ field_parts), own_assumes @ field_assumes)

and make_validity_in theory ~includes_invariants ~includes_ranges ~deep ~binders (ty : Types.ty)
    term =
  let ty = Types.erase_views ty in
  let is_constructor =
    match term with Logic.Apply (Logic.Symbol.Constructor _, _) -> true | _ -> false
  in
  if not (has_deep_validity theory ~seen:[] ty) then (Logic.Boolean true, [])
  else if Encoding.find_bounds ty <> None then
    ((if includes_ranges then Encoding.make_in_range ty term else Logic.Boolean true), [])
  else if List.exists (Types.equal ty) !(theory.validating) then
    (Logic.Apply (Logic.Symbol.Valid ty, [ term ]), [])
  else if is_constructor then
    compute_validity_body theory ~includes_invariants ~includes_ranges ~deep ~binders ty term
  else if
    includes_invariants && includes_ranges && deep
    && Option.is_some (Encoding.find_constructors theory.env ty)
  then
    let symbol = ensure_validity_predicate theory ty in
    (Logic.Apply (symbol, [ term ]), [])
  else
    let saved_validating = !(theory.validating) in
    theory.validating := ty :: saved_validating;
    Fun.protect
      ~finally:(fun () -> theory.validating := saved_validating)
      (fun () ->
        compute_validity_body theory ~includes_invariants ~includes_ranges ~deep ~binders ty term)

let make_validity_with_assumptions theory ?(includes_invariants = true) ?(includes_ranges = true)
    ?(deep = true) ty term =
  make_validity_in theory ~includes_invariants ~includes_ranges ~deep ~binders:[] ty term

let make_validity theory ?(includes_invariants = true) ?(includes_ranges = true) ?(deep = true) ty
    term =
  fst (make_validity_in theory ~includes_invariants ~includes_ranges ~deep ~binders:[] ty term)

let with_limiting theory symbols run =
  let saved = !(theory.limiting) in
  theory.limiting := symbols @ saved;
  Fun.protect ~finally:(fun () -> theory.limiting := saved) run

let apply_function_or_limited theory ~callee ~type_arguments ~sorts ~result_type =
  let fn_symbol = Logic.Symbol.Function { callee; type_arguments } in
  let result_sort = Encoding.sort_of result_type in
  let is_limited = List.mem fn_symbol !(theory.limiting) in
  if is_limited then (
    let limited = Logic.Symbol.Limited { callee; type_arguments } in
    Symbols.declare theory.symbols (Logic.Function (limited, sorts, result_sort));
    emit_once theory (Limited_link fn_symbol) (fun () ->
        let parameters =
          List.mapi
            (fun index sort -> (Symbols.make_variable "linked" ~numbers:[ index ], sort))
            sorts
        in
        let inputs = List.map (fun (sym, _) -> Logic.Symbol sym) parameters in
        let applied = Logic.Apply (fn_symbol, inputs) in
        add_axiom theory
          (Logic.forall ~trigger:[ applied ]
             (parameters, Logic.equal applied (Logic.Apply (limited, inputs)))));
    (limited, true))
  else (
    Symbols.declare theory.symbols (Logic.Function (fn_symbol, sorts, result_sort));
    (fn_symbol, false))

let set_induction_bound theory bound = theory.induction_bound := bound
let induction_bound theory = !(theory.induction_bound)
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

let is_model_built_from_contents : Path.t -> bool = function
  | Impl { module_; trait; for_type } ->
      module_.package = Path.standard_package
      && Path.equal trait.path (Well_known.make_path Model)
      && Well_known.is_built_from_elements for_type
  | Top _ | Method _ | Member_constant _ | Default _ | Derived _ | Test _ | Law_proof _
  | Unresolved _ ->
      false

let make_sequence_length_symbol element =
  Logic.Symbol.Function
    {
      callee = Well_known.make_method_path Sequence_length;
      type_arguments = [ Types.Type element ];
    }

let make_sequence_at_symbol element =
  Logic.Symbol.Function
    { callee = Well_known.make_method_path Index_at; type_arguments = [ Types.Type element ] }

let rec ensure_rank_axioms theory (ty : Types.ty) =
  let ty = Types.erase_views ty in
  emit_once theory (Rank_axioms ty) (fun () ->
      let sort = Encoding.sort_of ty in
      let value_symbol = Symbols.make_variable "rank.value" in
      let value_term = Logic.Symbol value_symbol in
      let parent_rank = Logic.Apply (Logic.Symbol.Rank ty, [ value_term ]) in
      add_axiom theory
        (Logic.forall ~trigger:[ parent_rank ]
           ([ (value_symbol, sort) ], Logic.less_equal (Logic.int 0) parent_rank));
      (match Encoding.find_sequence_type_element ty with
      | Some element ->
          ensure_rank_axioms theory element;
          let idx_sym = Symbols.make_variable "rank.index" in
          let idx = Logic.Symbol idx_sym in
          let len = Logic.Apply (make_sequence_length_symbol element, [ value_term ]) in
          let elem = Logic.Apply (make_sequence_at_symbol element, [ value_term; idx ]) in
          let elem_rank = Logic.Apply (Logic.Symbol.Rank element, [ elem ]) in
          add_axiom theory
            (Logic.forall ~trigger:[ elem ]
               ( [ (value_symbol, sort); (idx_sym, Logic.Int) ],
                 Logic.(less_equal (int 0) idx &&& less idx len ==> less elem_rank parent_rank) ))
      | None -> ());
      match Encoding.find_constructors theory.env ty with
      | Some shape ->
          List.iter
            (fun (variant, fields) ->
              let guard =
                match shape with
                | [ (None, _) ] -> Logic.Boolean true
                | _ -> Logic.Is (Encoding.make_constructor_symbol ty variant, value_term)
              in
              List.iter
                (fun (field, field_type) ->
                  let field_type = Types.erase_views field_type in
                  match Encoding.sort_of field_type with
                  | Logic.Type_sort _ ->
                      ensure_rank_axioms theory field_type;
                      let selected = Encoding.select_field theory.env ty variant field value_term in
                      let child_rank = Logic.Apply (Logic.Symbol.Rank field_type, [ selected ]) in
                      add_axiom theory
                        (Logic.forall ~trigger:[ parent_rank; selected ]
                           ( [ (value_symbol, sort) ],
                             Logic.( ==> ) guard (Logic.less child_rank parent_rank) ))
                  | _ -> ())
                fields)
            shape
      | None -> (
          let model_trait : Types.trait_reference =
            { trait = Well_known.make_path Model; trait_arguments = []; associated = [] }
          in
          match Encoding.find_impl theory.env model_trait ty with
          | Some (impl, _) when is_model_built_from_contents impl ->
              let model_ty =
                Types.erase_views
                  (Interface.Impls.normalize theory.env.lookups.interface
                     ~list_bounds:Interface.Impls.list_no_bounds
                     (Projection
                        {
                          base = ty;
                          trait = model_trait;
                          name = Well_known.show_associated Model_value;
                        }))
              in
              if not (Types.is_error model_ty) then (
                ensure_rank_axioms theory model_ty;
                let model_fn_sym =
                  Logic.Symbol.Function
                    {
                      callee = Well_known.make_impl_method_path Model_model ~impl;
                      type_arguments =
                        Encoding.list_method_type_arguments model_trait ~self_type:ty [];
                    }
                in
                Symbols.declare theory.symbols
                  (Logic.Function (model_fn_sym, [ sort ], Encoding.sort_of model_ty));
                let model_app = Logic.Apply (model_fn_sym, [ value_term ]) in
                let model_rank = Logic.Apply (Logic.Symbol.Rank model_ty, [ model_app ]) in
                add_axiom theory
                  (Logic.forall ~trigger:[ model_app ]
                     ([ (value_symbol, sort) ], Logic.less_equal model_rank parent_rank));
                let raw_model = Logic.Apply (Logic.Symbol.Model ty, [ value_term ]) in
                let raw_model_rank = Logic.Apply (Logic.Symbol.Rank model_ty, [ raw_model ]) in
                add_axiom theory
                  (Logic.forall ~trigger:[ raw_model ]
                     ([ (value_symbol, sort) ], Logic.less_equal raw_model_rank parent_rank)))
          | _ -> ()))

let make_rank theory (ty : Types.ty) term =
  let ty = Types.erase_views ty in
  match Encoding.sort_of ty with
  | Logic.Int -> term
  | Logic.Bool -> Logic.ite term (Logic.int 1) (Logic.int 0)
  | Logic.Type_sort _ ->
      ensure_rank_axioms theory ty;
      Logic.Apply (Logic.Symbol.Rank ty, [ term ])
  | Logic.Float _ | Logic.Function_sort _ -> Logic.Apply (Logic.Symbol.Rank ty, [ term ])

let holds_inductive_type (env : Env.t) ty =
  env.inductive_heads <> []
  &&
  match Mir.Size_change.classify_holding env.lookups.interface ~heads:env.inductive_heads ty with
  | Whole | Within -> true
  | Absent | Consumed | Out_of_reach _ -> false

let makes_inductive_values (env : Env.t) ~generics ~substitution
    (assumptions : Mir.Call_edges.assumption list) =
  let lookups : Mir.Call_edges.lookups =
    { interface = env.lookups.interface; mir = env.lookups.mir }
  in
  let holds = holds_inductive_type env in
  List.exists
    (fun (generic : Types.generic) ->
      match Types.find_argument generic.generic substitution with
      | Some (Type argument) when holds argument ->
          Option.is_some (Mir.Size_change.find_value_maker lookups generics generic.generic)
      | Some _ | None -> false)
    generics
  || List.exists
       (fun (assumption : Mir.Call_edges.assumption) ->
         holds (fst assumption.assumed)
         &&
         match
           ( assumption.parameter,
             Interface.Definition.find_impl_interface env.lookups.interface assumption.assumer )
         with
         | Some parameter, Some impl ->
             Option.is_some (Mir.Size_change.find_value_maker lookups impl.impl_generics parameter)
         | None, _ | _, None -> true)
       assumptions

let find_law_induction_premise theory (clauses : Contracts.clauses) ~substitution ~inputs =
  let env = theory.env in
  if env.inductive_heads = [] then Some (Logic.Boolean true)
  else
    let interface = env.lookups.interface in
    let generics =
      match Interface.Impls.read_signature interface clauses.callee.definition with
      | Some signature -> signature.generics
      | None -> []
    in
    let impls, assumptions =
      Mir.Call_edges.list_impls_of_bounds interface
        (Interface.Impls.list_required_bounds generics substitution)
    in
    let assumes_group_laws = List.exists (Env.is_in_proof_cycle env) impls in
    let in_proof_group =
      List.exists (Path.equal clauses.callee.definition) (env.lookups.list_proof_group env.node)
    in
    if not (assumes_group_laws || in_proof_group) then Some (Logic.Boolean true)
    else if assumes_group_laws && makes_inductive_values env ~generics ~substitution assumptions
    then None
    else
      Option.bind !(theory.induction_bound) (fun bound ->
          let paired =
            List.combine
              (List.take
                 (min (List.length clauses.parameters) (List.length inputs))
                 clauses.parameters)
              (List.take (min (List.length clauses.parameters) (List.length inputs)) inputs)
          in
          let compared =
            List.map
              (fun ((parameter : Mir.parameter), input) ->
                let ty = Encoding.substitute_type env substitution parameter.type_ in
                match
                  ( Mir.Size_change.classify_holding interface ~heads:env.inductive_heads ty,
                    assumes_group_laws )
                with
                | Whole, true -> Some (Logic.less (make_rank theory ty input) bound)
                | (Whole | Within), _ -> Some (Logic.less_equal (make_rank theory ty input) bound)
                | Out_of_reach _, true -> None
                | (Absent | Consumed), _ | Out_of_reach _, false -> Some (Logic.Boolean true))
              paired
          in
          if List.mem None compared then None
          else Some (Logic.conjunction (List.filter_map Fun.id compared)))

let ensure_contract_axiom theory (definition : Callee.definition) (contract : Contracts.contract)
    (function_symbol : Logic.symbol) (can_call_symbol : Logic.symbol) =
  emit_once theory
    (Contract_axiom (definition.path, definition.type_arguments))
    (fun () ->
      with_limiting theory [ function_symbol ] (fun () ->
          let clauses_list = Contracts.list_clause_sets contract in
          let entry_clauses = Contracts.select_precondition_clauses contract in
          let entry_substitution = definition.substitution_of entry_clauses in
          let parameters = entry_clauses.parameters in
          let parameter_types =
            List.map
              (fun (parameter : Mir.parameter) ->
                Encoding.substitute_type theory.env entry_substitution parameter.type_)
              parameters
          in
          let binders =
            List.mapi
              (fun index ty ->
                let symbol = Symbols.make_variable "argument" ~numbers:[ index ] in
                (symbol, Encoding.sort_of ty, make_validity theory ty (Logic.Symbol symbol)))
              parameter_types
          in
          let binder_sorts = List.map (fun (symbol, sort, _) -> (symbol, sort)) binders in
          let argument_terms = List.map (fun (symbol, _, _) -> Logic.Symbol symbol) binders in
          let applied = Logic.Apply (function_symbol, argument_terms) in
          let can_call = Logic.Apply (can_call_symbol, argument_terms) in
          let result_type =
            match Env.read_signature theory.env definition.declaration with
            | Some { output = Returns ty; _ } ->
                Some (Encoding.substitute_type theory.env definition.declaration_substitution ty)
            | Some { output = Lends (_, ty); _ } ->
                Some (Encoding.substitute_type theory.env definition.declaration_substitution ty)
            | None -> None
          in
          let bind_for_clauses (clauses : Contracts.clauses) =
            let substitution = definition.substitution_of clauses in
            let matched_args =
              match (parameters, argument_terms) with
              | { local = Self; _ } :: _, _ :: rest
                when not
                       (List.exists
                          (fun (parameter : Mir.parameter) -> parameter.local = Self)
                          clauses.parameters) ->
                  rest
              | _ -> argument_terms
            in
            let self = ref None in
            let locals =
              List.filter_map
                (fun ((parameter : Mir.parameter), term) ->
                  let ty = Encoding.substitute_type theory.env substitution parameter.type_ in
                  match parameter.local with
                  | Self ->
                      self := Some (ty, term);
                      None
                  | local -> Some (Locals.Core_local local, ty, term))
                (List.combine clauses.parameters
                   (List.take (List.length clauses.parameters) matched_args))
            in
            (substitution, matched_args, !self, locals)
          in
          let req_substitution, _, req_self, req_locals = bind_for_clauses entry_clauses in
          let requires_terms =
            List.filter_map
              (fun (requirement : Mir.requirement) ->
                match
                  Conditions.decide theory.env ~substitution:req_substitution
                    requirement.clause.holds_when
                with
                | Elsewhere (Some undecided) ->
                    note_undecided_condition theory undecided;
                    None
                | Elsewhere None -> None
                | Always | In_run _ -> (
                    try
                      let term, assumptions =
                        eval_formula theory ~source:entry_clauses.callee
                          ~substitution:req_substitution ~self:req_self ~locals:req_locals
                          ~result:None ~binders requirement.clause
                      in
                      Some
                        (match assumptions with
                        | [] -> term
                        | _ -> Logic.( ==> ) (Logic.conjunction assumptions) term)
                    with Env.Unsupported _ -> None))
              entry_clauses.requires
          in
          let base_premise = Logic.conjunction (can_call :: requires_terms) in
          (match result_type with
          | Some ty -> (
              match make_validity theory ty applied with
              | Logic.Boolean true -> ()
              | valid_result ->
                  add_axiom theory
                    (Logic.forall ~trigger:[ can_call ]
                       (binder_sorts, Logic.( ==> ) base_premise valid_result)))
          | None -> ());
          let recursion_group = theory.env.lookups.list_recursion_group definition.path in
          List.iter
            (fun (clauses : Contracts.clauses) ->
              let substitution, matched_args, self, locals = bind_for_clauses clauses in
              let ind_premise_opt =
                let law_ind =
                  find_law_induction_premise theory clauses ~substitution ~inputs:matched_args
                in
                let rec_ind =
                  if Env.is_in_recursion_group theory.env definition.path then
                    find_induction_premise theory ~callee:definition.path clauses ~substitution
                      ~inputs:matched_args
                  else Some (Logic.Boolean true)
                in
                match (law_ind, rec_ind) with
                | Some a, Some b -> Some (Logic.( &&& ) a b)
                | _ -> None
              in
              match ind_premise_opt with
              | None -> ()
              | Some ind_premise ->
                  let premise = Logic.( &&& ) base_premise ind_premise in
                  List.iter
                    (fun (ensured : Mir.formula) ->
                      match Conditions.decide theory.env ~substitution ensured.holds_when with
                      | Elsewhere (Some undecided) -> note_undecided_condition theory undecided
                      | Elsewhere None -> ()
                      | Always | In_run _ -> (
                          try
                            let term, assumptions =
                              eval_formula theory ~source:clauses.callee ~substitution ~self ~locals
                                ~result:(Some applied) ~binders ensured
                            in
                            List.iter
                              (fun assume ->
                                let is_recursive_trigger =
                                  match assume with
                                  | Logic.Apply (Logic.Symbol.Can_call { callee; _ }, _) ->
                                      List.exists (Path.equal callee) recursion_group
                                  | _ -> false
                                in
                                if not is_recursive_trigger then
                                  add_axiom theory
                                    (Logic.forall ~trigger:[ can_call ]
                                       (binder_sorts, Logic.( ==> ) premise assume)))
                              assumptions;
                            add_axiom theory
                              (Logic.forall ~trigger:[ can_call ]
                                 (binder_sorts, Logic.( ==> ) premise term))
                          with Env.Unsupported _ -> ()))
                    clauses.ensures)
            clauses_list))

let make_float_equal left right =
  let is_nan value = Logic.Operation (Fp_is_nan, [ value ]) in
  Logic.(Operation (Fp_eq, [ left; right ]) ||| (is_nan left &&& is_nan right))

let find_written_equal theory ty left right =
  let equal = Well_known.locate_method Equal_equal in
  let trait : Types.trait_reference =
    { trait = Well_known.make_path equal.owner; trait_arguments = []; associated = [] }
  in
  match Encoding.find_impl theory.env trait ty with
  | Some (((Impl _ : Path.t) as impl), substitution) -> (
      let evidence : Types.evidence = Impl { impl; substitution } in
      match Contracts.find_method_contract theory.env trait equal.name equal.receiver evidence with
      | Some contract when contract.is_logic_function ->
          let symbol =
            Logic.Symbol.Function
              {
                callee = Well_known.make_impl_method_path Equal_equal ~impl;
                type_arguments = [ Types.Type ty ];
              }
          in
          let sort = Encoding.sort_of ty in
          Symbols.declare theory.symbols (Logic.Function (symbol, [ sort; sort ], Logic.Bool));
          Some (Logic.Apply (symbol, [ left; right ]))
      | _ -> None)
  | _ -> None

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
  else if Encoding.find_float_format ty <> None then make_float_equal left right
  else
    match find_written_equal theory ty left right with
    | Some equal -> equal
    | None ->
        let symbol = Logic.Symbol.Equal ty in
        let equal = Logic.Apply (symbol, [ left; right ]) in
        (match
           (Encoding.find_visible_type theory.env ty, Encoding.find_constructors theory.env ty)
         with
        | Some (interface, _), Some shape
          when List.exists Encoding.is_standard_equal interface.derives ->
            emit_once theory (Derived_equality ty) (fun () ->
                let left_sym = Symbols.make_variable "equal.left" in
                let right_sym = Symbols.make_variable "equal.right" in
                let left_var = Logic.Symbol left_sym and right_var = Logic.Symbol right_sym in
                let sort = Encoding.sort_of ty in
                let fields_equal (variant, fields) =
                  Logic.conjunction
                    (List.map
                       (fun (field, field_type) ->
                         let select = Encoding.select_field theory.env ty variant field in
                         make_equality theory field_type (select left_var) (select right_var))
                       fields)
                in
                let defined =
                  match shape with
                  | [ ((None, _) as record) ] -> fields_equal record
                  | variants ->
                      Logic.disjunction
                        (List.map
                           (fun ((variant, _) as one) ->
                             let is_variant term =
                               Logic.Is (Encoding.make_constructor_symbol ty variant, term)
                             in
                             Logic.(
                               is_variant left_var &&& is_variant right_var &&& fields_equal one))
                           variants)
                in
                let applied = Logic.Apply (symbol, [ left_var; right_var ]) in
                add_axiom theory
                  (Logic.forall ~trigger:[ applied ]
                     ([ (left_sym, sort); (right_sym, sort) ], Logic.equal applied defined)))
        | _ -> ());
        equal

let ensure_sequence_axioms theory (element : Types.ty) =
  let element = Types.erase_views element in
  emit_once theory (Sequence_axioms element) (fun () ->
      let seq_ty = Encoding.make_sequence_type element in
      let seq_sort = Encoding.sort_of seq_ty in
      let seq_var = Symbols.make_variable "seq.value" in
      let seq = Logic.Symbol seq_var in
      let idx_var = Symbols.make_variable "seq.index" in
      let idx = Logic.Symbol idx_var in
      let start_var = Symbols.make_variable "seq.start" in
      let start = Logic.Symbol start_var in
      let stop_var = Symbols.make_variable "seq.stop" in
      let stop = Logic.Symbol stop_var in
      let len_sym = make_sequence_length_symbol element in
      let at_sym = make_sequence_at_symbol element in
      let range_sym = Logic.Symbol.Sequence_range element in
      let len s = Logic.Apply (len_sym, [ s ]) in
      let at s i = Logic.Apply (at_sym, [ s; i ]) in
      let range s a b = Logic.Apply (range_sym, [ s; a; b ]) in
      add_axiom theory
        (Logic.forall
           ~trigger:[ len seq ]
           ([ (seq_var, seq_sort) ], Logic.less_equal (Logic.int 0) (len seq)));
      (if has_deep_validity theory ~seen:[] element then
         let elem_valid = make_validity theory element (at seq idx) in
         match elem_valid with
         | Logic.Boolean true -> ()
         | _ ->
             add_axiom theory
               (Logic.forall
                  ~trigger:[ at seq idx ]
                  ( [ (seq_var, seq_sort); (idx_var, Logic.Int) ],
                    Logic.(less_equal (int 0) idx &&& less idx (len seq) ==> elem_valid) )));
      let sliced = range seq start stop in
      let valid_slice =
        Logic.(less_equal (int 0) start &&& less_equal start stop &&& less_equal stop (len seq))
      in
      add_axiom theory
        (Logic.forall
           ~trigger:[ len sliced ]
           ( [ (seq_var, seq_sort); (start_var, Logic.Int); (stop_var, Logic.Int) ],
             Logic.(valid_slice ==> equal (len sliced) (subtract stop start)) ));
      add_axiom theory
        (Logic.forall
           ~trigger:[ at sliced idx ]
           ( [
               (seq_var, seq_sort);
               (start_var, Logic.Int);
               (stop_var, Logic.Int);
               (idx_var, Logic.Int);
             ],
             Logic.(
               valid_slice
               &&& less_equal (int 0) idx
               &&& less idx (subtract stop start)
               ==> equal (at sliced idx) (at seq (add start idx))) )))

let ensure_model_axioms theory (ty : Types.ty) =
  let ty = Types.erase_views ty in
  emit_once theory (Model_axioms ty) (fun () ->
      let value_var = Symbols.make_variable "model.value" in
      let value = Logic.Symbol value_var in
      let sort = Encoding.sort_of ty in
      let model = Logic.Apply (Logic.Symbol.Model ty, [ value ]) in
      match Encoding.find_array_shape ty with
      | Some (element, count_opt) ->
          ensure_sequence_axioms theory element;
          let len = Logic.Apply (make_sequence_length_symbol element, [ model ]) in
          Option.iter
            (fun count ->
              add_axiom theory
                (Logic.forall ~trigger:[ model ] ([ (value_var, sort) ], Logic.equal len count)))
            count_opt
      | None -> (
          match Encoding.find_storage_element ty with
          | Some element ->
              ensure_sequence_axioms theory element;
              let len = Logic.Apply (make_sequence_length_symbol element, [ model ]) in
              let cap = Logic.Apply (Logic.Symbol.Capacity ty, [ value ]) in
              add_axiom theory
                (Logic.forall ~trigger:[ model ]
                   ([ (value_var, sort) ], Logic.(less_equal (int 0) len &&& less_equal len cap)));
              add_axiom theory
                (Logic.forall ~trigger:[ cap ]
                   ([ (value_var, sort) ], Logic.(less_equal (int 0) cap &&& less_equal len cap)))
          | None ->
              if Types.is_well_known String ty then
                ensure_sequence_axioms theory (Types.make_builtin UInt8)))

let make_sequence_extensionality theory (element : Types.ty) left right =
  ensure_sequence_axioms theory element;
  let len_sym = make_sequence_length_symbol element in
  let at_sym = make_sequence_at_symbol element in
  let witness_sym = Symbols.fresh theory.symbols "seq.diff" Logic.Int in
  let witness = Logic.Symbol witness_sym in
  let len_left = Logic.Apply (len_sym, [ left ]) in
  let len_right = Logic.Apply (len_sym, [ right ]) in
  Logic.(
    equal len_left len_right
    &&& (less_equal (int 0) witness
        &&& less witness len_left
        ==> equal (Apply (at_sym, [ left; witness ])) (Apply (at_sym, [ right; witness ])))
    ==> equal left right)

let make_power_facts base exponent =
  let power exponent = Logic.Apply (Logic.Symbol.Integer_power, [ base; exponent ]) in
  let previous = Logic.subtract exponent (Logic.int 1) in
  ( Logic.
      [
        equal exponent (int 0) ==> equal (power exponent) (int 1);
        greater_equal base (int 1)
        &&& greater_equal exponent (int 0)
        ==> greater_equal (power exponent) (int 1);
        greater_equal base (int 2)
        &&& greater_equal exponent (int 0)
        ==> greater (power exponent) exponent;
      ],
    ( Logic.(
        greater_equal exponent (int 1) ==> equal (power exponent) (multiply base (power previous))),
      previous ) )

let make_power_order base left right =
  let power exponent = Logic.Apply (Logic.Symbol.Integer_power, [ base; exponent ]) in
  Logic.(
    greater_equal base (int 1)
    ==> (less_equal left right
        ==> less_equal (power left) (power right)
        &&& (less_equal right left ==> less_equal (power right) (power left))))

let make_power theory base exponent =
  let add exponent =
    if not (List.mem (base, exponent) !(theory.powers)) then begin
      List.iter
        (fun (other_base, other) ->
          if other_base = base then add_axiom theory (make_power_order base exponent other))
        !(theory.powers);
      theory.powers := (base, exponent) :: !(theory.powers);
      let facts, step = make_power_facts base exponent in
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

let make_log_facts number ~halving =
  let log number = Logic.Apply (Logic.Symbol.Integer_log, [ number ]) in
  let basic =
    Logic.(
      less_equal (int 0) (log number)
      &&& (less_equal number (int 0) ==> equal (log number) (int 0))
      &&& (greater_equal number (int 0) ==> less_equal (log number) number))
  in
  if halving then
    let half = Logic.Operation (Div, [ number; Logic.int 2 ]) in
    ( [ basic; Logic.(greater_equal number (int 1) ==> equal (log number) (add (log half) (int 1))) ],
      Some half )
  else ([ basic ], None)

let make_log_order left right =
  let log number = Logic.Apply (Logic.Symbol.Integer_log, [ number ]) in
  Logic.(
    less_equal left right
    ==> less_equal (log left) (log right)
    &&& (less_equal right left ==> less_equal (log right) (log left)))

let make_log theory log_argument =
  let rec add log_argument ~halving =
    match List.assoc_opt log_argument !(theory.logs) with
    | Some true -> ()
    | Some false when not halving -> ()
    | seen ->
        if seen = None then
          List.iter
            (fun (other, _) -> add_axiom theory (make_log_order log_argument other))
            !(theory.logs);
        theory.logs := (log_argument, halving) :: List.remove_assoc log_argument !(theory.logs);
        let facts, half = make_log_facts log_argument ~halving in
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
          let elem = Types.make_builtin UInt8 in
          let storage_ty =
            Types.Named
              { path = Well_known.make_builtin_type_path Storage; arguments = [ Types.Type elem ] }
          in
          ensure_model_axioms theory storage_ty;
          let sym = Symbols.fresh theory.symbols "const.string" (Encoding.sort_of ty) in
          let term = Logic.Symbol sym in
          let storage = Encoding.select_field ~from:path env ty None "storage" term in
          let model = Logic.Apply (Logic.Symbol.Model storage_ty, [ storage ]) in
          let len_sym = make_sequence_length_symbol elem in
          let at_sym = make_sequence_at_symbol elem in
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

let find_default_constant_value (env : Env.t) (path : Path.t) : Interface.Constants.outcome =
  match env.lookups.interface.find_constant_value path with
  | Known _ as known -> known
  | other -> (
      match path with
      | Path.Default { owner; variant; name } -> (
          match Interface.Impls.find_implemented_method env.lookups.interface owner with
          | Some implemented ->
              let trait_default = Path.Default { owner = implemented.declaration; variant; name } in
              env.lookups.interface.find_constant_value trait_default
          | None -> other)
      | _ -> other)

let find_constant_owner (path : Path.t) =
  match path with Default { owner; _ } -> owner | _ -> path

let initializer_calls_function (env : Env.t) (code : Mir.t) =
  let lookups : Mir.Call_edges.lookups =
    { interface = env.lookups.interface; mir = env.lookups.mir }
  in
  List.exists
    (fun (dep : Mir.Call_edges.dependency) ->
      match dep.kind with
      | Direct_call | Passed _ -> true
      | Read -> (
          match env.lookups.interface.find_constant_value dep.path with
          | Known _ -> false
          | Calls_function | Depends_on_itself | Unevaluated -> true))
    (Mir.Call_edges.list_dependencies lookups Types.no_substitution code)

let evaluate_constant theory path substitution =
  let env = theory.env in
  let ty =
    Encoding.substitute_type env substitution
      (Interface.Definition.read_constant_type env.lookups.interface path)
  in
  let outcome : Interface.Constants.outcome = find_default_constant_value env path in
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
          let owner = find_constant_owner path in
          let source_opt =
            match Env.find_source env.lookups owner with
            | Some (src, _, _) -> Some src
            | None -> None
          in
          let init_opt =
            match Mir.read_initializer env.lookups.mir path with
            | Some { form = code; _ } -> Some (source_opt, code)
            | None -> (
                match path with
                | Path.Default { owner; variant; name } -> (
                    match Interface.Impls.find_implemented_method env.lookups.interface owner with
                    | Some implemented -> (
                        let trait_default =
                          Path.Default { owner = implemented.declaration; variant; name }
                        in
                        match Mir.read_initializer env.lookups.mir trait_default with
                        | Some { form = code; _ } ->
                            let trait_src =
                              Option.map
                                (fun (src, _, _) -> src)
                                (Env.find_source env.lookups implemented.declaration)
                            in
                            Some (trait_src, code)
                        | None -> None)
                    | None -> None)
                | _ -> None)
          in
          match init_opt with
          | Some (Some src, code) when not (initializer_calls_function env code) -> (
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
        | Some { form = code; _ } -> initializer_calls_function env code
        | None -> false
      in
      declare_and_define ~is_evaluated:needs_eval ~try_inline:true
  | Depends_on_itself -> declare_and_define ~is_evaluated:false ~try_inline:false

let read_trait_laws (env : Env.t) (trait : Path.t) : (Env.source * Mir.law list) option =
  match Env.find_source env.lookups trait with
  | Some (source, _, _) ->
      let contract_part = env.lookups.mir.read_contract_part source.key in
      if contract_part.laws = [] then None else Some (source, contract_part.laws)
  | None -> None

let bound_law_parameters theory symbols types ~below =
  match below with
  | None -> Some (Logic.Boolean true)
  | Some bound ->
      let env = theory.env in
      let compared =
        List.map2
          (fun symbol ty ->
            match
              Mir.Size_change.classify_holding env.lookups.interface ~heads:env.inductive_heads ty
            with
            | Whole | Within -> Some (Logic.less (make_rank theory ty (Logic.Symbol symbol)) bound)
            | Out_of_reach _ -> None
            | Absent | Consumed -> Some (Logic.Boolean true))
          symbols types
      in
      if List.mem None compared then None
      else Some (Logic.conjunction (List.filter_map Fun.id compared))

let list_group_functions (env : Env.t) term =
  let applied = ref [] in
  let group = env.lookups.list_proof_group env.node in
  Logic.iter_subterms
    (fun ~bound:_ -> function
      | Logic.Apply ((Logic.Symbol.Function { callee; _ } as sym), _)
        when List.exists (Path.equal callee) group ->
          applied := sym :: !applied
      | _ -> ())
    term;
  List.sort_uniq compare !applied

let emit_trait_laws_below theory ?below ~(trait : Types.trait_reference) ~(for_type : Types.ty) () =
  let env = theory.env in
  let for_type = Types.erase_views for_type in
  emit_once theory
    (Trait_laws (trait, for_type, below))
    (fun () ->
      match read_trait_laws env trait.trait with
      | None -> ()
      | Some (trait_source, laws) ->
          let substitution = Contracts.make_trait_substitution env.lookups trait for_type in
          let emit_one_law (law : Mir.law) =
            try
              let bound_params =
                List.mapi
                  (fun index (local, param_ty) ->
                    let ty = Encoding.substitute_type env substitution param_ty in
                    let label =
                      match Mir.find_local_name local with Some name -> name | None -> "law"
                    in
                    let symbol = Symbols.make_variable label ~numbers:[ index ] in
                    ( local,
                      symbol,
                      ty,
                      Encoding.sort_of ty,
                      make_validity theory ty (Logic.Symbol symbol) ))
                  law.parameters
              in
              let param_syms = List.map (fun (_, sym, _, _, _) -> sym) bound_params in
              let param_types = List.map (fun (_, _, ty, _, _) -> ty) bound_params in
              match bound_law_parameters theory param_syms param_types ~below with
              | None -> None
              | Some smaller ->
                  let binders =
                    List.map (fun (_, sym, _, sort, valid) -> (sym, sort, valid)) bound_params
                  in
                  let binder_sorts =
                    List.map (fun (_, sym, _, sort, _) -> (sym, sort)) bound_params
                  in
                  let locals =
                    List.map
                      (fun (local, sym, ty, _, _) ->
                        (Locals.Core_local local, ty, Logic.Symbol sym))
                      bound_params
                  in
                  let valid_terms = List.map (fun (_, _, _, _, valid) -> valid) bound_params in
                  let req_results =
                    List.map
                      (fun (req : Mir.formula) ->
                        eval_formula theory ~source:trait_source ~substitution ~self:None ~locals
                          ~result:None ~binders req)
                      law.requires
                  in
                  let req_terms = List.map fst req_results in
                  let req_assumes = List.concat_map snd req_results in
                  let states_term, states_assumes =
                    eval_formula theory ~source:trait_source ~substitution ~self:None ~locals
                      ~result:None ~binders law.states
                  in
                  let premise = Logic.conjunction (smaller :: (valid_terms @ req_terms)) in
                  let all_assumes = req_assumes @ states_assumes in
                  List.iter
                    (fun assume ->
                      match assume with
                      | Logic.Apply (Logic.Symbol.Can_call { callee; type_arguments }, args) ->
                          let fn_trigger =
                            Logic.Apply (Logic.Symbol.Function { callee; type_arguments }, args)
                          in
                          if
                            List.for_all
                              (fun (sym, _) -> Logic.mentions [ sym ] fn_trigger)
                              binder_sorts
                          then
                            add_axiom theory
                              (Logic.forall ~trigger:[ fn_trigger ]
                                 (binder_sorts, Logic.( ==> ) premise assume))
                      | _ -> ())
                    all_assumes;
                  let fact = Logic.forall (binder_sorts, Logic.( ==> ) premise states_term) in
                  add_axiom theory fact;
                  Some fact
            with Env.Unsupported _ -> None
          in
          List.iter
            (fun (law : Mir.law) ->
              match emit_one_law law with
              | Some fact when Option.is_some below -> (
                  match list_group_functions env fact with
                  | [] -> ()
                  | fns -> ignore (with_limiting theory fns (fun () -> emit_one_law law)))
              | _ -> ())
            laws)

let assume_laws_for_bound theory ~(trait : Types.trait_reference) ~(for_type : Types.ty) =
  let env = theory.env in
  let for_type = Types.erase_views for_type in
  let is_self_proven required ty =
    match env.proven_laws with
    | Some (proven_trait, proven_type) ->
        Interface.Impls.is_same_trait proven_trait required
        && Types.equal (Types.erase_views proven_type) (Types.erase_views ty)
    | None -> false
  in
  List.iter
    (fun (required : Types.trait_reference) ->
      let impls, assumptions =
        Mir.Call_edges.list_impls_of_bounds env.lookups.interface [ (for_type, required) ]
      in
      if not (is_self_proven required for_type || List.exists (Env.is_in_proof_cycle env) impls)
      then (
        (match Option.map fst (Encoding.find_impl env required for_type) with
        | Some impl -> (
            match read_trait_laws env required.trait with
            | Some (_, laws) ->
                List.iter
                  (fun (law : Mir.law) ->
                    List.iter (add_hole theory)
                      (Contracts.list_law_holes env.lookups impl required for_type law.name))
                  laws
            | None -> ())
        | None -> ());
        emit_trait_laws_below theory ~trait:required ~for_type ())
      else
        match !(theory.induction_bound) with
        | Some bound
          when not
                 (makes_inductive_values env ~generics:[] ~substitution:Types.no_substitution
                    assumptions) ->
            emit_trait_laws_below theory ~below:bound ~trait:required ~for_type ()
        | _ -> ())
    (Interface.Properties.list_bound_closure env.lookups.interface ~self:for_type trait)

let ensure_assumed_laws theory =
  let env = theory.env in
  let call_lookups : Mir.Call_edges.lookups =
    { interface = env.lookups.interface; mir = env.lookups.mir }
  in
  (match env.proven_laws with
  | Some (proven_trait, proven_type) ->
      assume_laws_for_bound theory ~trait:proven_trait ~for_type:proven_type
  | None -> ());
  List.iter
    (fun (assumed : Mir.Call_edges.assumed_laws) ->
      assume_laws_for_bound theory ~trait:assumed.trait ~for_type:assumed.type_)
    (Mir.Call_edges.list_assumed_laws call_lookups env.node);
  let generics =
    let impl_generics path =
      match Interface.Definition.find_impl_interface env.lookups.interface path with
      | Some interface -> interface.impl_generics
      | None -> []
    in
    match env.current with
    | Method { owner; _ } -> (
        impl_generics owner
        @
        match Interface.Impls.read_signature env.lookups.interface env.current with
        | Some signature -> signature.generics
        | None -> [])
    | _ -> (
        match Interface.Definition.find_interface env.lookups.interface env.current with
        | Some
            (Function_interface signature | Test_interface signature | Theorem_interface signature)
          ->
            signature.generics
        | Some (Impl_interface interface) -> interface.impl_generics
        | Some (Law_proof_interface { generics; _ }) -> generics
        | Some (Type_interface interface) -> interface.type_generics
        | _ -> [])
  in
  List.iter
    (fun (generic : Types.generic) ->
      let param = generic.generic in
      let param_ty = Types.Parameter param in
      List.iter
        (fun trait -> assume_laws_for_bound theory ~trait ~for_type:param_ty)
        (Interface.Properties.Bounds.list env.bounds param))
    generics

let emit_once_potential theory term make = emit_once theory (Potential_of term) make
let emit_once_method_cost theory symbol make = emit_once theory (Method_cost_bound symbol) make
let emit_once_callback_cost theory term make = emit_once theory (Callback_cost_of term) make

let ensure_potential_credit theory credit_symbol =
  emit_once theory Potential_credit (fun () ->
      let is_credited = Symbols.make_variable "cost.is_credited" in
      let saved = Symbols.make_variable "cost.saved" in
      Symbols.declare theory.symbols (Logic.Constant (is_credited, Logic.Bool));
      Symbols.declare theory.symbols (Logic.Function (credit_symbol, [ Logic.Int ], Logic.Int));
      let applied = Logic.Apply (credit_symbol, [ Logic.Symbol saved ]) in
      add_axiom theory
        (Logic.forall ~trigger:[ applied ]
           ( [ (saved, Logic.Int) ],
             Logic.equal applied
               (Logic.ite (Logic.Symbol is_credited) (Logic.Symbol saved) (Logic.int 0)) )))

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

let model_trait : Types.trait_reference =
  { trait = Well_known.make_path Model; trait_arguments = []; associated = [] }

let compute_model_function theory (ty : Types.ty) ~(model : Types.ty) =
  let env = theory.env in
  let interface = env.lookups.interface in
  let normalized =
    Types.erase_views
      (Interface.Impls.normalize interface ~list_bounds:Interface.Impls.list_no_bounds
         (Projection
            { base = ty; trait = model_trait; name = Well_known.show_associated Model_value }))
  in
  if not (Types.equal normalized model) then None
  else
    match Encoding.find_impl env model_trait ty with
    | None -> None
    | Some (impl, _) ->
        let symbol =
          Logic.Symbol.Function
            {
              callee = Well_known.make_impl_method_path Model_model ~impl;
              type_arguments = Encoding.list_method_type_arguments model_trait ~self_type:ty [];
            }
        in
        Symbols.declare theory.symbols
          (Logic.Function (symbol, [ Encoding.sort_of ty ], Encoding.sort_of model));
        (match Encoding.find_array_shape ty with
        | Some (element, Some count_term) ->
            ensure_sequence_axioms theory element;
            emit_once theory (Array_model_length symbol) (fun () ->
                let array_var = Symbols.make_variable "array.value" in
                let elements = Logic.Apply (symbol, [ Logic.Symbol array_var ]) in
                let len_sym = make_sequence_length_symbol element in
                add_axiom theory
                  (Logic.forall
                     ( [ (array_var, Encoding.sort_of ty) ],
                       Logic.equal (Logic.Apply (len_sym, [ elements ])) count_term )))
        | _ -> ());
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
