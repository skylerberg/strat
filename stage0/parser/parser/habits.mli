val increment : Cursor.t -> target:Syntax.expression -> operator:Token.t -> unit
val report_double_negation : Cursor.t -> operator:Token.t -> unit
val match_arm_comma : Cursor.t -> comma:Token.t -> unit
val report_conditional : Cursor.t -> question:Token.t -> unit
val report_let_mut : Cursor.t -> mut_token:Token.t -> unit
val report_address_of : Cursor.t -> ampersand:Token.t -> next:Token.t -> unit
val report_closure_bars : Cursor.t -> opening:Token.t -> unit
val report_brace_record : Cursor.t -> opening:Token.t -> unit
val report_turbofish : Cursor.t -> less:Token.t -> unit
val report_angle_brackets : Cursor.t -> opening:Token.t -> unit
val report_qualified_variant : Cursor.t -> qualifier_start:int -> variant:Syntax.name -> unit
val report_macro_call : Cursor.t -> name:Syntax.name -> bang:Token.t -> unit
val report_keyword_macro : Cursor.t -> bang:Token.t -> unit
val report_tuple : Cursor.t -> opening:Token.t -> 'a
val report_tuple_field : Cursor.t -> field:Token.t -> 'a
val report_power_operator : Cursor.t -> operator:Token.t -> unit
val report_short_declaration : Cursor.t -> operator:Token.t -> unit
val pipe_operator : Cursor.t -> operator:Token.t -> unit
val report_lambda_result_type : Cursor.t -> from:int -> stop:int -> unit
val report_impl_parameters : Cursor.t -> opening:Token.t -> unit
val report_null_coalescing : Cursor.t -> first:Token.t -> second:Token.t -> unit
val report_trailing_lambda : Cursor.t -> callee:Syntax.expression -> opening:Token.t -> unit
val report_as_conversion : Cursor.t -> as_token:Token.t -> target:Syntax.type_expression -> unit
val report_elif : Cursor.t -> elif_token:Token.t -> unit
val report_loop : Cursor.t -> loop_token:Token.t -> unit
val report_constant_keyword : Cursor.t -> token:Token.t -> reserved:Token.reserved -> unit
