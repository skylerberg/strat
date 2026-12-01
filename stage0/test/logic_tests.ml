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

let make_datatype ty variants =
  Logic.Datatype
    ( ty,
      List.map
        (fun variant -> (Logic.Symbol.Constructor { type_ = ty; variant = Some variant }, []))
        variants )

let () =
  Harness.test "a goal is split by the constructors of its constant with the most of them"
    (fun () ->
      let ordering = Types.make_builtin Language.Builtin_type.Int8
      and path = Types.make_builtin Language.Builtin_type.UInt8 in
      let order = variable "order" and first = variable "first" and second = variable "second" in
      let query : Logic.query =
        {
          declarations =
            [
              make_datatype ordering [ "Less"; "Equal"; "Greater" ];
              make_datatype path [ "Top"; "Method"; "Impl"; "Test" ];
              Logic.Constant (order, Logic.Type_sort ordering);
              Logic.Constant (first, Logic.Type_sort path);
              Logic.Constant (second, Logic.Type_sort path);
            ];
          facts = [];
          goal =
            Logic.equal
              (Logic.equal (Logic.Symbol order) (Logic.Symbol order))
              (Logic.equal (Logic.Symbol first) (Logic.Symbol second));
        }
      in
      let cases = Logic.list_constructor_case_queries query in
      let splits_first (case : Logic.query) =
        match case.goal with
        | Logic.Operation (Implies, [ Logic.Is (_, Logic.Symbol name); _ ]) -> name = first
        | _ -> false
      in
      if List.length cases <> 4 || not (List.for_all splits_first cases) then
        Harness.fail "expected four cases on `first`, got %d" (List.length cases));
  Harness.test "a goal is split by a constant that only a fact names" (fun () ->
      let ordering = Types.make_builtin Language.Builtin_type.Int8
      and path = Types.make_builtin Language.Builtin_type.UInt8 in
      let order = variable "order" and first = variable "first" and compare = variable "compare" in
      let query : Logic.query =
        {
          declarations =
            [
              make_datatype ordering [ "Less"; "Equal"; "Greater" ];
              make_datatype path [ "Top"; "Method"; "Impl"; "Test" ];
              Logic.Constant (order, Logic.Type_sort ordering);
              Logic.Constant (first, Logic.Type_sort path);
              Logic.Function (compare, [ Logic.Type_sort path ], Logic.Type_sort ordering);
            ];
          facts =
            [ Logic.equal (Logic.Symbol order) (Logic.Apply (compare, [ Logic.Symbol first ])) ];
          goal = Logic.equal (Logic.Symbol order) (Logic.Symbol order);
        }
      in
      let cases = Logic.list_constructor_case_queries query in
      if List.length cases <> 4 then
        Harness.fail "expected four cases on `first`, got %d" (List.length cases));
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
      expect_size_limit_bug query)
