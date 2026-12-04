type mode = Default | E_matching_only

type attempt = {
  query : Logic.query;
  mode : mode;
  step_limit : int;
  accepts_falsifiable : bool;
  accepts_incomplete : bool;
}

type plan = Proven | Subgoals of attempt list list

let has_heavy_theory term =
  Logic.exists_subterm
    (function
      | Logic.Forall _ | Logic.Exists _ | Logic.Bits _ -> true
      | Logic.Operation
          ( ( Int2bv _ | Bv2nat | Bvnot | Bvand | Bvor | Bvxor | Bvshl | Bvlshr | Bvashr | Bvsub
            | Concat | Extract _ | Fp | Fp_neg | Fp_add _ | Fp_sub _ | Fp_mul _ | Fp_div _
            | Fp_fma _ | Fp_sqrt _ | Fp_round_to_integral _ | Fp_eq | Fp_lt | Fp_leq | Fp_is_nan
            | To_fp _ | Fp_to_sbv _ | Fp_to_ubv _ | Power ),
            _ ) ->
          true
      | _ -> false)
    term

let should_split_conjuncts (query : Logic.query) conjuncts =
  List.length conjuncts >= 3
  || has_heavy_theory query.goal
  || List.exists has_heavy_theory query.facts

let plan_subgoal_attempts ~step_limit (query : Logic.query) =
  let has_quantified = List.exists Logic.has_quantifier query.facts in
  let initial =
    {
      query;
      mode = Default;
      step_limit;
      accepts_falsifiable = true;
      accepts_incomplete = not has_quantified;
    }
  in
  if not has_quantified then [ initial ]
  else
    [
      initial;
      {
        query = Logic.remove_quantified_facts query;
        mode = Default;
        step_limit;
        accepts_falsifiable = false;
        accepts_incomplete = false;
      };
      {
        query;
        mode = E_matching_only;
        step_limit;
        accepts_falsifiable = false;
        accepts_incomplete = false;
      };
    ]

let plan_proof ~step_limit query =
  match Simplify.simplify_for_proof query with
  | Discharged -> Proven
  | Remaining simplified -> (
      let conjuncts = Logic.list_conjunct_queries simplified in
      if conjuncts = [] || not (should_split_conjuncts simplified conjuncts) then
        Subgoals [ plan_subgoal_attempts ~step_limit simplified ]
      else
        let remaining_goals =
          List.filter_map
            (fun conjunct ->
              match Simplify.simplify_for_proof conjunct with
              | Discharged -> None
              | Remaining remaining_conjunct ->
                  Some (plan_subgoal_attempts ~step_limit remaining_conjunct))
            conjuncts
        in
        match remaining_goals with [] -> Proven | goals -> Subgoals goals)

let plan_refutation ~step_limit query =
  Subgoals
    [
      [
        { query; mode = Default; step_limit; accepts_falsifiable = true; accepts_incomplete = true };
      ];
    ]
