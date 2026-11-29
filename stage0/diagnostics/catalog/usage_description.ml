let make ?(severity = Diagnostic.Warning) code location message : Nodes.description =
  { code = Usage code; severity; location; message; notes = [] }

let describe_removal name = function
  | Usage.Wildcard -> "Replace it with `_`."
  | Field_wildcard -> Printf.sprintf "Match its field with `%s: _`." name
  | Field_deletion -> "Delete it, since `..` matches its field."
  | Every_alternative -> "Remove it from every alternative of the pattern."

let show_comparison : Language.Comparison.t -> string * bool = function
  | Equal -> ("==", true)
  | Not_equal -> ("!=", false)
  | Less -> ("<", false)
  | Less_equal -> ("<=", true)
  | Greater -> (">", false)
  | Greater_equal -> (">=", true)

let describe_unused_definition ~name ~definition ~kind ~is_used_by_unused =
  let code, noun =
    match kind with
    | Usage.Constant -> (Diagnostic.Code.Unused_constant, "constant")
    | Function -> (Unused_function, "function")
  in
  make code (Build.at name)
    [
      Text
        (if is_used_by_unused then
           Printf.sprintf "Only unused definitions use the %s `%s`. Delete it with them." noun
             (Path.show definition)
         else
           Printf.sprintf "Nothing in `%s` uses the %s `%s`. Delete it."
             (Path.show_package (Path.locate_package definition))
             noun (Path.show definition));
    ]

let describe : Usage.t -> Nodes.description = function
  | Unused_definition { name; definition; kind; is_used_by_unused } ->
      describe_unused_definition ~name ~definition ~kind ~is_used_by_unused
  | Unread_variable { binding; name } ->
      make Unused_variable (Build.at binding)
        [
          Text
            (Printf.sprintf
               "`%s` is assigned but never read. Delete it and its assignments, or read it." name);
        ]
  | Unused_variable { name; binding; removal; constant } -> (
      match constant with
      | Some constant ->
          let written = Path.show constant in
          make Unused_variable (Build.at binding)
            [
              Text
                (Printf.sprintf
                   "`%s` is never used. A bare name in a pattern binds a variable, which matches \
                    every value. To match the constant, write `%s`."
                   name written);
            ]
      | None ->
          make Unused_variable (Build.at binding)
            [ Text (Printf.sprintf "`%s` is never used. %s" name (describe_removal name removal)) ])
  | Unreachable_code { first } ->
      make Unreachable_code (Build.at first)
        [ Text "This code is unreachable: the statement before it diverges." ]
  | Self_comparison { comparison; operand; operator; is_float } -> (
      let shown, is_always_true = show_comparison operator in
      let outcome =
        [
          Description.Text "`";
          Build.quote operand;
          Text (" " ^ shown ^ " ");
          Build.quote operand;
          Text (Printf.sprintf "` compares a value with itself, so it is always %b." is_always_true);
        ]
      in
      match operator with
      | (Equal | Not_equal) when is_float ->
          let test = [ Build.quote operand; Text ".is_nan()" ] in
          make Self_comparison (Build.at comparison) ~severity:Error
            (outcome
            @ Description.Text
                " `==` treats every NaN as equal to itself, so a test for NaN calls `" :: test
            @ [ Text "`." ])
      | _ -> make Self_comparison (Build.at comparison) ~severity:Error outcome)
  | Unused_capability { definition; entry } ->
      let capability = [ Description.Text "`"; Build.quote_over entry; Text "`" ] in
      make Unused_capability (Build.over entry)
        (match definition with
        | Test { name; _ } ->
            (Description.Text (Printf.sprintf "Nothing in the test %S uses " name) :: capability)
            @ [ Text ". Remove it." ]
        | _ ->
            let shown = Path.show definition in
            (Description.Text (Printf.sprintf "Nothing in `%s` uses " shown) :: capability)
            @ [ Text (Printf.sprintf ", so no caller of `%s` needs it. Remove it." shown) ])
  | Unmodified_part { entry; function_; parameter; part; is_parameter_changed } ->
      let shown = Types.show_modified_part ~root:parameter part in
      let function_name = Build.show_callee function_ in
      make Unmodified_part (Build.at entry)
        [
          Text
            (if is_parameter_changed then
               Printf.sprintf
                 "`%s` never changes `%s`, so the proofs of its callers do not learn that `%s` \
                  keeps its value. Remove it from `modifies`."
                 function_name shown shown
             else
               Printf.sprintf
                 "`%s` changes no part of `%s` that its `modifies` clause names, nor any other: \
                  `%s` need not be `mut`."
                 function_name parameter parameter);
        ]
