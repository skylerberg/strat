let make_lookups text : Call_edges.lookups =
  let database = Support.make_database (Support.setup [ ("app.main", text) ]) in
  let file = Support.parse_file "app.main" in
  (match
     Support.list_codes
       (Database.For_testing.list_diagnostics Database.For_testing.fragment_checkers database file)
   with
  | [] -> ()
  | codes -> Harness.fail "the program has diagnostics: %s" (String.concat ", " codes));
  {
    interface = Database.make_interface_lookups database;
    mir = Database.For_testing.make_tree_lookups database;
  }

let top_path name = Support.make_top_path "app.main" name
let named_type ?(arguments = []) name : Types.ty = Named { path = top_path name; arguments }

let list_of element : Types.ty =
  Named { path = Well_known.make_path List; arguments = [ Type element ] }

let option_of element : Types.ty =
  Named { path = Well_known.make_path Option; arguments = [ Type element ] }

let view_of inner : Types.ty = Types.make_view inner

let function_type parameters return_type : Types.ty =
  Function
    {
      parameters = List.map (fun ty -> (Language.Mode.Read, ty)) parameters;
      return_type;
      uses = Types.no_capabilities;
      costs = [];
      modifies = [];
      views = None;
      may_modify_captures = false;
    }

let show_occurrence : Size_change.occurrence -> string = function
  | Absent -> "Absent"
  | Whole -> "Whole"
  | Within -> "Within"
  | Consumed -> "Consumed"
  | Out_of_reach ty -> "Out_of_reach(" ^ Types.show ty ^ ")"

