type extra =
  | Result_value
  | Visited_value
  | Callee_cost_term of { metric : Language.Metric.t; callee : Mir.operand Mir.target }
  | Callback_cost_term of { metric : Language.Metric.t; function_value : Mir.operand }

type parameterized = { formula : Mir.formula; extras : extra list }

let make_parameter_info origin type_ : Mir.local_info =
  { kind = Temporary; type_; origin; has_several_bindings = false; is_bound_from_a_local = false }

let parameterize (formula : Mir.formula) =
  let locals = Dynarray.of_array formula.locals in
  let added = ref [] in
  let parameter_for extra type_ origin =
    match List.assoc_opt extra !added with
    | Some local -> local
    | None ->
        let local = Dynarray.length locals in
        Dynarray.add_last locals (make_parameter_info origin type_);
        added := !added @ [ (extra, local) ];
        local
  in
  let read local type_ origin : Mir.rvalue =
    Operand (Use { place = { root = Local local; projections = [] }; type_; origin })
  in
  let rewrite_specification type_ origin (value : Mir.rvalue) : Mir.rvalue =
    match value with
    | Specification Result -> read (parameter_for Result_value type_ origin) type_ origin
    | Specification Visited -> read (parameter_for Visited_value type_ origin) type_ origin
    | Specification (Callee_cost { metric; callee }) ->
        read (parameter_for (Callee_cost_term { metric; callee }) type_ origin) type_ origin
    | Specification
        (Applied { function_ = Callback_cost metric; arguments = [ function_value ]; _ }) ->
        read
          (parameter_for (Callback_cost_term { metric; function_value }) type_ origin)
          type_ origin
    | Specification (Entry local) -> read local type_ origin
    | other -> other
  in
  let rec rewrite_block (block : Mir.block) : Mir.block =
    { block with statements = List.map rewrite_statement block.statements }
  and rewrite_statement (statement : Mir.statement) : Mir.statement =
    let kind : Mir.statement_kind =
      match statement.kind with
      | Basic (Assign { target = { root = Local local; projections = [] } as target; value }) ->
          Basic
            (Assign
               {
                 target;
                 value =
                   rewrite_specification (Dynarray.get locals local).type_ statement.origin
                     (rewrite_nested value);
               })
      | Choose { target; choice } -> Choose { target; choice = rewrite_choice choice }
      | other -> other
    in
    { statement with kind }
  and rewrite_choice : Mir.choice -> Mir.choice = function
    | Conditional { condition; then_; else_ } ->
        Conditional
          {
            condition = rewrite_block condition;
            then_ = rewrite_block then_;
            else_ = rewrite_block else_;
          }
    | Cases cases ->
        Cases
          (List.map
             (fun (case : Mir.case) ->
               {
                 Mir.tests = rewrite_block case.tests;
                 guard = Option.map rewrite_block case.guard;
                 value = rewrite_block case.value;
               })
             cases)
    | Connective { connective; left; right } ->
        Connective { connective; left = rewrite_block left; right = rewrite_block right }
  and rewrite_nested : Mir.rvalue -> Mir.rvalue = function
    | Specification (Quantified quantified) ->
        Specification
          (Quantified
             {
               quantified with
               matches = rewrite_block quantified.matches;
               body = rewrite_block quantified.body;
             })
    | other -> other
  in
  let value = rewrite_block formula.value in
  {
    formula =
      {
        formula with
        locals = Dynarray.to_array locals;
        parameters = formula.parameters @ List.map snd !added;
        value;
      };
    extras = List.map fst !added;
  }

let reads_a_parameter (formula : Mir.formula) =
  let reads = ref false in
  Mir.iter_formula_places
    (fun _ (place : Mir.place) ->
      match place.root with
      | Local local when List.mem local formula.parameters -> reads := true
      | Local _ | Constant _ | Literal _ -> ())
    formula;
  !reads

let rec list_subsets = function
  | [] -> [ [] ]
  | first :: rest ->
      let subsets = list_subsets rest in
      subsets @ List.map (fun subset -> first :: subset) subsets

let evaluate ~function_ ~base ~extras =
  let indexed = List.mapi (fun index charge -> (index, charge)) extras in
  let monomial_valued =
    List.filter_map
      (fun (index, charge) ->
        match Model.exact_value charge with Some _ -> None | None -> Some index)
      indexed
  in
  let apply chosen =
    Term.Call
      {
        function_;
        arguments =
          base
          @ List.map
              (fun (index, charge) ->
                match Model.exact_value charge with
                | Some value -> value
                | None -> if List.mem index chosen then Term.one else Term.zero)
              indexed;
        type_ = Types.Integer;
      }
  in
  List.fold_left
    (fun total subset ->
      let coefficient =
        List.fold_left
          (fun sum chosen ->
            let term = apply chosen in
            if (List.length subset - List.length chosen) mod 2 = 0 then Term.add sum term
            else Term.subtract sum term)
          Term.zero (list_subsets subset)
      in
      Model.plus total
        (Model.scale coefficient
           (List.fold_left
              (fun product index -> Model.multiply product (List.assoc index indexed))
              (Model.of_term Model.exact Term.one)
              subset)))
    Model.nothing (list_subsets monomial_valued)
