type t = {
  mutable declarations : Logic.declaration list;
  declared : Logic.sort list Tables.Symbol_table.t;
  definitions : unit Tables.Symbol_table.t;
  stated : unit Tables.Stated_table.t;
  defined_terms : Logic.term Tables.Term_table.t;
  specified_terms : unit Tables.Term_table.t;
  mutable facts : Fact_list.t;
  mutable scopes : (Logic.symbol * Logic.term list ref) list;
  quantifier_facts : Logic.term list Tables.Term_table.t;
  written_quantifiers : unit Tables.Term_table.t;
  mutable quantifier_symbols : Logic.symbol list;
  mutable obligations : Obligation.t list;
  withheld : Path.t Tables.Symbol_table.t;
  mutable fresh : int;
  fresh_order : int Tables.Symbol_table.t;
  mutable holes : (Names.key * Obligation.location) list;
  runs : (Catalog.Codegen.evaluated * Obligation.run) Tables.Symbol_table.t;
  private_state : Private_state.t;
  hidden_members : Logic.Hidden_members.t;
}

let create ~is_hidden =
  {
    declarations = [];
    declared = Tables.Symbol_table.create 64;
    definitions = Tables.Symbol_table.create 8;
    stated = Tables.Stated_table.create 64;
    defined_terms = Tables.Term_table.create 16;
    specified_terms = Tables.Term_table.create 16;
    facts = Fact_list.empty;
    scopes = [];
    quantifier_facts = Tables.Term_table.create 16;
    written_quantifiers = Tables.Term_table.create 4;
    quantifier_symbols = [];
    obligations = [];
    withheld = Tables.Symbol_table.create 4;
    fresh = 0;
    fresh_order = Tables.Symbol_table.create 64;
    holes = [];
    runs = Tables.Symbol_table.create 4;
    private_state = Private_state.create ();
    hidden_members = Logic.Hidden_members.create ~is_hidden;
  }

let read_private_state query key = Private_state.read query.private_state key
let make_variable ?(numbers = []) label = Logic.Symbol.Variable { label; numbers }

let declare query (declaration : Logic.declaration) =
  let declare_symbol name arguments =
    if not (Tables.Symbol_table.mem query.declared name) then begin
      Tables.Symbol_table.replace query.declared name arguments;
      query.declarations <- declaration :: query.declarations
    end
  in
  match declaration with
  | Constant (name, _) -> declare_symbol name []
  | Function (name, arguments, _) -> declare_symbol name arguments
  | Definition { symbol; _ } ->
      if not (Tables.Symbol_table.mem query.definitions symbol) then begin
        Tables.Symbol_table.replace query.definitions symbol ();
        query.declarations <- declaration :: query.declarations
      end
  | Datatype _ -> invalid_arg "Query.declare: a datatype is derived from its sort"

let find_argument_sorts query symbol = Tables.Symbol_table.find_opt query.declared symbol
let is_defined query symbol = Tables.Symbol_table.mem query.definitions symbol
let is_hidden query ty = Logic.Hidden_members.is_hidden query.hidden_members ty

let mentions_hidden_field query term =
  Logic.Hidden_members.is_mentioned_in query.hidden_members term

let add_fact query fact =
  if not (mentions_hidden_field query fact) then query.facts <- Fact_list.add fact query.facts

let assume query ~under fact = add_fact query (Logic.( ==> ) under fact)

type reason =
  | Defines of Logic.term
  | Specifies of Logic.term
  | Lemma
  | Proven_by of Path.t
  | Hypothesis
  | Generalizes_an_execution

let add_theorem query ~because theorem =
  if not (mentions_hidden_field query theorem) then
    let is_added =
      match because with
      | Defines subject -> (
          if Tables.Term_table.mem query.specified_terms subject then
            Compiler_bug.raise_bug ~stage:"Prover"
              "`%s` is defined by `%s` after a fact about it was stated, which may contradict it"
              (Logic.show_term subject) (Logic.show_term theorem);
          match Tables.Term_table.find_opt query.defined_terms subject with
          | Some earlier ->
              if earlier <> theorem then
                Compiler_bug.raise_bug ~stage:"Prover" "`%s` is defined by `%s` and again by `%s`"
                  (Logic.show_term subject) (Logic.show_term earlier) (Logic.show_term theorem);
              false
          | None ->
              Tables.Term_table.replace query.defined_terms subject theorem;
              true)
      | Specifies subject ->
          let is_subject_defined = Tables.Term_table.mem query.defined_terms subject in
          if not is_subject_defined then Tables.Term_table.replace query.specified_terms subject ();
          not is_subject_defined
      | Lemma | Proven_by _ | Hypothesis | Generalizes_an_execution -> true
    in
    if is_added then query.facts <- Fact_list.add theorem query.facts

let define query defined value =
  add_theorem query ~because:(Defines defined) (Logic.equal defined value)

let find_definition query defined =
  match Tables.Term_table.find_opt query.defined_terms defined with
  | Some (Logic.Operation (Equal, [ subject; value ])) when subject = defined -> Some value
  | Some _ | None -> None

