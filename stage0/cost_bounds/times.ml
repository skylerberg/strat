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

let find_unconditional (named : Callees.named) metric =
  List.find_opt
    (fun (clause : Callees.clause) ->
      clause.cost.resource = Metric metric && clause.cost.holds_when = [])
    named.clauses

let rec of_named_at ~evaluating (context : Context.t) (named : Callees.named) metric =
  match find_unconditional named metric with
  | None -> None
  | Some clause -> (
      let formula =
        match clause.cost.bound with
        | Order_of formula | At_most formula | Exactly formula -> formula
      in
      if List.exists (Path.equal named.path) evaluating || Written.reads_a_parameter formula then
        None
      else
        let defined =
          Context.define_clause_function context ~path:clause.written_in
            ~substitution:clause.substitution formula
        in
        let extras =
          List.map
            (function
              | Written.Callee_cost_term { metric; callee } ->
                  of_term_at ~evaluating:(named.path :: evaluating) context metric callee
                    ~substitution:clause.substitution ~provided:(fun _ _ -> None)
              | Result_value | Visited_value | Callback_cost_term _ -> None)
            defined.extras
        in
        if List.exists Option.is_none extras then None
        else
          let value = Written.evaluate defined ~base:[] ~extras:(List.map Option.get extras) in
          match clause.cost.bound with
          | Order_of _ ->
              Some
                (Model.plus
                   (Model.multiply_by_monomial
                      (Model.of_constant (Factor clause.owner))
                      (Model.map_coefficients Term.at_least_zero value))
                   (Model.of_term (Model.of_constant (Offset clause.owner)) Term.one))
          | At_most _ | Exactly _ -> Some value)

and of_term_at ~evaluating (context : Context.t) metric target ~substitution ~provided =
  match Callees.resolve context.lookups (substitute_target substitution target) with
  | Named named -> of_named_at ~evaluating context named metric
  | Bound_method { self_type; declared } -> (
      match find_unconditional declared metric with
      | Some { cost = { bound = At_most _ | Exactly _; _ }; _ } ->
          of_named_at ~evaluating context declared metric
      | Some { cost = { bound = Order_of _; _ }; _ } | None ->
          Some
            (Model.of_term Model.exact
               (Term.counter
                  (Context.find_atom context
                     (Bound_method { self_type; method_ = declared.path; metric })))))
  | Provider_method { capability; name } -> (
      match provided capability name with
      | Some named -> of_named_at ~evaluating context named metric
      | None ->
          Some
            (Model.of_term Model.exact
               (Term.counter
                  (Context.find_atom context
                     (Provider_method { capability; method_ = name; metric })))))
  | Function_value _ -> None
  | By_fields { trait; name; self_type; _ } ->
      of_fields_at ~evaluating context metric ~trait ~name self_type
  | Intrinsic _ -> Some Model.nothing

and of_fields_at ~evaluating (context : Context.t) metric ~(trait : Types.trait_reference) ~name
    self_type =
  let step =
    match (metric : Language.Metric.t) with
    | Time -> Model.of_term Model.exact Term.one
    | Allocations | Allocated_bytes -> Model.nothing
  in
  match (Types.find_builtin self_type, self_type) with
  | Some builtin, _ -> if Language.Builtin_type.is_scalar builtin then Some step else None
  | None, Types.Named { path; arguments }
    when (not (List.exists (Path.equal path) evaluating))
         && Context.has_readable_fields context path -> (
      let evaluating = path :: evaluating in
      let of_field (field : Types.field) =
        of_term_at ~evaluating context metric
          (Trait_method
             {
               trait;
               name;
               self_type = field.field_type;
               instantiation = { type_arguments = []; capability_arguments = [] };
               evidence = Bound;
             })
          ~substitution:Types.no_substitution
          ~provided:(fun _ _ -> None)
      in
      let add_fields start fields =
        List.fold_left
          (fun total field ->
            Option.bind total (fun sum -> Option.map (Model.plus sum) (of_field field)))
          start fields
      in
      let has_written_defaults =
        Well_known.is Default trait.trait
        &&
        match Mir.read_defaults context.lookups.mir path with
        | Some { form = _ :: _; _ } -> true
        | Some { form = []; _ } | None -> false
      in
      match Interface.Definition.find_interface context.lookups.interface path with
      | _ when has_written_defaults -> None
      | Some (Type_interface ({ shape = Record _; _ } as type_interface)) ->
          Option.bind (Types.instantiate_fields type_interface arguments) (add_fields (Some step))
      | Some (Type_interface ({ shape = Sum _; _ } as type_interface)) ->
          let variant_start (variant : Types.variant) =
            match (variant.indirect && Well_known.is Copyable trait.trait, metric) with
            | false, _ | true, Time -> Some step
            | true, Allocations -> Some (Model.plus step (Model.of_term Model.exact Term.one))
            | true, Allocated_bytes -> None
          in
          Option.bind (Types.instantiate_variants type_interface arguments) (fun variants ->
              List.fold_left
                (fun widest (variant : Types.variant) ->
                  Option.bind widest (fun widest ->
                      Option.map (Model.maximum widest)
                        (add_fields (variant_start variant)
                           (Option.value variant.fields ~default:[]))))
                (Some step) variants)
      | Some _ | None -> None)
  | None, _ -> None

let of_named context named metric = of_named_at ~evaluating:[] context named metric

let of_term context metric target ~substitution ~provided =
  of_term_at ~evaluating:[] context metric target ~substitution ~provided
