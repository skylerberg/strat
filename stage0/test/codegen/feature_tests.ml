let () =
  Codegen_support.test "values echo as Truss writes them" (fun () ->
      Codegen_support.expect_output Fixtures.Feature.value_echoes
        "test 0 passed\n\
         echo 265\n\
         example/main.truss:4:11: Some(true)\n\
         example/main.truss:5:11: Some(1.5)\n\
         example/main.truss:6:11: [1, 2, 3]\n\
         example/main.truss:7:11: \"hi\\n \\${x} \\u{1}\"\n\
         example/main.truss:8:11: Point(x: 0.1, y: 2.0)\n\
         example/main.truss:9:11: -7\n\
         example/main.truss:10:11: Character\"\195\169\"\n\n");
  Codegen_support.test "signed integers narrower than Int64 echo as their values" (fun () ->
      Codegen_support.expect_output Fixtures.Feature.narrow_signed_integer_echoes
        "test 0 passed\n\
         echo 86\n\
         example/main.truss:5:11: -8\n\
         example/main.truss:6:11: -16\n\
         example/main.truss:7:11: -32\n\n")

let () =
  Codegen_support.test
    "a missing field of a variant or a record takes its default when deserialized" (fun () ->
      Codegen_support.expect_output Fixtures.Feature.defaulted_fields_deserialize
        "test 0 passed\ntest 1 passed\ntest 2 passed\ntest 3 passed\ntest 4 passed\n")

let () =
  Codegen_support.test "a list inserts and removes an element of zero size" (fun () ->
      Codegen_support.expect_output Fixtures.Feature.zero_size_elements_inserted_and_removed
        "test 0 passed\ntest 1 passed\n")

let () =
  Codegen_support.test "is bindings in implication run and drop cleanly on every path" (fun () ->
      Codegen_support.expect_output
        "fn make_text_option(present: Bool, text: String) -> Option[String] {\n\
        \  if present {\n\
        \    Some(text.copy())\n\
        \  } else {\n\
        \    None\n\
        \  }\n\
         }\n\n\
         fn check_short_circuit(option: Option[Int64], ran: mut Int64) -> Bool {\n\
        \  option is Some(x) ==> {\n\
        \    ran += 1\n\
        \    x > 0\n\
        \  }\n\
         }\n\n\
         fn check_diverge(option: Option[Int64]) -> Bool {\n\
        \  option is Some(x) ==> {\n\
        \    if x < 0 {\n\
        \      return false\n\
        \    }\n\
        \    x > 0\n\
        \  }\n\
         }\n\n\
         test \"implication with is bindings evaluates both branches and short-circuits\" {\n\
        \  var ran: Int64 = 0\n\
        \  assert check_short_circuit(Some(5), mut ran)\n\
        \  assert ran == 1\n\
        \  assert !(check_short_circuit(Some(-2), mut ran))\n\
        \  assert ran == 2\n\
        \  assert check_short_circuit(None, mut ran)\n\
        \  assert ran == 2\n\
        \  assert check_diverge(Some(3))\n\
        \  assert !(check_diverge(Some(-1)))\n\
        \  assert check_diverge(None)\n\
         }\n\n\
         test \"chained and nested is bindings over implication\" {\n\
        \  let a: Option[Int64] = Some(2)\n\
        \  let b: Option[Int64] = Some(5)\n\
        \  let empty: Option[Int64] = None\n\
        \  assert a is Some(x) && b is Some(y) ==> x < y\n\
        \  assert !(b is Some(x) && a is Some(y) ==> x < y)\n\
        \  assert a is Some(x) && empty is Some(y) ==> x < y\n\
        \  assert empty is Some(x) && b is Some(y) ==> x < y\n\
        \  let nested_pos: Option[Option[Int64]] = Some(Some(4))\n\
        \  let nested_neg: Option[Option[Int64]] = Some(Some(-4))\n\
        \  let nested_inner_none: Option[Option[Int64]] = Some(None)\n\
        \  let nested_none: Option[Option[Int64]] = None\n\
        \  assert nested_pos is Some(inner) ==> (inner is Some(x) ==> x > 0)\n\
        \  assert !(nested_neg is Some(inner) ==> (inner is Some(x) ==> x > 0))\n\
        \  assert nested_inner_none is Some(inner) ==> (inner is Some(x) ==> x > 0)\n\
        \  assert nested_none is Some(inner) ==> (inner is Some(x) ==> x > 0)\n\
         }\n\n\
         test \"owned, borrowed, and lent non-Plain values in implication\" {\n\
        \  assert make_text_option(true, \"truss\") is Some(text) ==> text.length() == 5\n\
        \  assert !(make_text_option(true, \"\") is Some(text) ==> text.length() > 0)\n\
        \  assert make_text_option(false, \"truss\") is Some(text) ==> text.length() > 0\n\
        \  var entry: Option[String] = Some(\"hello\")\n\
        \  if entry is Some(text) ==> text.length() == 5 {\n\
        \    entry = None\n\
        \  }\n\
        \  assert entry is None\n\
        \  var items: List[Int64] = [3, 4]\n\
        \  if items.get(0) is Some(first) ==> first > 0 {\n\
        \    mut items.push(5)\n\
        \  }\n\
        \  assert items.length() == 3\n\
         }\n"
        "test 0 passed\ntest 1 passed\ntest 2 passed\n")