type mark = { declaration_count : int; fact_count : int; fresh_count : int }

let count_declarations query =
  Tables.Symbol_table.length query.declared + Tables.Symbol_table.length query.definitions

let mark query =
  {
    declaration_count = count_declarations query;
    fact_count = Fact_list.count query.facts;
    fresh_count = query.fresh;
  }

let list_declarations_since query mark =
  List.take (count_declarations query - mark.declaration_count) query.declarations

let list_facts_since query mark = Fact_list.list_newest_since query.facts ~count:mark.fact_count

let note_path_parent query ~child ~parent =
  query.facts <- Fact_list.note_path_parent ~child ~parent query.facts

let encloses query condition ~inner = Fact_list.encloses query.facts condition ~inner
let find_common_parent query conditions = Fact_list.find_common_parent query.facts conditions
let holds query ~under goal = Fact_list.holds query.facts ~under goal

let run_once query stated make =
  if not (Tables.Stated_table.mem query.stated stated) then begin
    Tables.Stated_table.replace query.stated stated ();
    make ()
  end

let run_in_scope query symbols run =
  let facts = ref [] in
  let enclosing = query.scopes in
  query.scopes <- List.map (fun symbol -> (symbol, facts)) symbols @ enclosing;
  let result = Fun.protect ~finally:(fun () -> query.scopes <- enclosing) run in
  (result, !facts)

let add_scoped_fact query ~bound term =
  let named = List.filter (fun name -> Logic.mentions [ name ] term) bound in
  if
    (not (mentions_hidden_field query term))
    && List.for_all (fun name -> List.mem_assoc name query.scopes) named
  then
    match List.find_opt (fun (name, _) -> List.mem name named) query.scopes with
    | Some (_, facts) -> facts := term :: !facts
    | None -> ()

let list_scope_facts query names =
  List.concat_map
    (fun (name, facts) -> if List.mem name names then List.rev !facts else [])
    query.scopes

let run_under_binder query symbol run =
  query.quantifier_symbols <- symbol :: query.quantifier_symbols;
  let result, facts = run_in_scope query [ symbol ] run in
  let attach_facts term =
    if facts <> [] then Tables.Term_table.replace query.quantifier_facts term (List.rev facts);
    term
  in
  (result, attach_facts)

let note_written_quantifier query term = Tables.Term_table.replace query.written_quantifiers term ()

let add_quantifier_facts query ~binders term =
  let is_stated bound fact =
    List.for_all
      (fun name -> List.mem name bound || not (Logic.mentions [ name ] fact))
      query.quantifier_symbols
  in
  let rec walk positive bound term =
    let collect_facts symbols =
      let bound = List.map fst symbols @ bound in
      ( bound,
        List.filter (is_stated bound)
          (Option.value ~default:[] (Tables.Term_table.find_opt query.quantifier_facts term)) )
    in
    match term with
    | Logic.Forall (symbols, trigger, body) when positive ->
        let bound, facts = collect_facts symbols in
        let body = walk positive bound body in
        Logic.Forall
          ( symbols,
            trigger,
            match facts with [] -> body | facts -> Logic.( ==> ) (Logic.conjunction facts) body )
    | Logic.Exists (symbols, body) when not positive ->
        let bound, facts = collect_facts symbols in
        let body = walk positive bound body in
        Logic.Exists
          ( symbols,
            match facts with [] -> body | facts -> Logic.( &&& ) (Logic.conjunction facts) body )
    | Logic.Operation (((And | Or) as operator), parts) ->
        Logic.Operation (operator, List.map (walk positive bound) parts)
    | Logic.Operation (Implies, [ premise; conclusion ]) ->
        Logic.Operation
          (Implies, [ walk (not positive) bound premise; walk positive bound conclusion ])
    | Logic.Operation (Ite, [ condition; then_; else_ ]) ->
        Logic.Operation (Ite, [ condition; walk positive bound then_; walk positive bound else_ ])
    | Logic.Operation (Not, [ inner ]) -> Logic.Operation (Not, [ walk (not positive) bound inner ])
    | term -> term
  in
  walk true binders term

let take_fresh_number query =
  query.fresh <- query.fresh + 1;
  query.fresh

let make_fresh_name query label = make_variable label ~numbers:[ take_fresh_number query ]

let make_ordered_fresh_name query label =
  let name = make_fresh_name query label in
  Tables.Symbol_table.replace query.fresh_order name query.fresh;
  name

let is_made_between query since until name =
  Option.map
    (fun order -> order > since.fresh_count && order <= until.fresh_count)
    (Tables.Symbol_table.find_opt query.fresh_order name)

let mentions_fresh_since query since =
  Logic.exists_subterm (function
    | Logic.Symbol name | Logic.Apply (name, _) -> (
        match Tables.Symbol_table.find_opt query.fresh_order name with
        | Some order -> order > since.fresh_count
        | None -> false)
    | _ -> false)

