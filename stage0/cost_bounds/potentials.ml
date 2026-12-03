exception Defined_through_itself of Types.ty

let origin_of (context : Context.t) = context.origin

let define_abstract (context : Context.t) ty ~upper =
  let origin = origin_of context in
  let parameter_types = [ ty ] in
  let compile = Term.compile ~origin ~parameter_types in
  let result = Term.Result Types.Integer in
  Ghosts.define context.ghosts ~parameter_types ~result_type:Types.Integer
    (Abstract
       {
         ensures =
           compile ~type_:Types.bool (Compare (Greater_equal, result, Term.zero))
           :: List.map
                (fun bound ->
                  compile ~type_:Types.bool (Compare (Less_equal, result, Term.at_least_zero bound)))
                (Option.to_list upper);
         witness = compile ~type_:Types.Integer Term.zero;
         reason = Generated { origin; check = Assertion };
       })

let define_sum (context : Context.t) ty terms =
  let origin = origin_of context in
  Ghosts.define context.ghosts ~parameter_types:[ ty ] ~result_type:Types.Integer
    (Defined (Term.compile ~origin ~parameter_types:[ ty ] ~type_:Types.Integer (Term.sum terms)))

let read_type_clauses (context : Context.t) path =
  match Mir.read_type_clauses context.lookups.mir path with
  | Some { form; _ } -> Some form
  | None -> None

let evaluate_clause (context : Context.t) ~path ~substitution (formula : Mir.formula) ~self =
  let written = Written.parameterize formula in
  let extras =
    List.map
      (function
        | Written.Callee_cost_term { metric; callee } ->
            Times.of_term context metric callee ~substitution
              ~provided:(fun _ _ -> None)
              ~function_value:(fun _ -> None)
        | Result_value | Visited_value | Callback_cost_term _ -> None)
      written.extras
  in
  if List.exists Option.is_none extras then None
  else
    let defined = Context.define_clause_function context ~path ~substitution formula in
    Some
      (Written.evaluate ~function_:defined.function_ ~base:[ self ]
         ~extras:(List.map Option.get extras))

let union_monomials lists = List.sort_uniq Model.compare_monomials (List.concat lists)

let rec measure_type (context : Context.t) ~visiting (ty : Types.ty) =
  if Types.is_view ty then []
  else
    let ty = Types.erase_views ty in
    match List.find_opt (fun (known, _) -> Types.equal known ty) context.potential_functions with
    | Some (_, measured) -> measured
    | None ->
        if List.exists (Types.equal ty) visiting then raise (Defined_through_itself ty);
        let measured =
          try compute context ~visiting:(ty :: visiting) ty
          with Defined_through_itself recursive when Types.equal recursive ty ->
            [ (Model.exact, define_abstract context ty ~upper:None) ]
        in
        context.potential_functions <- context.potential_functions @ [ (ty, measured) ];
        measured

and compute (context : Context.t) ~visiting (ty : Types.ty) =
  let interface = context.lookups.interface in
  let is_plain () = Interface.Impls.is_plain interface ~list_bounds:context.bounds ty in
  match ty with
  | Function _ | Never | Integer | Variable _ | Hole | Error _ -> []
  | Parameter _ | Projection _ ->
      if is_plain () then [] else [ (Model.exact, define_abstract context ty ~upper:None) ]
  | Named { path; arguments } -> (
      match (Well_known.find_builtin_type path, arguments) with
      | Some Storage, [ Type element ] ->
          measure_elements context ~visiting ty element ~has_slack:true
      | Some Array, [ Type element; Value _ ] ->
          measure_elements context ~visiting ty element ~has_slack:false
      | Some _, _ -> []
      | None, _ -> if is_plain () then [] else measure_named context ~visiting ty path arguments)

and measure_elements (context : Context.t) ~visiting ty element ~has_slack =
  let elements = measure_type context ~visiting element in
  let slack =
    let length operation =
      Term.Intrinsic
        {
          operation = Buffer operation;
          type_arguments = [ Type element ];
          arguments = [ Term.Parameter 0 ];
          type_ = Types.make_builtin UInt64;
        }
    in
    Term.at_least_zero
      (Term.subtract
         (Term.multiply (Term.integer 2) (length Storage_length))
         (length Storage_capacity))
  in
  let monomials =
    union_monomials [ List.map fst elements; (if has_slack then [ Model.exact ] else []) ]
  in
  List.map
    (fun monomial ->
      let summed =
        match
          List.find_opt (fun (known, _) -> Model.compare_monomials known monomial = 0) elements
        with
        | Some (_, function_) -> [ Term.Sum { function_; elements = Term.Parameter 0 } ]
        | None -> []
      in
      let own = if has_slack && Model.is_exact monomial then [ slack ] else [] in
      (monomial, define_sum context ty (own @ summed)))
    monomials

