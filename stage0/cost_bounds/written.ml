type extra =
  | Result_value
  | Visited_value
  | Callee_cost_term of { metric : Language.Metric.t; callee : Mir.operand Mir.target }
  | Callback_cost_term of { metric : Language.Metric.t; function_value : Mir.operand }

type parameterized = { formula : Mir.formula; read_parameters : int list; extras : extra list }
type clause_function = { function_ : int; read_parameters : int list; extras : extra list }

let make_parameter_info origin type_ : Mir.local_info =
  { kind = Temporary; type_; origin; has_several_bindings = false; is_bound_from_a_local = false }

let classify_specification : Mir.rvalue -> extra option = function
  | Specification Result -> Some Result_value
  | Specification Visited -> Some Visited_value
  | Specification (Callee_cost { metric; callee }) -> Some (Callee_cost_term { metric; callee })
  | Specification (Applied { function_ = Callback_cost metric; arguments = [ function_value ]; _ })
    ->
      Some (Callback_cost_term { metric; function_value })
  | _ -> None

let map_values (formula : Mir.formula) transform =
  let rec map_block (block : Mir.block) : Mir.block =
    { block with statements = List.map map_statement block.statements }
  and map_statement (statement : Mir.statement) : Mir.statement =
    let kind : Mir.statement_kind =
      match statement.kind with
      | Basic (Assign { target = { root = Local local; projections = [] } as target; value }) ->
          Basic (Assign { target; value = transform local statement.origin (map_nested value) })
      | Choose { target; choice } -> Choose { target; choice = map_choice choice }
      | other -> other
    in
    { statement with kind }
  and map_choice : Mir.choice -> Mir.choice = function
    | Conditional { condition; then_; else_ } ->
        Conditional
          { condition = map_block condition; then_ = map_block then_; else_ = map_block else_ }
    | Cases cases ->
        Cases
          (List.map
             (fun (case : Mir.case) ->
               {
                 Mir.tests = map_block case.tests;
                 guard = Option.map map_block case.guard;
                 value = map_block case.value;
               })
             cases)
    | Connective { connective; left; right } ->
        Connective { connective; left = map_block left; right = map_block right }
  and map_nested : Mir.rvalue -> Mir.rvalue = function
    | Specification (Quantified quantified) ->
        Specification
          (Quantified
             {
               quantified with
               matches = map_block quantified.matches;
               body = map_block quantified.body;
             })
    | other -> other
  in
  map_block formula.value

let list_operand_integers (operands : Mir.operand list) =
  List.filter_map
    (function
      | Mir.Immediate { value = Integer value; _ } -> Some value
      | Immediate _ | Use _ | Borrow _ | Take _ -> None)
    operands

let list_rvalue_operands : Mir.rvalue -> Mir.operand list = function
  | Operand value | Not value | Convert { value; _ } | Copy value -> [ value ]
  | Operation { operands; _ } | Array operands -> operands
  | Compare { left; right; _ } | Specification (Identical (left, right)) -> [ left; right ]
  | Construct { fields; _ } -> List.map snd fields
  | Specification (Applied { arguments; _ } | Ghost_call { arguments; _ }) -> arguments
  | Specification (Ghost_sum { elements; _ } | Seed_total elements) -> [ elements ]
  | Specification (Map entries) -> List.concat_map (fun (key, value) -> [ key; value ]) entries
  | Specification (Quantified { range = Over_range { start; stop; _ }; _ }) -> [ start; stop ]
  | Is_variant _ | Lambda _ | Function_value _ | Value_parameter _
  | Specification
      ( Callee_cost _ | Result | Entry _ | Visited | Final_result | Ghost _
      | Quantified { range = Over_type _; _ } ) ->
      []

