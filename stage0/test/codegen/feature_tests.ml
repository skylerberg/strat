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
        "test 0 passed\ntest 1 passed\ntest 2 passed\n");
  Codegen_support.test "extended view temporaries in branches, literals, and calls run cleanly"
    (fun () ->
      Codegen_support.expect_output
        "fn report(message: String) -> UInt64 {\n\
        \  message.length()\n\
         }\n\n\
         fn take_list(items: List[String]) -> UInt64 {\n\
        \  var total: UInt64 = 0\n\
        \  for item in items {\n\
        \    total += item.length()\n\
        \  }\n\
        \  total\n\
         }\n\n\
         fn take_option(value: Option[String]) -> UInt64 {\n\
        \  match value {\n\
        \    Some(text) => text.length()\n\
        \    None => 0\n\
        \  }\n\
         }\n\n\
         fn make_padded(text: String) -> String {\n\
        \  \"  ${text}  \"\n\
         }\n\n\
         fn strip_spaces(text: String) -> view String {\n\
        \  text.trim()\n\
         }\n\n\
         fn make_numbers() -> List[Int64] {\n\
        \  [10, 20, 30]\n\
         }\n\n\
         fn choose_message(ok: Bool, early: Bool, comment: String) -> UInt64 {\n\
        \  let message: view String = if ok { comment } else { \"${comment}!\" }\n\
        \  if early {\n\
        \    return message.length() + 100\n\
        \  }\n\
        \  message.length()\n\
         }\n\n\
         test \"conditional branch-tail temporaries in call arguments and annotated let\" {\n\
        \  let base = \"hello\".copy()\n\
        \  assert report(if true { base } else { \"${base}!\" }) == 5\n\
        \  assert report(if false { base } else { \"${base}!\" }) == 6\n\
        \  assert report(match true {\n\
        \    true => base\n\
        \    false => \"${base}!!\"\n\
        \  }) == 5\n\
        \  assert report(match false {\n\
        \    true => base\n\
        \    false => \"${base}!!\"\n\
        \  }) == 7\n\
        \  assert choose_message(true, false, base) == 5\n\
        \  assert choose_message(false, false, base) == 6\n\
        \  assert choose_message(true, true, base) == 105\n\
        \  assert choose_message(false, true, base) == 106\n\
        \  var sum: UInt64 = 0\n\
        \  for i in 0..4 {\n\
        \    let msg: view String = if i % 2 == 0 { base } else { \"${base}-${i}\" }\n\
        \    sum += msg.length()\n\
        \  }\n\
        \  assert sum == 24\n\
        \  let other = \"world!\".copy()\n\
        \  assert take_list(if true { [base] } else { [other] }) == 5\n\
        \  assert take_list(if false { [base] } else { [other] }) == 6\n\
        \  assert take_option(if true { Some(base) } else { None }) == 5\n\
        \  assert take_option(if false { Some(base) } else { None }) == 0\n\
         }\n\n\
         test \"order-independent list and map literals with temporary views\" {\n\
        \  let name = \"alice\".copy()\n\
        \  let other = \"bob\".copy()\n\
        \  let first = [name, \"${other}!\"]\n\
        \  let second = [\"${other}!\", name]\n\
        \  assert first[0] == \"alice\" && first[1] == \"bob!\"\n\
        \  assert second[0] == \"bob!\" && second[1] == \"alice\"\n\
        \  let m1 = [name: \"${other}!\", \"${name}!\": other]\n\
        \  let m2 = [\"${name}!\": other, name: \"${other}!\"]\n\
        \  assert m1.length() == 2 && m2.length() == 2\n\
         }\n\n\
         test \"let extends temporary receivers and arguments of view-returning calls\" {\n\
        \  let whole = \"12\".copy()\n\
        \  let fraction = \"34\".copy()\n\
        \  let trimmed = make_padded(whole).trim()\n\
        \  let part = make_numbers().split_at(2).first\n\
        \  let stripped = strip_spaces(\"  ${whole}${fraction}  \")\n\
        \  assert trimmed == \"12\"\n\
        \  assert part.length() == 2 && part[0] == 10 && part[1] == 20\n\
        \  assert stripped == \"1234\"\n\
         }\n"
        "test 0 passed\ntest 1 passed\ntest 2 passed\n");
  Codegen_support.test "disjoint field borrows across mut calls with modifies run cleanly"
    (fun () ->
      Codegen_support.expect_output
        "type Scanner(source: String, diagnostics: List[String])\n\n\
         type Inner(left: String, right: String)\n\
         type Outer(inner: Inner)\n\n\
         fn report(scanner: mut Scanner, message: String)\n\
        \  modifies scanner.diagnostics\n\
         {\n\
        \  mut scanner.diagnostics.push(message.copy())\n\
         }\n\n\
         fn Scanner.record(mut self, message: String)\n\
        \  modifies self.diagnostics\n\
         {\n\
        \  mut self.diagnostics.push(message.copy())\n\
         }\n\n\
         fn edit_left(outer: mut Outer)\n\
        \  modifies outer.inner.left\n\
         {\n\
        \  mut outer.inner.left.push_byte(33)\n\
         }\n\n\
         test \"disjoint views across mut calls and sibling read-only arguments\" {\n\
        \  var scanner = Scanner(source: \"abcdef\".copy(), diagnostics: [])\n\
        \  let word = scanner.source.substring(0, to: 3)\n\
        \  report(mut scanner, message: \"first\")\n\
        \  report(mut scanner, message: word)\n\
        \  report(mut scanner, message: scanner.source)\n\
        \  report(mut scanner, message: scanner.source.substring(3, to: 6))\n\
        \  mut scanner.record(word)\n\
        \  assert word == \"abc\"\n\
        \  assert scanner.diagnostics.length() == 5\n\
        \  assert scanner.diagnostics[0] == \"first\"\n\
        \  assert scanner.diagnostics[1] == \"abc\"\n\
        \  assert scanner.diagnostics[2] == \"abcdef\"\n\
        \  assert scanner.diagnostics[3] == \"def\"\n\
        \  assert scanner.diagnostics[4] == \"abc\"\n\
         }\n\n\
         test \"nested disjoint fields and parallel reads alongside modifies\" {\n\
        \  var outer = Outer(inner: Inner(left: \"hi\".copy(), right: \"there\".copy()))\n\
        \  let right = outer.inner.right.substring(0, to: 5)\n\
        \  edit_left(mut outer)\n\
        \  assert outer.inner.left == \"hi!\"\n\
        \  assert right == \"there\"\n\
        \  var scanner = Scanner(source: \"hello world\".copy(), diagnostics: [])\n\
        \  let head = scanner.source.substring(0, to: 5)\n\
        \  parallel {\n\
        \    report(mut scanner, message: \"warn\")\n\
        \    let total = scanner.source.length() + head.length()\n\
        \  }\n\
        \  assert total == 16\n\
        \  assert scanner.diagnostics.length() == 1\n\
        \  assert scanner.diagnostics[0] == \"warn\"\n\
         }\n"
        "test 0 passed\ntest 1 passed\n")