and measure_named (context : Context.t) ~visiting ty path arguments =
  let interface = context.lookups.interface in
  match Interface.Definition.find_interface interface path with
  | Some (Type_interface type_interface) -> (
      let substitution = Types.make_substitution type_interface.type_generics arguments in
      let clauses = read_type_clauses context path in
      let readable =
        Option.is_none
          (Interface.Definition.find_hidden_field_boundary interface
             ~from:(Path.locate_module context.definition)
             path)
      in
      if readable then
        measure_readable context ~visiting ty ~path ~substitution ~type_interface ~arguments
          ~clauses
      else
        let published =
          Option.bind clauses (fun (clauses : Mir.type_clauses) ->
              Option.bind clauses.potential_bound (fun bound ->
                  evaluate_clause context ~path ~substitution bound ~self:(Term.Parameter 0)))
        in
        match published with
        | Some bound ->
            List.map
              (fun (monomial, coefficient) ->
                (monomial, define_abstract context ty ~upper:(Some coefficient)))
              (Model.list_terms bound)
        | None -> [ (Model.exact, define_abstract context ty ~upper:None) ])
  | Some _ | None -> []

and measure_readable (context : Context.t) ~visiting ty ~path ~substitution ~type_interface
    ~arguments ~clauses =
  let own =
    match Option.bind clauses (fun (clauses : Mir.type_clauses) -> clauses.potential) with
    | Some potential -> (
        match evaluate_clause context ~path ~substitution potential ~self:(Term.Parameter 0) with
        | Some charge -> Model.list_terms charge
        | None ->
            [
              ( Model.exact,
                Term.Call
                  {
                    function_ = define_abstract context ty ~upper:None;
                    arguments = [ Term.Parameter 0 ];
                    type_ = Types.Integer;
                  } );
            ])
    | None -> []
  in
  let read_fields value fields =
    List.concat_map
      (fun (field : Types.field) ->
        List.map
          (fun (monomial, function_) ->
            (monomial, Term.Call { function_; arguments = [ value field ]; type_ = Types.Integer }))
          (measure_type context ~visiting field.field_type))
      fields
  in
  let parts =
    match type_interface.shape with
    | Record _ -> (
        match Types.instantiate_fields type_interface arguments with
        | Some fields ->
            read_fields
              (fun (field : Types.field) ->
                Term.Field
                  { value = Term.Parameter 0; field = field.field_name; type_ = field.field_type })
              fields
        | None -> [])
    | Sum _ -> (
        match Types.instantiate_variants type_interface arguments with
        | Some variants ->
            List.concat_map
              (fun (variant : Types.variant) ->
                List.map
                  (fun (monomial, term) ->
                    ( monomial,
                      Term.choose
                        ~condition:
                          (Term.Is_variant
                             { value = Term.Parameter 0; variant = variant.variant_name })
                        term Term.zero ))
                  (read_fields
                     (fun (field : Types.field) ->
                       Term.Variant_field
                         {
                           value = Term.Parameter 0;
                           variant = variant.variant_name;
                           field = field.field_name;
                           type_ = field.field_type;
                         })
                     (Option.value variant.fields ~default:[])))
              variants
        | None -> [])
    | Todo_type | Builtin_type _ -> []
  in
  let monomials = union_monomials [ List.map fst own; List.map fst parts ] in
  List.map
    (fun monomial ->
      let terms_of entries =
        List.filter_map
          (fun (known, term) ->
            if Model.compare_monomials known monomial = 0 then Some term else None)
          entries
      in
      (monomial, define_sum context ty (terms_of own @ terms_of parts)))
    monomials

let measure context ty = measure_type context ~visiting:[] ty

let potential_of context ty value =
  List.fold_left
    (fun total (monomial, function_) ->
      Model.plus total
        (Model.of_term monomial
           (Term.Call { function_; arguments = [ value ]; type_ = Types.Integer })))
    Model.nothing (measure context ty)

let holds_potential context ty = measure context ty <> []
