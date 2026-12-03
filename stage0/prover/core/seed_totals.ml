let seed_count =
  let modulus = Z.of_string "2305843009213693951" in
  Logic.Integer (Z.mul modulus (Z.mul modulus modulus))

let is_seed_call = function
  | Logic.Apply ((Logic.Symbol.Function { callee; _ } | Limited { callee; _ }), []) ->
      Well_known.is Run_seed callee
  | _ -> false

let mentions_seed = Logic.exists_subterm is_seed_call

let rec reveal_seed term =
  Logic.map_bottom_up
    (function
      | Logic.Symbol (Logic.Symbol.Named_term named) as symbol ->
          let revealed = reveal_seed named in
          if mentions_seed revealed then revealed else symbol
      | other -> other)
    term

let total_over_seeds (symbolic_state : State.symbolic_state) bound =
  let total_path = Well_known.make_path Seed_total in
  let measure_type =
    match Contracts.read_signature symbolic_state.environment total_path with
    | Some { parameters = [ { type_ = Types.Function measure_type; _ } ]; _ } -> measure_type
    | Some _ | None -> Facts.raise_bug "`core.seed_total` takes no measure of a seed"
  in
  let seed_sort =
    match measure_type.inputs with
    | [ (_, seed_type) ] -> Encoding.sort_of seed_type
    | _ -> Facts.raise_bug "a measure of a seed takes one seed"
  in
  let parameter = Query.make_variable "parameter" ~numbers:[ 0 ] in
  let definition =
    Logic.map_bottom_up
      (fun term -> if is_seed_call term then Logic.Symbol parameter else term)
      bound
  in
  let measure_sort = Encoding.sort_of (Types.Function measure_type) in
  let measure =
    Facts.declare_value_symbol symbolic_state
      (Logic.Symbol.Lambda { sorts = [ seed_sort ]; definition })
      measure_sort
  in
  Facts.add_theorem symbolic_state ~because:(Defines measure)
    (Logic.forall
       ( [ (parameter, seed_sort) ],
         Logic.equal
           (Callbacks.apply_function measure_type measure [ Logic.Symbol parameter ])
           definition ));
  let total =
    Contract_axioms.declare_function symbolic_state.query ~path:total_path ~type_arguments:[]
      ~sorts:[ measure_sort ] ~result_type:Types.Integer
  in
  Logic.Apply (total, [ measure ])

type monomial = { coefficient : Z.t; factors : Logic.term list }

let negate_monomial monomial = { monomial with coefficient = Z.neg monomial.coefficient }

let multiply_monomials left right =
  { coefficient = Z.mul left.coefficient right.coefficient; factors = left.factors @ right.factors }

let rec expand_monomials (term : Logic.term) =
  match term with
  | Logic.Integer value -> [ { coefficient = value; factors = [] } ]
  | Operation (Add, operands) -> List.concat_map expand_monomials operands
  | Operation (Subtract, [ left; right ]) ->
      expand_monomials left @ List.map negate_monomial (expand_monomials right)
  | Operation (Negate, [ operand ]) -> List.map negate_monomial (expand_monomials operand)
  | Operation (Multiply, operands) ->
      List.fold_left
        (fun products operand ->
          List.concat_map
            (fun product -> List.map (multiply_monomials product) (expand_monomials operand))
            products)
        [ { coefficient = Z.one; factors = [] } ]
        operands
  | atom -> [ { coefficient = Z.one; factors = [ atom ] } ]

let read_total (symbolic_state : State.symbolic_state) value =
  List.fold_left
    (fun total { coefficient; factors } ->
      let seeded, constant = List.partition mentions_seed factors in
      let scale = List.fold_left Logic.multiply (Logic.Integer coefficient) constant in
      let averaged =
        match seeded with
        | [] -> seed_count
        | _ ->
            total_over_seeds symbolic_state
              (List.fold_left Logic.multiply (Logic.Integer Z.one) seeded)
      in
      Logic.add total (Logic.multiply scale averaged))
    (Logic.Integer Z.zero)
    (expand_monomials (reveal_seed value))