let expect_occurrence ~expected (actual : Size_change.occurrence) label =
  let matches =
    match (expected, actual) with
    | `Absent, Size_change.Absent -> true
    | `Whole, Whole -> true
    | `Within, Within -> true
    | `Consumed, Consumed -> true
    | `Out_of_reach, Out_of_reach _ -> true
    | _ -> false
  in
  if not matches then Harness.fail "%s: got %s" label (show_occurrence actual)

let decide_program text names =
  let lookups = make_lookups text in
  let paths = List.map top_path names in
  Size_change.decide (List.map (fun path -> (path, Size_change.summarize lookups path)) paths)

let expect_terminates text names =
  List.iter
    (fun (path, (verdict : Size_change.verdict)) ->
      if verdict.calls_without_decrease <> [] then
        Harness.fail "%s has %d calls without decrease" (Path.show path)
          (List.length verdict.calls_without_decrease))
    (decide_program text names)

let expect_fails_termination text names =
  let failing =
    List.concat_map
      (fun (_, (verdict : Size_change.verdict)) -> verdict.calls_without_decrease)
      (decide_program text names)
  in
  if failing = [] then Harness.fail "expected size-change termination to fail"

let () =
  Harness.test "classify_holding distinguishes Whole, Absent, Within, Consumed, and Out_of_reach"
    (fun () ->
      let text =
        "type Target(value: Int64)\n\
         type Unrelated(flag: Bool)\n\
         type RecordHolder(target: Target)\n\
         type SumHolder = Empty | Carry(target: Target)\n\
         type Wrapper[Element](inner: Element)\n\
         type Consumer(callback: fn(Target) -> Int64)\n\
         type Producer(make: fn() -> Target)\n\
         type BothDirections(transform: fn(Target) -> Target)\n\
         type ListProducer(make: fn(Int64) -> List[Target])\n\
         type WithinAndConsumed(target: Target, callback: fn(Target) -> Int64)\n\
         type WithinAndOut(target: Target, make: fn() -> Target)\n\
         type ConsumedAndOut(callback: fn(Target) -> Int64, make: fn() -> Target)\n"
      in
      let lookups = make_lookups text in
      let interface = lookups.interface in
      let heads = [ top_path "Target" ] in
      let target = named_type "Target" in
      let classify ty = Size_change.classify_holding interface ~heads ty in
      expect_occurrence ~expected:`Whole (classify target) "direct target";
      expect_occurrence ~expected:`Whole (classify (view_of target)) "view of target";
      expect_occurrence ~expected:`Absent (classify (Types.make_builtin Int64)) "primitive";
      expect_occurrence ~expected:`Absent (classify (named_type "Unrelated")) "unrelated record";
      expect_occurrence ~expected:`Absent
        (classify (Parameter { owner = top_path "Wrapper"; name = "Element" }))
        "type parameter";
      expect_occurrence ~expected:`Within (classify (named_type "RecordHolder")) "record field";
      expect_occurrence ~expected:`Within (classify (named_type "SumHolder")) "sum variant";
      expect_occurrence ~expected:`Within (classify (list_of target)) "List[Target]";
      expect_occurrence ~expected:`Within (classify (option_of target)) "Option[Target]";
      expect_occurrence ~expected:`Within (classify (view_of (list_of target))) "view List[Target]";
      expect_occurrence ~expected:`Within
        (classify (named_type ~arguments:[ Type (list_of target) ] "Wrapper"))
        "Wrapper[List[Target]]";
      expect_occurrence ~expected:`Consumed
        (classify (function_type [ target ] (Types.make_builtin Int64)))
        "fn(Target) -> Int64";
      expect_occurrence ~expected:`Consumed
        (classify (named_type "Consumer"))
        "record with consumer";
      expect_occurrence ~expected:`Out_of_reach
        (classify (function_type [] target))
        "fn() -> Target";
      expect_occurrence ~expected:`Out_of_reach
        (classify (named_type "Producer"))
        "record with producer";
      expect_occurrence ~expected:`Out_of_reach
        (classify (named_type "BothDirections"))
        "fn(Target) -> Target";
      expect_occurrence ~expected:`Out_of_reach
        (classify (named_type "ListProducer"))
        "fn(Int64) -> List[Target]";
      expect_occurrence ~expected:`Within
        (classify (named_type "WithinAndConsumed"))
        "Within dominates Consumed";
      expect_occurrence ~expected:`Out_of_reach
        (classify (named_type "WithinAndOut"))
        "Out_of_reach dominates Within";
      expect_occurrence ~expected:`Out_of_reach
        (classify (named_type "ConsumedAndOut"))
        "Out_of_reach dominates Consumed";
      expect_occurrence ~expected:`Out_of_reach
        (classify
           (Projection
              {
                base = target;
                trait =
                  { trait = Well_known.make_path Iterable; trait_arguments = []; associated = [] };
                name = "Element";
              }))
        "associated type projection");
  Harness.test "classify_holding propagates Within, Consumed, and Out_of_reach across cycles"
    (fun () ->
      let text =
        "type Target(value: Int64)\n\
         type CycleWithinA(next: List[CycleWithinB])\n\
         type CycleWithinB(back: List[CycleWithinA], target: Target)\n\
         type CycleConsumedA(next: List[CycleConsumedB])\n\
         type CycleConsumedB(back: List[CycleConsumedA], consume: fn(Target) -> Int64)\n\
         type CycleOutA(next: List[CycleOutB], make: fn() -> Target)\n\
         type CycleOutB(back: List[CycleOutA])\n\
         type CycleAbsentA(next: List[CycleAbsentB])\n\
         type CycleAbsentB(back: List[CycleAbsentA], count: Int64)\n"
      in
      let lookups = make_lookups text in
      let interface = lookups.interface in
      let heads = [ top_path "Target" ] in
      let classify name = Size_change.classify_holding interface ~heads (named_type name) in
      expect_occurrence ~expected:`Within (classify "CycleWithinA") "cycle reaching Within";
      expect_occurrence ~expected:`Within (classify "CycleWithinB") "cycle entry with Within";
      expect_occurrence ~expected:`Consumed (classify "CycleConsumedA") "cycle reaching Consumed";
      expect_occurrence ~expected:`Consumed (classify "CycleConsumedB") "cycle entry with Consumed";
      expect_occurrence ~expected:`Out_of_reach (classify "CycleOutA") "cycle with Out_of_reach";
      expect_occurrence ~expected:`Out_of_reach (classify "CycleOutB")
        "cycle reaching Out_of_reach through back-edge";
      expect_occurrence ~expected:`Absent (classify "CycleAbsentA") "cycle without target";
      expect_occurrence ~expected:`Absent (classify "CycleAbsentB") "cycle without target");
  Harness.test "classify_holding cannot decide a type that holds itself with other arguments"
    (fun () ->
      let text =
        "type Target(value: Int64)\n\
         type Box[Element] =\n\
        \  | Empty\n\
        \  | Item(value: Element)\n\
        \  | indirect Holder(inner: Box[Target])\n"
      in
      let lookups = make_lookups text in
      let heads = [ top_path "Target" ] in
      expect_occurrence ~expected:`Out_of_reach
        (Size_change.classify_holding lookups.interface ~heads
           (named_type ~arguments:[ Type (Types.make_builtin Int64) ] "Box"))
        "Box[Int64], which holds a Box[Target]");
  Harness.test "classify_holding stays linear on dense mutually recursive diamond type graphs"
    (fun () ->
      let buffer = Buffer.create 2048 in
      let count = 12 in
      for index = 0 to count - 1 do
        let next_one = (index + 1) mod count in
        let next_two = (index + 2) mod count in
        let next_three = (index + 3) mod count in
        Buffer.add_string buffer
          (Printf.sprintf "type Node%d(a: List[Node%d], b: List[Node%d], c: List[Node%d])\n" index
             next_one next_two next_three)
      done;
      Buffer.add_string buffer
        "type Wrapper1(x: Node0, y: Node1, z: Node2)\n\
         type Wrapper2(x: Node3, y: Node4, z: Node5)\n\
         type Wrapper3(x: Node6, y: Node7, z: Node8)\n\
         type Wrapper4(x: Node9, y: Node10, z: Node11)\n\
         type Root(w1: Wrapper1, w2: Wrapper2, w3: Wrapper3, w4: Wrapper4)\n";
      let lookups = make_lookups (Buffer.contents buffer) in
      let start = Unix.gettimeofday () in
      let root = named_type "Root" in
      let node0 = named_type "Node0" in
      let root_holds_self = Size_change.holds_itself lookups.interface root in
      let node_holds_self = Size_change.holds_itself lookups.interface node0 in
      let occurrence =
        Size_change.classify_holding lookups.interface
          ~heads:[ top_path "Root" ]
          (named_type "Wrapper1")
      in
      let elapsed = Unix.gettimeofday () -. start in
      if root_holds_self then Harness.fail "Root does not hold itself";
      if not node_holds_self then Harness.fail "Node0 holds itself through the cycle";
      expect_occurrence ~expected:`Absent occurrence "Wrapper1 does not hold Root";
      if elapsed > 0.5 then Harness.fail "classify_holding took %.3f s on a 17-node graph" elapsed);
  Harness.test "holds_itself detects direct, indirect, mutual, and wrapper self-containment"
    (fun () ->
      let text =
        "type Flat(x: Int64, y: Bool)\n\
         type Expr = Lit(value: Int64) | indirect Invert(inner: Expr)\n\
         type NodeTree(children: List[NodeTree])\n\
         type MutualA(b: List[MutualB])\n\
         type MutualB(a: List[MutualA])\n\
         type Outer(expr: Expr, tree: NodeTree)\n"
      in
      let lookups = make_lookups text in
      let holds name = Size_change.holds_itself lookups.interface (named_type name) in
      if holds "Flat" then Harness.fail "Flat should not hold itself";
      if not (holds "Expr") then Harness.fail "Expr should hold itself";
      if not (holds "NodeTree") then Harness.fail "NodeTree should hold itself";
      if not (holds "MutualA") then Harness.fail "MutualA should hold itself";
      if not (holds "MutualB") then Harness.fail "MutualB should hold itself";
      if holds "Outer" then Harness.fail "Outer should not hold itself");
  Harness.test "find_value_maker identifies trait methods that produce Self" (fun () ->
      let text =
        "trait Maker {\n\
        \  fn make() -> Self\n\
         }\n\
         trait ListMaker {\n\
        \  fn make_all() -> List[Self]\n\
         }\n\
         trait Reader {\n\
        \  fn measure(self) -> UInt64\n\
         }\n\
         fn with_maker[Item: Maker](item: Item) {}\n\
         fn with_list_maker[Item: ListMaker](item: Item) {}\n\
         fn with_reader[Item: Reader](item: Item) {}\n"
      in
      let lookups = make_lookups text in
      let check_fn fn_name =
        let key =
          match lookups.interface.find_key (top_path fn_name) with
          | Some key -> key
          | None -> Harness.fail "missing %s" fn_name
        in
        let signature =
          match lookups.interface.read_interface key with
          | Function_interface signature -> signature
          | _ -> Harness.fail "%s is not a function" fn_name
        in
        let parameter = (List.hd signature.generics).generic in
        Size_change.find_value_maker lookups signature.generics parameter
      in
      (match check_fn "with_maker" with
      | Some (Method { name = "make"; _ }) -> ()
      | _ -> Harness.fail "expected Maker.make");
      (match check_fn "with_list_maker" with
      | Some (Method { name = "make_all"; _ }) -> ()
      | _ -> Harness.fail "expected ListMaker.make_all");
      match check_fn "with_reader" with
      | None -> ()
      | Some path -> Harness.fail "expected no value maker, got %s" (Path.show path));
  Harness.test "a function needs a termination verdict unless it uses RunForever unconditionally"
    (fun () ->
      let lookups =
        make_lookups
          "use standard.core\n\n\
           fn spin(count: Int64) -> Int64\n\
          \  uses RunForever\n\
           {\n\
          \  spin(count)\n\
           }\n\n\
           fn count_all[Source: core.Cursor](source: own Source) -> UInt64\n\
          \  uses Source.Uses, RunForever unless Source: core.FiniteCursor\n\
           {\n\
          \  var count: UInt64 = 0\n\
          \  for _ in own source {\n\
          \    count = count.saturating_add(1)\n\
          \  }\n\
          \  count\n\
           }\n\n\
           fn identity(count: Int64) -> Int64 {\n\
          \  count\n\
           }\n"
      in
      let needs_verdict name =
        Size_change.needs_termination_verdict lookups.interface (top_path name)
      in
      if needs_verdict "spin" then Harness.fail "spin uses RunForever and needs no verdict";
      if not (needs_verdict "count_all") then
        Harness.fail "count_all terminates when its cursor is finite and needs a verdict";
      if not (needs_verdict "identity") then Harness.fail "identity terminates and needs a verdict")

