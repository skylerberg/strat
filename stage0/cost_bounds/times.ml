let substitute_target substitution (target : Mir.operand Mir.target) : Mir.operand Mir.target =
  match target with
  | Function { path; instantiation } ->
      Function { path; instantiation = Types.substitute_instantiation substitution instantiation }
  | Trait_method { trait; name; self_type; instantiation; evidence } ->
      Trait_method
        {
          trait = Types.substitute_trait substitution trait;
          name;
          self_type = Types.substitute substitution self_type;
          instantiation = Types.substitute_instantiation substitution instantiation;
          evidence = Types.substitute_evidence substitution evidence;
        }
  | Intrinsic { operation; type_arguments } ->
      Intrinsic
        {
          operation;
          type_arguments = List.map (Types.substitute_argument substitution) type_arguments;
        }
  | Capability_method _ | Indirect _ -> target

let rec of_named_at ~evaluating (context : Context.t) (named : Callees.named) metric =
  let is_candidate (clause : Callees.clause) =
    clause.cost.resource = Metric metric && clause.cost.holds_when = []
  in
  match List.find_opt is_candidate named.clauses with
  | None -> None
  | Some clause -> (
      let formula =
        match clause.cost.bound with
        | Order_of formula | At_most formula | Exactly formula -> formula
      in
      if List.exists (Path.equal named.path) evaluating || Written.reads_a_parameter formula then
        None
      else
        let written = Written.parameterize { formula with parameters = [] } in
        let extras =
          List.map
            (function
              | Written.Callee_cost_term { metric; callee } ->
                  of_term_at ~evaluating:(named.path :: evaluating) context metric callee
                    ~substitution:clause.substitution
                    ~provided:(fun _ _ -> None)
                    ~function_value:(fun _ -> None)
              | Result_value | Visited_value | Callback_cost_term _ -> None)
            written.extras
        in
        if List.exists Option.is_none extras then None
        else
          let function_ =
            Ghosts.define context.ghosts
              ~parameter_types:
                (List.map
                   (fun local -> written.formula.locals.(local).Mir.type_)
                   written.formula.parameters)
              ~result_type:Types.Integer ~substitution:clause.substitution (Defined written.formula)
          in
          let value = Written.evaluate ~function_ ~base:[] ~extras:(List.map Option.get extras) in
          match clause.cost.bound with
          | Order_of _ ->
              Some
                (Model.plus
                   (Model.multiply_by_monomial
                      (Model.of_constant (Factor clause.owner))
                      (Model.map_coefficients Term.at_least_zero value))
                   (Model.of_term (Model.of_constant (Offset clause.owner)) Term.one))
          | At_most _ | Exactly _ -> Some value)

and of_term_at ~evaluating (context : Context.t) metric target ~substitution ~provided
    ~function_value =
  match Callees.resolve context.lookups (substitute_target substitution target) with
  | Named named -> of_named_at ~evaluating context named metric
  | Bound_method { self_type; method_ } ->
      Some
        (Model.of_term Model.exact
           (Term.counter (Context.find_atom context (Bound_method { self_type; method_; metric }))))
  | Provider_method { capability; name } -> (
      match provided capability name with
      | Some named -> of_named_at ~evaluating context named metric
      | None ->
          Some
            (Model.of_term Model.exact
               (Term.counter
                  (Context.find_atom context
                     (Provider_method { capability; method_ = name; metric })))))
  | Function_value operand -> function_value operand
  | By_fields _ -> None
  | Intrinsic _ -> Some Model.nothing

let of_named context named metric = of_named_at ~evaluating:[] context named metric

let of_term context metric target ~substitution ~provided ~function_value =
  of_term_at ~evaluating:[] context metric target ~substitution ~provided ~function_value
