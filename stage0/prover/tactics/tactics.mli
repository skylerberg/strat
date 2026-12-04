type mode = Default | E_matching_only

type attempt = {
  query : Logic.query;
  mode : mode;
  step_limit : int;
  accepts_falsifiable : bool;
  accepts_incomplete : bool;
}

type plan = Proven | Subgoals of attempt list list

val plan_proof : step_limit:int -> Logic.query -> plan
val plan_refutation : step_limit:int -> Logic.query -> plan