let () =
  let make_arc source target is_strict : Size_change.arc = { source; target; is_strict } in
  let make_site origin target graphs : Size_change.site =
    { origin = Written origin; target; graphs; passage = Direct_call }
  in
  let expect_all_decrease summaries =
    let verdicts = Size_change.decide summaries in
    List.iter
      (fun (path, (verdict : Size_change.verdict)) ->
        if verdict.calls_without_decrease <> [] then
          Harness.fail "%s had %d non-decreasing calls" (Path.show path)
            (List.length verdict.calls_without_decrease))
      verdicts;
    verdicts
  in
  let collect_failing summaries =
    List.concat_map
      (fun (_, (verdict : Size_change.verdict)) -> verdict.calls_without_decrease)
      (Size_change.decide summaries)
  in
  Harness.test "decide accepts direct strict decrease and produces a ranking" (fun () ->
      let f = top_path "f" in
      let verdicts =
        expect_all_decrease
          [
            (f, { ranked_parameters = [ 0 ]; sites = [ make_site 1 f [ [ make_arc 0 0 true ] ] ] });
          ]
      in
      match List.assoc f verdicts with
      | { ranking = Some _; _ } -> ()
      | { ranking = None; _ } -> Harness.fail "expected a ranking for direct recursion");
  Harness.test "decide rejects non-decreasing self-recursion" (fun () ->
      let f = top_path "f" in
      let failing =
        collect_failing
          [
            (f, { ranked_parameters = [ 0 ]; sites = [ make_site 1 f [ [ make_arc 0 0 false ] ] ] });
          ]
      in
      if List.length failing <> 1 then
        Harness.fail "expected 1 failing call, got %d" (List.length failing));
  Harness.test "decide accepts lexicographic decrease across two parameters" (fun () ->
      let ack = top_path "ack" in
      ignore
        (expect_all_decrease
           [
             ( ack,
               {
                 ranked_parameters = [ 0; 1 ];
                 sites =
                   [
                     make_site 1 ack [ [ make_arc 0 0 true ] ];
                     make_site 2 ack [ [ make_arc 0 0 false; make_arc 1 1 true ] ];
                   ];
               } );
           ]));
  Harness.test "decide accepts parameter-swapping strict decrease and rejects non-decreasing swap"
    (fun () ->
      let swap = top_path "swap" in
      ignore
        (expect_all_decrease
           [
             ( swap,
               {
                 ranked_parameters = [ 0; 1 ];
                 sites = [ make_site 1 swap [ [ make_arc 0 1 false; make_arc 1 0 true ] ] ];
               } );
           ]);
      let bad_swap =
        collect_failing
          [
            ( swap,
              {
                ranked_parameters = [ 0; 1 ];
                sites = [ make_site 1 swap [ [ make_arc 0 1 false; make_arc 1 0 false ] ] ];
              } );
          ]
      in
      if List.length bad_swap <> 1 then Harness.fail "expected non-decreasing swap to fail");
  Harness.test "decide handles mutual recursion and pinpoints only the non-decreasing edge"
    (fun () ->
      let f = top_path "f" and g = top_path "g" in
      ignore
        (expect_all_decrease
           [
             (f, { ranked_parameters = [ 0 ]; sites = [ make_site 1 g [ [ make_arc 0 0 false ] ] ] });
             (g, { ranked_parameters = [ 0 ]; sites = [ make_site 2 f [ [ make_arc 0 0 true ] ] ] });
           ]);
      let failing =
        collect_failing
          [
            (f, { ranked_parameters = [ 0 ]; sites = [ make_site 1 g [ [ make_arc 0 0 true ] ] ] });
            ( g,
              {
                ranked_parameters = [ 0 ];
                sites =
                  [
                    make_site 2 f [ [ make_arc 0 0 false ] ];
                    make_site 3 g [ [ make_arc 0 0 false ] ];
                  ];
              } );
          ]
      in
      match failing with
      | [ { caller; callee; origin = Written 3; _ } ]
        when Path.equal caller g && Path.equal callee g ->
          ()
      | _ -> Harness.fail "expected only the g -> g call at origin 3 to fail");
  Harness.test "decide accepts acyclic graphs" (fun () ->
      let f = top_path "f" and g = top_path "g" in
      ignore
        (expect_all_decrease
           [
             (f, { ranked_parameters = [ 0 ]; sites = [ make_site 1 g [ [ make_arc 0 0 false ] ] ] });
             (g, { ranked_parameters = [ 0 ]; sites = [] });
           ]))

