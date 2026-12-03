let find_coefficient charge monomial =
  match
    List.find_opt
      (fun (known, _) -> Model.compare_monomials known monomial = 0)
      (Model.list_terms charge)
  with
  | Some (_, term) -> term
  | None -> Term.zero

let instrument_type (lookups : Context.lookups) ~path =
  match
    ( Mir.read_type_clauses lookups.mir path,
      Interface.Definition.find_interface lookups.interface path )
  with
  | ( Some { form = { potential = Some potential; potential_bound; _ }; _ },
      Some (Type_interface type_interface) ) ->
      let origin = potential.origin in
      let self_type =
        Types.Named { path; arguments = Types.list_generic_arguments type_interface.type_generics }
      in
      let self : Mir.local_info =
        {
          kind = Source { local = Self; mode = Read; is_var = false; is_binding = false };
          type_ = self_type;
          origin;
          has_several_bindings = false;
          is_bound_from_a_local = false;
        }
      in
      let body : Mir.body =
        {
          parameters = [ 0 ];
          captures = [];
          locals = [| self |];
          code = { statements = []; value = None };
          is_functional = false;
          value_type = None;
          modifies = [];
        }
      in
      let code : Mir.t = { body; lambdas = [||]; ghosts = [||]; ghost_functions = [||] } in
      let ghosts = Ghosts.create code in
      let context = Context.create lookups ~definition:path ~ghosts ~origin in
      let arguments : Mir.operand list =
        [ Use { place = { root = Local 0; projections = [] }; type_ = self_type; origin } ]
      in
      let whole = Potentials.potential_of context self_type (Term.Parameter 0) in
      let nonnegative =
        List.map
          (fun (_, coefficient) ->
            Ghosts.assert_ ~origin ~check:Negative_potential ~holds_when:[] ~arguments
              (Term.Compare (Greater_equal, coefficient, Term.zero)))
          (Model.list_terms whole)
      in
      let covered =
        match potential_bound with
        | None -> []
        | Some bound -> (
            let origin = bound.origin in
            match
              Potentials.evaluate_clause context ~path ~substitution:Types.no_substitution bound
                ~self:(Term.Parameter 0)
            with
            | Some published ->
                let monomials =
                  List.sort_uniq Model.compare_monomials
                    (List.map fst (Model.list_terms whole)
                    @ List.map fst (Model.list_terms published))
                in
                List.map
                  (fun monomial ->
                    Ghosts.assert_ ~origin ~check:Published_bound_below_potential ~holds_when:[]
                      ~arguments
                      (Term.Compare
                         ( Greater_equal,
                           find_coefficient published monomial,
                           find_coefficient whole monomial )))
                  monomials
            | None ->
                [
                  Ghosts.assert_ ~origin ~check:Callee_cost_undefined ~holds_when:[] ~arguments:[]
                    (Term.Boolean false);
                ])
      in
      Some
        (Ghosts.finish ghosts
           {
             code with
             body =
               {
                 body with
                 code = { statements = context.entry @ nonnegative @ covered; value = None };
               };
           })
  | _ -> None
