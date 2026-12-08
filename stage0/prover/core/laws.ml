let list_laws (environment : State.environment) trait =
  match environment.lookups.interface.find_key trait with
  | Some key ->
      let source = Contracts.read_source_at_key environment.lookups key in
      List.map
        (fun (law : Prover_tree.law) -> (source, law))
        (environment.lookups.mir.read_contract_part key).laws
  | None -> []

let list_law_parameter_types ~substitution (law : Prover_tree.law) =
  List.map (fun (_, type_) -> Types.substitute_erased substitution type_) law.parameters

let bind_law_parameters symbolic_state source ~substitution (law : Prover_tree.law) terms =
  let types = list_law_parameter_types ~substitution law in
  let locals, types =
    List.fold_left2
      (fun (locals, types_) ((local, _), ty) term ->
        (Locals.add (Core_local local) term locals, Locals.add (Core_local local) ty types_))
      (Locals.empty, Locals.empty)
      (List.combine law.parameters types)
      terms
  in
  State.make_clause_state symbolic_state source ~locals ~types ~substitution

let bound_law_parameters (symbolic_state : State.symbolic_state) symbols types ~below =
  match below with
  | None -> Some (Logic.Boolean true)
  | Some bound ->
      let environment = symbolic_state.environment in
      let compared =
        List.map2
          (fun symbol ty ->
            match
              Size_change.classify_holding environment.lookups.interface
                ~heads:environment.inductive_heads ty
            with
            | Whole | Within ->
                Some
                  (Logic.less
                     (Models.rank environment symbolic_state.query (Types.erase_views ty)
                        (Logic.Symbol symbol))
                     bound)
            | Out_of_reach _ -> None
            | Absent | Consumed -> Some (Logic.Boolean true))
          symbols types
      in
      if List.mem None compared then None
      else Some (Logic.conjunction (List.filter_map Fun.id compared))

let assuming_law = Private_state.make_key (fun () -> ref false)
let is_assuming_law query = !(Query.read_private_state query assuming_law)

let run_assuming_law query run =
  let flag = Query.read_private_state query assuming_law in
  let previous = !flag in
  flag := true;
  Fun.protect ~finally:(fun () -> flag := previous) run

let is_congruence_tautology symbols premise holds =
  let rec apply_equalities term = function
    | [] -> term
    | Logic.Operation (Equal, [ Logic.Symbol left; Logic.Symbol right ]) :: rest
      when List.mem left symbols && List.mem right symbols && left <> right ->
        let replace = Logic.substitute [ (right, Logic.Symbol left) ] in
        apply_equalities (replace term) (List.map replace rest)
    | _ :: rest -> apply_equalities term rest
  in
  match apply_equalities holds (Logic.list_conjuncts premise) with
  | Logic.Boolean true -> true
  | Logic.Operation (Equal, [ left; right ]) -> left = right
  | _ -> false

let make_law_fact ?below (symbolic_state : State.symbolic_state) source ~substitution
    (law : Prover_tree.law) =
  let types = list_law_parameter_types ~substitution law in
  if List.exists (fun ty -> Types.is_error ty) types then None
  else begin
    let number = Query.take_fresh_number symbolic_state.query in
    let symbols =
      List.mapi
        (fun index _ -> Logic.Symbol.Variable { label = "law"; numbers = [ number; index ] })
        types
    in
    run_assuming_law symbolic_state.query (fun () ->
        fst
          (Facts.run_in_axiom_scope symbolic_state symbols (fun outside ->
               let inside =
                 bind_law_parameters outside source ~substitution law
                   (List.map (fun symbol -> Logic.Symbol symbol) symbols)
               in
               Option.bind (bound_law_parameters outside symbols types ~below) (fun smaller ->
                   let premise =
                     Logic.conjunction
                       (List.map
                          (fun clause -> snd (Validity.read_specification inside clause))
                          law.requires)
                   in
                   let valid =
                     Logic.conjunction
                       (List.map2
                          (fun symbol ty ->
                            Logic.( &&& )
                              (Encoding.make_in_range ty (Logic.Symbol symbol))
                              (Validity.make_validity inside ~assuming:true
                                 ~includes_part_predicates:true ty (Logic.Symbol symbol)))
                          symbols types)
                   in
                   let _, holds = Validity.read_specification inside law.states in
                   if is_congruence_tautology symbols premise holds then None
                   else
                     Some
                       (Logic.forall
                          ( List.map2 (fun symbol ty -> (symbol, Encoding.sort_of ty)) symbols types,
                            Logic.( ==> ) (Logic.conjunction [ valid; smaller; premise ]) holds ))))))
  end

let list_applied_functions term =
  let applied = ref [] in
  Logic.iter_subterms
    (fun ~bound:_ -> function
      | Logic.Apply ((Logic.Symbol.Function _ as symbol), _) -> applied := symbol :: !applied
      | _ -> ())
    term;
  List.rev !applied