let () =
  let ast_types =
    "type Expr =\n\
    \  | Atom(value: Int64)\n\
    \  | indirect Pair(left: Expr, right: Expr)\n\
    \  | Group(items: List[Expr])\n\
    \  | indirect Optional(inner: Option[Expr])\n\
    \  | Block(statements: List[Stmt])\n\
     type Stmt =\n\
    \  | Eval(expr: Expr)\n\
    \  | Sequence(items: List[Stmt])\n\n"
  in
  Harness.test "size-change accepts direct, loop, Option, alias, and mutual recursion" (fun () ->
      expect_terminates
        (ast_types
       ^ "fn count_expr(expr: Expr) -> UInt64 {\n\
         \  match expr {\n\
         \    Atom(_) => 1\n\
         \    Pair(left, right) => {\n\
         \      let alias = left\n\
         \      count_expr(alias).saturating_add(count_expr(right))\n\
         \    }\n\
         \    Group(items) => {\n\
         \      var total: UInt64 = 0\n\
         \      for item in items {\n\
         \        total = total.saturating_add(count_expr(item))\n\
         \      }\n\
         \      total\n\
         \    }\n\
         \    Optional(inner) => match inner {\n\
         \      Some(child) => count_expr(child)\n\
         \      None => 0\n\
         \    }\n\
         \    Block(statements) => {\n\
         \      var total: UInt64 = 0\n\
         \      for statement in statements {\n\
         \        total = total.saturating_add(count_stmt(statement))\n\
         \      }\n\
         \      total\n\
         \    }\n\
         \  }\n\
          }\n\
          fn count_stmt(statement: Stmt) -> UInt64 {\n\
         \  match statement {\n\
         \    Eval(expr) => count_expr(expr)\n\
         \    Sequence(items) => {\n\
         \      var total: UInt64 = 0\n\
         \      for item in items {\n\
         \        total = total.saturating_add(count_stmt(item))\n\
         \      }\n\
         \      total\n\
         \    }\n\
         \  }\n\
          }\n")
        [ "count_expr"; "count_stmt" ]);
  Harness.test "size-change accepts lexicographic and parameter-swapping recursion on trees"
    (fun () ->
      let tree_type = "type Tree = Leaf | indirect Branch(left: Tree, right: Tree)\n\n" in
      expect_terminates
        (tree_type
       ^ "fn lexicographic(a: Tree, b: Tree) -> UInt64 {\n\
         \  match a {\n\
         \    Leaf => match b {\n\
         \      Leaf => 0\n\
         \      Branch(left: b_left, right: _) => lexicographic(a: a, b: b_left)\n\
         \    }\n\
         \    Branch(left: a_left, right: _) => lexicographic(a: a_left, b: b)\n\
         \  }\n\
          }\n")
        [ "lexicographic" ];
      expect_terminates
        (tree_type
       ^ "fn alternate(a: Tree, b: Tree) -> UInt64 {\n\
         \  match a {\n\
         \    Leaf => 0\n\
         \    Branch(left: a_left, right: _) => alternate(a: b, b: a_left)\n\
         \  }\n\
          }\n")
        [ "alternate" ]);
  Harness.test "size-change rejects non-decreasing, growing, and cyclic non-decreasing recursion"
    (fun () ->
      let tree_type = "type Tree = Leaf | indirect Branch(left: Tree, right: Tree)\n\n" in
      expect_fails_termination
        (tree_type ^ "fn spin(tree: Tree) -> UInt64 { spin(tree) }\n")
        [ "spin" ];
      expect_fails_termination
        (tree_type
       ^ "fn grow(tree: own Tree) -> UInt64 { grow(Tree.Branch(left: own tree, right: Tree.Leaf)) }\n"
        )
        [ "grow" ];
      expect_fails_termination
        (tree_type
       ^ "fn ping(tree: Tree) -> UInt64 { pong(tree) }\n\
          fn pong(tree: Tree) -> UInt64 { ping(tree) }\n")
        [ "ping"; "pong" ]);
  Harness.test "size-change preserves pattern bindings inside loops" (fun () ->
      expect_terminates
        "type Item = Expr(value: Node) | Alt(value: Node) | Empty\n\
         type Arm(guard: Option[Node])\n\
         type Node =\n\
        \  | Leaf\n\
        \  | Group(items: List[Item])\n\
        \  | Switch(arms: List[Arm])\n\
         fn walk(node: Node, flag: Bool) -> Bool {\n\
        \  match node {\n\
        \    Leaf => false\n\
        \    Group(items) => {\n\
        \      for index in 0..items.length() {\n\
        \        match items[index] {\n\
        \          Expr(value) | Alt(value) => if walk(value, flag) { return true }\n\
        \          Empty => {}\n\
        \        }\n\
        \        if flag && items[index] is Expr(value) {\n\
        \          if walk(value, flag) { return true }\n\
        \        }\n\
        \        let Expr(value) = items[index] else { continue }\n\
        \        if walk(value, flag) { return true }\n\
        \      }\n\
        \      false\n\
        \    }\n\
        \    Switch(arms) => {\n\
        \      var index: UInt64 = 0\n\
        \      while index < arms.length() {\n\
        \        let arm = arms[index]\n\
        \        match arm.guard {\n\
        \          Some(guard) => if walk(guard, flag) { return true }\n\
        \          None => {}\n\
        \        }\n\
        \        index += 1\n\
        \      }\n\
        \      false\n\
        \    }\n\
        \  }\n\
         }\n"
        [ "walk" ];
      expect_terminates
        "type Node = Leaf | indirect Wrap(inner: Node)\n\
         fn unknown() -> Node { Node.Leaf }\n\
         fn bound_condition(node: own Node, flag: Bool) -> Bool {\n\
        \  match own node {\n\
        \    Leaf => false\n\
        \    Wrap(inner) => {\n\
        \      var next: Node = unknown()\n\
        \      let ready = flag && {\n\
        \        next = own inner\n\
        \        true\n\
        \      }\n\
        \      if ready {\n\
        \        bound_condition(own next, flag)\n\
        \      } else {\n\
        \        false\n\
        \      }\n\
        \    }\n\
        \  }\n\
         }\n"
        [ "bound_condition" ]);
  Harness.test "size-change rejects non-decreasing values across short-circuit connectives"
    (fun () ->
      let node_type =
        "type Node = Leaf | indirect Wrap(inner: Node)\nfn unknown() -> Node { Node.Leaf }\n"
      in
      expect_fails_termination
        (node_type
       ^ "fn or_partial(node: own Node, flag: Bool) -> Bool {\n\
         \  var next: Node = unknown()\n\
         \  if flag || {\n\
         \    next = own node\n\
         \    true\n\
         \  } {\n\
         \    match own next {\n\
         \      Leaf => false\n\
         \      Wrap(inner) => or_partial(own inner, flag)\n\
         \    }\n\
         \  } else {\n\
         \    false\n\
         \  }\n\
          }\n")
        [ "or_partial" ];
      expect_fails_termination
        (node_type
       ^ "fn and_overwrite(node: own Node, flag: Bool) -> Bool {\n\
         \  match own node {\n\
         \    Leaf => false\n\
         \    Wrap(inner) => {\n\
         \      var next: Node = own inner\n\
         \      if flag && {\n\
         \        next = unknown()\n\
         \        true\n\
         \      } {\n\
         \        and_overwrite(own next, flag)\n\
         \      } else {\n\
         \        false\n\
         \      }\n\
         \    }\n\
         \  }\n\
          }\n")
        [ "and_overwrite" ])