let rec state_value (declarations : Logic.declaration list) (term : Logic.term) (sort : Logic.sort)
    (value : Obligation.value) : Logic.term list =
  let raise_bug format = Compiler_bug.raise_bug ~stage:"Prover" format in
  match (sort, value) with
  | Bool, Boolean holds -> [ Logic.equal term (Boolean holds) ]
  | Int, Integer number -> [ Logic.equal term (Integer number) ]
  | Float (exponent, significand), Float number ->
      [ Logic.equal term (Logic.make_float_literal (exponent, significand) number) ]
  | Type_sort _, Elements _ -> []
  | Type_sort ty, Constructed { variant; fields } -> (
      match
        List.find_map
          (function
            | Logic.Datatype (declared, constructors) when Types.equal declared ty ->
                Some constructors
            | Datatype _ | Constant _ | Function _ | Definition _ -> None)
          declarations
      with
      | None | Some [ (Unit, []) ] -> []
      | Some constructors -> (
          match
            List.find_opt
              (fun ((constructor : Logic.symbol), _) ->
                match constructor with
                | Constructor { variant = declared; _ } -> declared = variant
                | _ -> false)
              constructors
          with
          | Some (constructor, selectors) ->
              Logic.is constructor term
              :: List.concat_map
                   (fun ((selector : Logic.symbol), field_sort) ->
                     match selector with
                     | Field { field; _ } -> (
                         match List.assoc_opt field fields with
                         | Some field_value ->
                             state_value declarations
                               (Logic.Apply (selector, [ term ]))
                               field_sort field_value
                         | None -> raise_bug "an evaluation gave no value for the field %s" field)
                     | _ -> raise_bug "a datatype's selector is not a field")
                   selectors
          | None -> raise_bug "an evaluation gave a variant that `%s` does not have" (Types.show ty)
          ))
  | (Int | Bool | Float _ | Type_sort _ | Function_sort _), _ ->
      raise_bug "an evaluation gave a value of another sort"

let make_obligation query ~find_signature ~list_axioms ~list_constructors ~condition location
    obligation goal : Obligation.t =
  let pruned =
    Logic.declare_derived ~find_signature ~list_constructors ~is_hidden:(is_hidden query)
      (Logic.prune ~find_signature ~list_axioms
         ~is_written:(Tables.Term_table.mem query.written_quantifiers)
         {
           declarations = List.rev query.declarations;
           facts = Fact_list.list_oldest_first query.facts;
           goal = Logic.( ==> ) condition goal;
         })
  in
  let mentioned = Tables.Symbol_table.create 64 in
  let note_constants term =
    List.iter
      (fun name -> Tables.Symbol_table.replace mentioned name ())
      (Logic.list_free_constants term)
  in
  List.iter note_constants (pruned.goal :: pruned.facts);
  List.iter
    (function
      | Logic.Definition { body; _ } -> note_constants body
      | Constant _ | Function _ | Datatype _ -> ())
    pruned.declarations;
  let runs =
    List.filter_map
      (function
        | Logic.Constant (symbol, sort) when Tables.Symbol_table.mem mentioned symbol ->
            Option.map
              (fun (evaluated, run) -> (symbol, sort, evaluated, run))
              (Tables.Symbol_table.find_opt query.runs symbol)
        | Constant _ | Function _ | Definition _ | Datatype _ -> None)
      pruned.declarations
  in
  let run_facts =
    List.concat_map
      (fun (symbol, sort, _, (run : Obligation.run)) ->
        match run with
        | Evaluated value -> state_value pruned.declarations (Logic.Symbol symbol) sort value
        | Unfinished _ | Failed _ -> [])
      runs
  in
  {
    obligation;
    instance = { builtins = []; condition = [] };
    location;
    cited = None;
    query = { pruned with facts = pruned.facts @ run_facts };
    has_untriggered_written_fact =
      Logic.has_untriggered_fact pruned
        ~is_counted:(Tables.Term_table.mem query.written_quantifiers);
    withheld =
      List.sort_uniq Path.compare
        (List.filter_map
           (function
             | Logic.Function (symbol, _, _) -> Tables.Symbol_table.find_opt query.withheld symbol
             | Constant _ | Definition _ | Datatype _ -> None)
           pruned.declarations);
    refutation = Some (Logic.( ==> ) condition (Logic.not_ goal));
    has_run_result = run_facts <> [];
    failed_runs =
      List.filter_map
        (fun (_, _, (evaluated : Catalog.Codegen.evaluated), (run : Obligation.run)) ->
          match (run, evaluated) with
          | (Unfinished stop | Failed stop), Constant path ->
              Some (Catalog.Prover.Constant_run { path; stop })
          | (Unfinished stop | Failed stop), Assertion _ -> Some (Assertion_run stop)
          | Evaluated _, _ -> None)
        runs;
  }

let note_run query symbol evaluated run =
  Tables.Symbol_table.replace query.runs symbol (evaluated, run)

let add_obligation query obligation = query.obligations <- obligation :: query.obligations
let note_withheld query symbol callee = Tables.Symbol_table.replace query.withheld symbol callee
let list_obligations query = List.rev query.obligations
let add_hole query hole = if not (List.mem hole query.holes) then query.holes <- hole :: query.holes
let list_holes query = List.rev query.holes
