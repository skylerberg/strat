let variable name = Logic.Symbol.Variable { label = name; numbers = [] }

let rec build_shared_sum depth leaf =
  if depth = 0 then leaf
  else
    let half = build_shared_sum (depth - 1) leaf in
    Logic.add half half

let expect_size_limit_bug query =
  match Logic.show_query query with
  | _ -> Harness.fail "expected Compiler_bug.Bug for oversized query"
  | exception Compiler_bug.Bug bug ->
      if bug.stage <> "Prover" || not (String.includes ~affix:"2097152" bug.message) then
        Harness.fail "unexpected bug: %s" (Compiler_bug.to_string bug)

let () =
  Harness.test "normal queries render cleanly" (fun () ->
      let x = variable "x" in
      let query : Logic.query =
        {
          declarations = [ Logic.Constant (x, Logic.Int) ];
          facts = [ Logic.greater_equal (Logic.Symbol x) (Logic.int 0) ];
          goal = Logic.greater_equal (Logic.add (Logic.Symbol x) (Logic.int 1)) (Logic.int 1);
        }
      in
      let rendered = Logic.show_query query in
      if
        not
          (String.includes ~affix:"(declare-fun x0 () Int)\n" rendered
          && String.includes ~affix:"(check-sat)\n" rendered)
      then Harness.fail "unexpected rendered query:\n%s" rendered);
  Harness.test "exponential DAG in goal aborts at the 2 MB query limit" (fun () ->
      let x = variable "x" in
      let huge_sum = build_shared_sum 30 (Logic.Symbol x) in
      let query : Logic.query =
        {
          declarations = [ Logic.Constant (x, Logic.Int) ];
          facts = [];
          goal = Logic.equal huge_sum (Logic.int 0);
        }
      in
      expect_size_limit_bug query);
  Harness.test "exponential DAG in definition body aborts at the 2 MB query limit" (fun () ->
      let x = variable "x" in
      let helper = variable "helper" in
      let huge_body = build_shared_sum 30 (Logic.Symbol x) in
      let query : Logic.query =
        {
          declarations =
            [
              Logic.Definition
                {
                  symbol = helper;
                  parameters = [ (x, Logic.Int) ];
                  result = Logic.Int;
                  body = huge_body;
                };
            ];
          facts = [];
          goal = Logic.equal (Logic.Apply (helper, [ Logic.int 1 ])) (Logic.int 0);
        }
      in
      expect_size_limit_bug query);
  Harness.test "many small facts exceeding 2 MB abort at the query limit" (fun () ->
      let x = variable "x" in
      let wide_sum = build_shared_sum 8 (Logic.Symbol x) in
      let fact = Logic.greater_equal wide_sum (Logic.int 0) in
      let facts = List.init 3000 (fun _ -> fact) in
      let query : Logic.query =
        { declarations = [ Logic.Constant (x, Logic.Int) ]; facts; goal = Logic.Boolean true }
      in
      expect_size_limit_bug query);
  Harness.test "a comparison of two literals is the Boolean it evaluates to" (fun () ->
      let folded =
        [
          Logic.less (Logic.int 1) (Logic.int 2);
          Logic.less_equal (Logic.int 2) (Logic.int 2);
          Logic.not_ (Logic.greater (Logic.int 0) (Logic.int 1));
          Logic.greater_equal (Logic.int 0) (Logic.int (-1));
          Logic.not_ (Logic.equal (Logic.int 4) (Logic.int 5));
          Logic.not_ (Logic.equal (Logic.Boolean true) (Logic.Boolean false));
        ]
      in
      if List.exists (fun term -> term <> Logic.Boolean true) folded then
        Harness.fail "a comparison of literals stayed an operation: %s"
          (String.concat ", " (List.map Logic.show_term folded)));
  Harness.test "a truncated division by a positive literal tests only the dividend's sign"
    (fun () ->
      let x = Logic.Symbol (variable "x") in
      let divide dividend = Logic.Operation (Div, [ dividend; Logic.int 3 ]) in
      let expected =
        Logic.ite
          (Logic.greater_equal x (Logic.int 0))
          (divide x)
          (Logic.negate (divide (Logic.negate x)))
      in
      let actual = Logic.truncated_divide x (Logic.int 3) in
      if actual <> expected then Harness.fail "divided as %s" (Logic.show_term actual));
  Harness.test "alias chain and difference bounds discharge locally" (fun () ->
      let base = variable "base" in
      let alias = variable "alias" in
      let limit = variable "limit" in
      let query : Logic.query =
        {
          declarations =
            [
              Logic.Constant (base, Logic.Int);
              Logic.Constant (alias, Logic.Int);
              Logic.Constant (limit, Logic.Int);
            ];
          facts =
            [
              Logic.less_equal (Logic.int 0) (Logic.Symbol base);
              Logic.less (Logic.Symbol base) (Logic.Symbol limit);
              Logic.less_equal (Logic.Symbol limit) (Logic.int 100);
              Logic.equal (Logic.Symbol alias) (Logic.Symbol base);
            ];
          goal =
            Logic.( &&& )
              (Logic.less_equal (Logic.int 0) (Logic.add (Logic.Symbol alias) (Logic.int 1)))
              (Logic.less_equal (Logic.add (Logic.Symbol alias) (Logic.int 1)) (Logic.int 100));
        }
      in
      match Tactics.plan_proof ~step_limit:1_000_000 query with
      | Proven -> ()
      | Subgoals _ -> Harness.fail "expected local discharge");
  Harness.test "bv2nat of int2bv rewrites and discharges when value fits in width" (fun () ->
      let value = variable "value" in
      let query : Logic.query =
        {
          declarations = [ Logic.Constant (value, Logic.Int) ];
          facts =
            [
              Logic.less_equal (Logic.int 0) (Logic.Symbol value);
              Logic.less (Logic.Symbol value) (Logic.int 200);
            ];
          goal =
            Logic.less
              (Logic.Operation
                 (Bv2nat, [ Logic.Operation (Int2bv { width = 8 }, [ Logic.Symbol value ]) ]))
              (Logic.int 200);
        }
      in
      match Tactics.plan_proof ~step_limit:1_000_000 query with
      | Proven -> ()
      | Subgoals _ -> Harness.fail "expected bv2nat(int2bv) roundtrip to discharge");
  Harness.test "bv2nat of int2bv does not rewrite when upper bound exceeds width" (fun () ->
      let value = variable "value" in
      let query : Logic.query =
        {
          declarations = [ Logic.Constant (value, Logic.Int) ];
          facts =
            [
              Logic.less_equal (Logic.int 0) (Logic.Symbol value);
              Logic.less (Logic.Symbol value) (Logic.int 300);
            ];
          goal =
            Logic.equal
              (Logic.Operation
                 (Bv2nat, [ Logic.Operation (Int2bv { width = 8 }, [ Logic.Symbol value ]) ]))
              (Logic.Symbol value);
        }
      in
      match Tactics.plan_proof ~step_limit:1_000_000 query with
      | Proven -> Harness.fail "unsoundly discharged out-of-range int2bv roundtrip"
      | Subgoals _ -> ());
  Harness.test "linear definition expansion discharges derived lower bound" (fun () ->
      let first = variable "first" in
      let second = variable "second" in
      let third = variable "third" in
      let fourth = variable "fourth" in
      let query : Logic.query =
        {
          declarations =
            [
              Logic.Constant (first, Logic.Int);
              Logic.Constant (second, Logic.Int);
              Logic.Constant (third, Logic.Int);
              Logic.Constant (fourth, Logic.Int);
            ];
          facts =
            [
              Logic.less_equal (Logic.int 0) (Logic.Symbol first);
              Logic.less_equal (Logic.add (Logic.Symbol second) (Logic.int 5)) (Logic.Symbol third);
              Logic.equal (Logic.Symbol fourth)
                (Logic.add
                   (Logic.multiply (Logic.int 2) (Logic.Symbol first))
                   (Logic.subtract (Logic.Symbol third) (Logic.Symbol second)));
            ];
          goal = Logic.less_equal (Logic.int 5) (Logic.Symbol fourth);
        }
      in
      match Tactics.plan_proof ~step_limit:1_000_000 query with
      | Proven -> ()
      | Subgoals _ -> Harness.fail "expected expanded linear definition to discharge");
  Harness.test "falsifiable inequality is not discharged locally" (fun () ->
      let value = variable "value" in
      let query : Logic.query =
        {
          declarations = [ Logic.Constant (value, Logic.Int) ];
          facts =
            [
              Logic.less_equal (Logic.int 0) (Logic.Symbol value);
              Logic.less_equal (Logic.Symbol value) (Logic.int 10);
            ];
          goal = Logic.less (Logic.Symbol value) (Logic.int 10);
        }
      in
      match Tactics.plan_proof ~step_limit:1_000_000 query with
      | Proven -> Harness.fail "unsoundly discharged falsifiable inequality"
      | Subgoals goals when List.length goals = 1 -> ()
      | Subgoals goals -> Harness.fail "expected 1 subgoal, got %d" (List.length goals));
  Harness.test "refutation plan keeps full query and accepts falsifiable" (fun () ->
      let value = variable "value" in
      let query : Logic.query =
        {
          declarations = [ Logic.Constant (value, Logic.Int) ];
          facts = [ Logic.less_equal (Logic.int 0) (Logic.Symbol value) ];
          goal = Logic.less_equal (Logic.int 0) (Logic.Symbol value);
        }
      in
      match Tactics.plan_refutation ~step_limit:100_000 query with
      | Proven -> Harness.fail "refutation must not be discharged as proven"
      | Subgoals [ [ attempt ] ] when attempt.accepts_falsifiable && attempt.step_limit = 100_000 ->
          ()
      | Subgoals _ -> Harness.fail "unexpected refutation plan");
  Harness.test "conjunct splitting discharges linear conjuncts and keeps only bitvector conjunct"
    (fun () ->
      let cursor = variable "cursor" in
      let byte_value = variable "byte_value" in
      let masked =
        Logic.Operation
          ( Bv2nat,
            [
              Logic.Operation
                ( Bvand,
                  [
                    Logic.Operation (Int2bv { width = 8 }, [ Logic.Symbol byte_value ]);
                    Logic.Operation (Int2bv { width = 8 }, [ Logic.int 15 ]);
                  ] );
            ] )
      in
      let query : Logic.query =
        {
          declarations =
            [ Logic.Constant (cursor, Logic.Int); Logic.Constant (byte_value, Logic.Int) ];
          facts =
            [
              Logic.less_equal (Logic.int 0) (Logic.Symbol cursor);
              Logic.less_equal (Logic.int 0) (Logic.Symbol byte_value);
              Logic.less (Logic.Symbol byte_value) (Logic.int 256);
            ];
          goal =
            Logic.( &&& )
              (Logic.less_equal (Logic.int 0) (Logic.Symbol cursor))
              (Logic.less_equal masked (Logic.int 15));
        }
      in
      match Tactics.plan_proof ~step_limit:1_000_000 query with
      | Proven -> Harness.fail "expected bitvector conjunct to remain"
      | Subgoals goals when List.length goals = 1 -> ()
      | Subgoals goals -> Harness.fail "expected 1 remaining subgoal, got %d" (List.length goals));
  Harness.test "simple two-conjunct linear goal is not split into two Z3 queries" (fun () ->
      let first = variable "first" in
      let second = variable "second" in
      let query : Logic.query =
        {
          declarations = [ Logic.Constant (first, Logic.Int); Logic.Constant (second, Logic.Int) ];
          facts = [ Logic.less_equal (Logic.int 0) (Logic.Symbol first) ];
          goal =
            Logic.( &&& )
              (Logic.less_equal (Logic.int 1) (Logic.Symbol first))
              (Logic.less_equal (Logic.int 1) (Logic.Symbol second));
        }
      in
      match Tactics.plan_proof ~step_limit:1_000_000 query with
      | Proven -> Harness.fail "expected falsifiable goal to remain"
      | Subgoals goals when List.length goals = 1 -> ()
      | Subgoals goals -> Harness.fail "expected 1 unsplit subgoal, got %d" (List.length goals))
