let read_span cursor id = Cursor.read_file_span cursor id

let increment cursor ~(target : Syntax.expression) ~(operator : Token.t) =
  Cursor.report cursor operator.span
    (Increment
       { is_increment = operator.kind = Foreign Plus_plus; target = read_span cursor target.id })

let report_double_negation cursor ~(operator : Token.t) =
  Cursor.report cursor operator.span Double_negation

let match_arm_comma cursor ~(comma : Token.t) = Cursor.report cursor comma.span Match_arm_comma

let report_conditional cursor ~(question : Token.t) =
  Cursor.report cursor question.span Conditional_operator

let report_let_mut cursor ~(mut_token : Token.t) = Cursor.report cursor mut_token.span Let_mut

let report_address_of cursor ~(ampersand : Token.t) ~(next : Token.t) =
  Cursor.report cursor ampersand.span (Address_of { is_mut = next.kind = Keyword Mut })

let report_closure_bars cursor ~(opening : Token.t) = Cursor.report cursor opening.span Closure_bars
let report_brace_record cursor ~(opening : Token.t) = Cursor.report cursor opening.span Brace_record
let report_turbofish cursor ~(less : Token.t) = Cursor.report cursor less.span Turbofish

let report_angle_brackets cursor ~(opening : Token.t) =
  Cursor.report cursor opening.span Angle_brackets

let report_qualified_variant cursor ~qualifier_start ~(variant : Syntax.name) =
  Cursor.report cursor
    (Source.make_span qualifier_start (read_span cursor variant.id).start)
    (Qualified_variant { variant = variant.text })

let classify_macro : string -> Syntax_catalog.Parsing.macro = function
  | "println" | "print" | "eprintln" | "eprint" -> Print_macro
  | "format" -> Format_macro
  | "vec" -> Vector_macro
  | "assert" | "assert_eq" | "assert_ne" | "debug_assert" -> Assertion_macro
  | "dbg" -> Debug_macro
  | "panic" -> Panic_macro
  | _ -> Other_macro

let report_macro_call cursor ~(name : Syntax.name) ~(bang : Token.t) =
  Cursor.report cursor bang.span (Macro_call { name = name.text; macro = classify_macro name.text })

let report_keyword_macro cursor ~(bang : Token.t) = Cursor.report cursor bang.span Keyword_macro

let report_tuple cursor ~(opening : Token.t) =
  Cursor.report cursor opening.span Tuple;
  raise Cursor.Failed

let report_tuple_field cursor ~(field : Token.t) =
  Cursor.report cursor field.span Tuple_field;
  raise Cursor.Failed

let report_power_operator cursor ~(operator : Token.t) =
  Cursor.report cursor operator.span Power_operator

let report_short_declaration cursor ~(operator : Token.t) =
  Cursor.report cursor operator.span Short_declaration

let pipe_operator cursor ~(operator : Token.t) = Cursor.report cursor operator.span Pipe_operator

let report_lambda_result_type cursor ~from ~stop =
  Cursor.report cursor (Source.make_span from stop) Lambda_result_type

let report_impl_parameters cursor ~(opening : Token.t) =
  Cursor.report cursor opening.span Impl_parameters

let report_null_coalescing cursor ~(first : Token.t) ~(second : Token.t) =
  Cursor.report cursor first.span
    (Null_coalescing { written = (match second.kind with Punctuation Colon -> "?:" | _ -> "??") })

let report_trailing_lambda cursor ~(callee : Syntax.expression) ~(opening : Token.t) =
  Cursor.report cursor opening.span
    (Trailing_lambda
       {
         receiver =
           (match callee.kind with
           | Member ({ kind = Name receiver; _ }, _) -> Some receiver.text
           | _ -> None);
       })

let integer_type_names =
  [ "Int8"; "Int16"; "Int32"; "Int64"; "UInt8"; "UInt16"; "UInt32"; "UInt64" ]

let report_as_conversion cursor ~(as_token : Token.t) ~(target : Syntax.type_expression) =
  let target_span = read_span cursor target.id in
  let report conversion =
    Cursor.report cursor as_token.span (As_conversion { target = target_span; conversion })
  and report_float float_type =
    Cursor.report cursor as_token.span (As_float_conversion { float_type })
  in
  match target.kind with
  | Path_type { path = { modules = []; last; _ }; arguments = []; _ }
    when List.mem last.text integer_type_names ->
      report Integer_conversion
  | Path_type { path = { modules = []; last = { text = "Float32"; _ }; _ }; arguments = []; _ } ->
      report_float Float32
  | Path_type { path = { modules = []; last = { text = "Float64"; _ }; _ }; arguments = []; _ } ->
      report_float Float64
  | Type_error -> Cursor.report cursor as_token.span As_unknown_conversion
  | Path_type _ | Self_type _ | Associated _ | Function_type _ | View_type _ ->
      report Library_conversion

let report_elif cursor ~(elif_token : Token.t) = Cursor.report cursor elif_token.span Elif
let report_loop cursor ~(loop_token : Token.t) = Cursor.report cursor loop_token.span Loop_keyword

let report_constant_keyword cursor ~(token : Token.t) ~reserved =
  Cursor.report cursor token.span (Constant_keyword { word = Token.spell_reserved reserved })