let list_statement_operands (statement : Mir.statement) =
  match statement.kind with
  | Basic (Assign { value; _ }) -> list_rvalue_operands value
  | Basic (Call { call; _ } | Lend { call; _ }) ->
      List.map (fun (argument : Mir.argument) -> argument.value) call.arguments
  | For { iteration = Range { start; stop; _ }; _ } -> [ start; stop ]
  | Jump (Return (Some returned)) -> [ returned ]
  | _ -> []

let list_integers (formula : Mir.formula) =
  let integers = ref (list_operand_integers (Option.to_list formula.value.value)) in
  Mir.iter_formula
    (fun statement ->
      integers := !integers @ list_operand_integers (list_statement_operands statement))
    formula;
  !integers

let list_code_integers (code : Mir.t) =
  let integers = ref [] in
  Mir.iter_run_code
    (fun statement ->
      integers := !integers @ list_operand_integers (list_statement_operands statement))
    code;
  !integers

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
  let value =
    map_values formula (fun local origin rvalue ->
        let type_ = (Dynarray.get locals local).type_ in
        let read parameter : Mir.rvalue =
          Operand (Use { place = { root = Local parameter; projections = [] }; type_; origin })
        in
        match (rvalue, classify_specification rvalue) with
        | _, Some extra -> read (parameter_for extra type_ origin)
        | Specification (Entry entered), None -> read entered
        | _, None -> rvalue)
  in
  let read_locals = ref [] in
  Mir.iter_formula_places
    (fun _ (place : Mir.place) ->
      match place.root with
      | Local local -> read_locals := local :: !read_locals
      | Constant _ | Literal _ -> ())
    { formula with value; lambdas = [||] };
  let read_parameters =
    List.filter_map
      (fun (position, parameter) -> if List.mem parameter !read_locals then Some position else None)
      (List.mapi (fun position parameter -> (position, parameter)) formula.parameters)
  in
  {
    formula =
      {
        formula with
        locals = Dynarray.to_array locals;
        parameters = List.map (List.nth formula.parameters) read_parameters @ List.map snd !added;
        value;
      };
    read_parameters;
    extras = List.map fst !added;
  }

let reads_a_parameter formula = (parameterize formula).read_parameters <> []

let rec list_subsets = function
  | [] -> [ [] ]
  | first :: rest ->
      let subsets = list_subsets rest in
      subsets @ List.map (fun subset -> first :: subset) subsets

let evaluate (defined : clause_function) ~base ~extras =
  let base = List.map (List.nth base) defined.read_parameters in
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
        function_ = defined.function_;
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

let substitute (formula : Mir.formula) replace =
  let is_complete = ref true in
  let value =
    map_values formula (fun _ origin rvalue ->
        match (rvalue, classify_specification rvalue) with
        | _, Some extra -> (
            match replace extra with
            | Some replacement -> replacement
            | None ->
                is_complete := false;
                rvalue)
        | Specification (Entry entered), None ->
            Operand
              (Use
                 {
                   place = { root = Local entered; projections = [] };
                   type_ = formula.locals.(entered).type_;
                   origin;
                 })
        | _, None -> rvalue)
  in
  if !is_complete then Some { formula with value } else None

let extend (formula : Mir.formula) ~type_ build =
  match formula.value.value with
  | None -> None
  | Some value ->
      let locals = Dynarray.of_array formula.locals in
      let statements = ref [] in
      let compute local_type rvalue : Mir.operand =
        let local = Dynarray.length locals in
        Dynarray.add_last locals (make_parameter_info formula.origin local_type);
        let target : Mir.place = { root = Local local; projections = [] } in
        statements :=
          !statements
          @ [
              ({ kind = Basic (Assign { target; value = rvalue }); origin = formula.origin }
                : Mir.statement);
            ];
        Use { place = target; type_ = local_type; origin = formula.origin }
      in
      let result = build ~compute value in
      Some
        {
          formula with
          locals = Dynarray.to_array locals;
          value = { statements = formula.value.statements @ !statements; value = Some result };
          type_;
        }