let list_group_functions (environment : State.environment) fact =
  List.sort_uniq compare
    (List.filter
       (fun (symbol : Logic.symbol) ->
         match symbol with
         | Function { callee; _ } ->
             List.exists (Path.equal callee) (environment.lookups.list_proof_group environment.node)
         | _ -> false)
       (list_applied_functions fact))

let make_law_facts ?below (symbolic_state : State.symbolic_state) source ~substitution law =
  match
    Contract_axioms.run_limiting symbolic_state.query [] (fun () ->
        make_law_fact ?below symbolic_state source ~substitution law)
  with
  | Some fact_ when Option.is_some below -> (
      match list_group_functions symbolic_state.environment fact_ with
      | [] -> [ fact_ ]
      | functions ->
          Option.to_list
            (Contract_axioms.run_limiting symbolic_state.query functions (fun () ->
                 make_law_fact ?below symbolic_state source ~substitution law)))
  | Some fact_ -> [ fact_ ]
  | None -> []

let list_mentioned_trait_methods (trait : Path.t) (law : Prover_tree.law) =
  let methods = ref [] in
  let visit (formula : Prover_tree.formula) =
    Prover_tree.iter_formula
      (fun statement ->
        Option.iter
          (fun (callee : Mir.callee) ->
            match callee.target with
            | Trait_method { trait = target_trait; name; _ }
              when Path.equal target_trait.trait trait ->
                methods := name :: !methods
            | Function { path = Path.Method { owner; name }; _ } when Path.equal owner trait ->
                methods := name :: !methods
            | _ -> ())
          (Prover_tree.find_callee statement))
      formula
  in
  List.iter visit law.requires;
  visit law.states;
  !methods

let is_relevant_law trait ~method_name (law : Prover_tree.law) =
  match list_mentioned_trait_methods trait law with
  | [] -> true
  | methods -> List.mem method_name methods

let is_relevant_supertrait_law trait (law : Prover_tree.law) =
  list_mentioned_trait_methods trait law = []

type law_assumption = Unbounded | Smaller_values of Logic.term | Unavailable

let classify_law_assumption (symbolic_state : State.symbolic_state)
    (required : Types.trait_reference) (ty : Types.ty) =
  let environment = symbolic_state.environment in
  let impls, assumptions =
    Call_edges.list_impls_of_bounds environment.lookups.interface [ (ty, required) ]
  in
  if
    not
      (environment.proven_laws = Some (required, ty)
      || List.exists (Cycles.is_in_proof_cycle environment) impls)
  then Unbounded
  else
    match Termination.read_induction_bound symbolic_state with
    | Some bound
      when not
             (Termination.makes_inductive_values environment ~generics:[]
                ~substitution:Types.no_substitution assumptions) ->
        Smaller_values bound
    | Some _ | None -> Unavailable

let can_assume_laws (symbolic_state : State.symbolic_state) (trait : Types.trait_reference)
    (ty : Types.ty) =
  list_laws symbolic_state.environment trait.trait <> []
  && classify_law_assumption symbolic_state trait ty <> Unavailable

let assume_laws (symbolic_state : State.symbolic_state) (trait : Types.trait_reference)
    (ty : Types.ty) ~method_name =
  let environment = symbolic_state.environment in
  List.iter
    (fun (required : Types.trait_reference) ->
      let impl = Option.map fst (Encoding.find_impl environment required ty) in
      let assumption = classify_law_assumption symbolic_state required ty in
      let is_direct = Path.equal required.trait trait.trait in
      let assume_law (source, (law : Prover_tree.law)) =
        if
          if is_direct then is_relevant_law required.trait ~method_name law
          else is_relevant_supertrait_law required.trait law
        then
          let assume key ?below () =
            Facts.run_once_at_top_level symbolic_state key @@ fun top_level ->
            let substitution = Contracts.make_trait_substitution environment.lookups required ty in
            match make_law_facts ?below top_level source ~substitution law with
            | [] -> ()
            | facts ->
                Option.iter
                  (fun impl ->
                    List.iter (Query.add_hole top_level.query)
                      (Contracts.list_law_holes environment.lookups impl law.name))
                  impl;
                List.iter
                  (Query.add_theorem top_level.query
                     ~because:(match impl with Some impl -> Proven_by impl | None -> Hypothesis))
                  facts
          in
          match assumption with
          | Unbounded -> assume (Law_of (required, ty, law.name)) ()
          | Smaller_values bound ->
              assume (Law_of_smaller_values (required, ty, law.name)) ~below:bound ()
          | Unavailable -> ()
      in
      List.iter assume_law (list_laws environment required.trait))
    (Interface.Properties.list_bound_closure environment.lookups.interface ~self:ty trait)
