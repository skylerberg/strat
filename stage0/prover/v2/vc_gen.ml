let build_obligation (theory : Theory.t) ~path ~facts (check : Vc.check) : Obligation.t option =
  let condition = Logic.conjunction (List.rev path) in
  let goal = Logic.( ==> ) condition check.goal in
  if (not check.is_proven_by_evaluation) && Logic.is_valid goal then None
  else
    let env = Theory.env theory in
    let raw_query : Logic.query =
      {
        declarations = Symbols.list_declarations (Theory.symbols theory);
        facts = Theory.list_axioms theory @ List.rev facts;
        goal;
      }
    in
    let pruned =
      Logic.declare_derived ~find_signature:Signatures.find_signature
        ~list_constructors:(Encoding.list_constructors env)
        (Logic.prune ~find_signature:Signatures.find_signature ~list_axioms:Signatures.list_axioms
           raw_query)
    in
    Some
      {
        obligation = check.obligation;
        instance = { builtins = []; condition = [] };
        location = check.location;
        cited = check.cited;
        fixes = check.fixes;
        query = pruned;
        has_untriggered_written_fact =
          Logic.has_untriggered_fact pruned ~is_counted:(Theory.is_written_quantifier theory);
        withheld =
          List.sort_uniq Path.compare
            (List.filter_map
               (function
                 | Logic.Function (symbol, _, _) -> Theory.find_withheld theory symbol
                 | Constant _ | Definition _ | Datatype _ -> None)
               pruned.declarations);
        refutation =
          (match check.goal with
          | Logic.Boolean false -> None
          | _ -> Some (Logic.( ==> ) condition (Logic.not_ check.goal)));
      }

let rec walk (theory : Theory.t) ~path ~facts ~obligations (block : Vc.block) :
    Logic.term list * Obligation.t list =
  let rec step path facts exported obligations = function
    | [] -> (List.rev exported, obligations)
    | Vc.Assume (Logic.Boolean true) :: rest -> step path facts exported obligations rest
    | Vc.Assume fact :: rest -> step path (fact :: facts) (fact :: exported) obligations rest
    | Vc.Guard (Logic.Boolean true) :: rest -> step path facts exported obligations rest
    | Vc.Guard condition :: rest ->
        step (condition :: path) facts (condition :: exported) obligations rest
    | Vc.Assert check :: rest ->
        let obligations =
          match build_obligation theory ~path ~facts check with
          | Some obligation -> obligation :: obligations
          | None -> obligations
        in
        step path facts exported obligations rest
    | Vc.Scope inner :: rest ->
        let _, obligations = walk theory ~path ~facts ~obligations inner in
        step path facts exported obligations rest
    | Vc.Branch arms :: rest ->
        let incoming_facts = facts in
        let facts, exported, obligations =
          List.fold_left
            (fun (facts, exported, obligations) ({ guard; body } : Vc.arm) ->
              let arm_assumes, obligations =
                walk theory ~path:(guard :: path) ~facts:incoming_facts ~obligations body
              in
              let guarded = List.map (fun fact -> Logic.( ==> ) guard fact) arm_assumes in
              (List.rev_append guarded facts, List.rev_append guarded exported, obligations))
            (facts, exported, obligations) arms
        in
        step path facts exported obligations rest
  in
  step path facts [] obligations block

let generate (theory : Theory.t) (block : Vc.block) =
  let _, obligations = walk theory ~path:[] ~facts:[] ~obligations:[] block in
  List.rev obligations
