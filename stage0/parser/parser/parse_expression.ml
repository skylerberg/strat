let is_clause_keyword kind =
  match Contextual_keyword.of_token kind with
  | Some (Uses | Requires | Ensures | Decreases | Modifies | Views | Cost) -> true
  | _ -> false

type operator = Binary_operator of Syntax.binary | Is_operator | Range_operator of bool

let comparison_level = 3
let range_level = 4

let rank_binary = function
  | Syntax.Connective Implies -> 0
  | Connective Or -> 1
  | Connective And -> 2
  | Comparison _ -> comparison_level
  | Operation (Bitwise Bit_or) -> 5
  | Operation (Bitwise Bit_xor) -> 6
  | Operation (Bitwise Bit_and) -> 7
  | Operation (Shift _) -> 8
  | Operation (Arithmetic (Add | Subtract)) -> 9
  | Operation (Arithmetic (Multiply | Divide | Remainder)) -> 10

let rank_operator = function
  | Binary_operator binary -> rank_binary binary
  | Is_operator -> comparison_level
  | Range_operator _ -> range_level

let find_operator = function
  | Token.Punctuation Implies -> Some (Binary_operator (Connective Implies))
  | Punctuation Or_or -> Some (Binary_operator (Connective Or))
  | Punctuation And_and -> Some (Binary_operator (Connective And))
  | Punctuation Equal_equal -> Some (Binary_operator (Comparison Equal))
  | Punctuation Not_equal -> Some (Binary_operator (Comparison Not_equal))
  | Punctuation Less -> Some (Binary_operator (Comparison Less))
  | Punctuation Less_equal -> Some (Binary_operator (Comparison Less_equal))
  | Punctuation Greater -> Some (Binary_operator (Comparison Greater))
  | Punctuation Greater_equal -> Some (Binary_operator (Comparison Greater_equal))
  | Keyword Is -> Some Is_operator
  | Punctuation Dot_dot -> Some (Range_operator false)
  | Punctuation Dot_dot_equal -> Some (Range_operator true)
  | Punctuation Bar -> Some (Binary_operator (Operation (Bitwise Bit_or)))
  | Punctuation Caret -> Some (Binary_operator (Operation (Bitwise Bit_xor)))
  | Punctuation Ampersand -> Some (Binary_operator (Operation (Bitwise Bit_and)))
  | Punctuation Shift_left -> Some (Binary_operator (Operation (Shift Shift_left)))
  | Punctuation Shift_right -> Some (Binary_operator (Operation (Shift Shift_right)))
  | Punctuation Plus -> Some (Binary_operator (Operation (Arithmetic Add)))
  | Punctuation Minus -> Some (Binary_operator (Operation (Arithmetic Subtract)))
  | Punctuation Star -> Some (Binary_operator (Operation (Arithmetic Multiply)))
  | Punctuation Slash -> Some (Binary_operator (Operation (Arithmetic Divide)))
  | Punctuation Percent -> Some (Binary_operator (Operation (Arithmetic Remainder)))
  | _ -> None

let find_assignment_operator = function
  | Token.Punctuation Equal -> Some Syntax.Assign
  | Punctuation Plus_equal -> Some (Compound (Arithmetic Add))
  | Punctuation Minus_equal -> Some (Compound (Arithmetic Subtract))
  | Punctuation Star_equal -> Some (Compound (Arithmetic Multiply))
  | Punctuation Slash_equal -> Some (Compound (Arithmetic Divide))
  | Punctuation Percent_equal -> Some (Compound (Arithmetic Remainder))
  | Punctuation Ampersand_equal -> Some (Compound (Bitwise Bit_and))
  | Punctuation Bar_equal -> Some (Compound (Bitwise Bit_or))
  | Punctuation Caret_equal -> Some (Compound (Bitwise Bit_xor))
  | Punctuation Shift_left_equal -> Some (Compound (Shift Shift_left))
  | Punctuation Shift_right_equal -> Some (Compound (Shift Shift_right))
  | _ -> None

let skip_angle_brackets cursor =
  match Cursor.find_angle_closer cursor with
  | None -> ()
  | Some closer ->
      Habits.report_angle_brackets cursor ~opening:(Cursor.peek cursor);
      Cursor.skip_to cursor (closer + 1)

let macro_follows cursor ~name_stop =
  let bang = Cursor.peek cursor and opener = Cursor.lookup_token cursor (Cursor.index cursor + 1) in
  bang.kind = Punctuation Bang && bang.span.start = name_stop
  && opener.span.start = bang.span.stop
  && match opener.kind with Punctuation (Open (Paren | Square)) -> true | _ -> false

let coalescing_follows cursor =
  let question = Cursor.peek cursor
  and second = Cursor.lookup_token cursor (Cursor.index cursor + 1) in
  let third = Cursor.peek_ahead cursor 2 in
  question.kind = Punctuation Question
  && second.span.start = question.span.stop
  && Atoms.begins_expression third
  &&
  match second.kind with
  | Punctuation Question -> (
      match third with Punctuation (Open _ | Minus | Dot_dot | Dot_dot_equal) -> false | _ -> true)
  | Punctuation Colon -> question.span.start > Cursor.compute_previous_stop cursor
  | _ -> false

let has_view_tuple_element cursor ~opener =
  let closer = Cursor.lookup_closer cursor opener in
  let rec scan index at_element_start =
    if index >= closer then false
    else
      match (Cursor.lookup_token cursor index).kind with
      | Keyword View when at_element_start -> true
      | Punctuation Comma -> scan (index + 1) true
      | Punctuation (Open _) -> scan (Cursor.lookup_closer cursor index + 1) false
      | _ -> scan (index + 1) false
  in
  scan (opener + 1) true

let make_expression_statement cursor (value : Syntax.expression) : Syntax.statement =
  { kind = Expression value; id = Cursor.allocate_id cursor (Cursor.read_span cursor value.id) }

let rec parse_type_expression cursor : Syntax.type_expression =
  Cursor.run_nested cursor @@ fun cursor ->
  let start = Cursor.index cursor in
  match (Cursor.peek_kind cursor, Cursor.peek_ahead cursor 1, Cursor.peek_ahead cursor 2) with
  | Keyword Self_type, _, _ ->
      Cursor.advance cursor;
      let associated =
        if Cursor.accept_punctuation cursor Dot then
          Some (Atoms.parse_upper_name cursor Self_associated_type)
        else None
      in
      Atoms.make_type_node cursor start (Self_type associated)
  | Keyword Fn, _, _ ->
      Atoms.make_type_node cursor start (Function_type (parse_function_type cursor ~clauses:false))
  | Keyword View, _, _ ->
      Cursor.advance cursor;
      Atoms.make_type_node cursor start (View_type (parse_type_expression cursor))
  | Keyword Mut, _, _ ->
      Cursor.advance cursor;
      Atoms.make_type_node cursor start (Mut_type (parse_type_expression cursor))
  | Punctuation (Open Paren), _, _ -> parse_parenthesized_type cursor
  | Upper _, Punctuation Dot, Upper _ ->
      let parameter = Atoms.make_name cursor (Cursor.take cursor) in
      Cursor.advance cursor;
      Atoms.make_type_node cursor start
        (Associated (parameter, Atoms.parse_upper_name cursor Associated_type))
  | (Upper _ | Lower _), _, _ ->
      Atoms.make_type_node cursor start (Path_type (parse_path_type cursor))
  | _ -> Cursor.fail cursor Type

and parse_path_type cursor : Syntax.path_type =
  let start = Cursor.index cursor in
  let path = Atoms.parse_upper_path cursor Type_name in
  let arguments =
    if Cursor.is_punctuation cursor (Open Square) then parse_type_arguments cursor
    else begin
      if Cursor.is_punctuation cursor Less then skip_angle_brackets cursor;
      []
    end
  in
  { path; arguments; id = Cursor.allocate_id_from cursor start }

and parse_type_arguments cursor =
  let start = Cursor.index cursor in
  let arguments =
    Cursor.parse_bracketed cursor ~parse_item:parse_type_argument ~recover:(fun span ->
        Syntax.Type_argument { kind = Type_error; id = Cursor.allocate_id cursor span })
  in
  if arguments = [] then begin
    Cursor.report cursor (Cursor.lookup_token cursor start).span Empty_type_arguments;
    raise Cursor.Failed
  end;
  arguments

and parse_type_argument cursor =
  match (Cursor.peek_kind cursor, Cursor.peek_ahead cursor 1) with
  | Integer value, _ ->
      let token = Cursor.take cursor in
      Count (value, Cursor.allocate_id cursor (Cursor.make_definition_span cursor token.span))
  | Lower _, next when next <> Punctuation Dot ->
      Count_name (Atoms.make_name cursor (Cursor.take cursor))
  | Upper _, Punctuation Equal ->
      let name = Atoms.make_name cursor (Cursor.take cursor) in
      Cursor.advance cursor;
      Constraint (name, parse_type_expression cursor)
  | _ -> Type_argument (parse_type_expression cursor)

and parse_function_type cursor ~clauses:with_clauses =
  let start = Cursor.index cursor in
  Cursor.expect_keyword cursor Fn;
  if not (Cursor.is_punctuation cursor (Open Paren)) then
    Cursor.fail cursor Open_paren_in_function_type;
  let parameters =
    Cursor.parse_bracketed cursor
      ~parse_item:(fun cursor ->
        let name =
          match (Cursor.peek_kind cursor, Cursor.peek_ahead cursor 1) with
          | Lower _, Punctuation Colon ->
              let name = Atoms.make_name cursor (Cursor.take cursor) in
              Cursor.advance cursor;
              Some name
          | _ -> None
        in
        let mode = Atoms.parse_mode cursor in
        ({ name; mode; type_ = parse_type_expression cursor } : Syntax.function_parameter))
      ~recover:(fun span ->
        {
          name = None;
          mode = None;
          type_ = { kind = Type_error; id = Cursor.allocate_id cursor span };
        })
  in
  let return_type =
    if Cursor.accept_punctuation cursor Arrow then Some (parse_type_expression cursor) else None
  in
  let written_clauses = if with_clauses then parse_clauses cursor ~in_function_type:true else [] in
  let is_captures (target : Syntax.expression) =
    match target.kind with
    | Name { text; _ } -> Contextual_keyword.of_token (Lower text) = Some Captures
    | _ -> false
  in
  let may_modify_captures =
    List.exists
      (fun (clause : Syntax.clause) ->
        match clause.kind with Modifies targets -> List.exists is_captures targets | _ -> false)
      written_clauses
  in
  let clauses =
    List.filter_map
      (fun (clause : Syntax.clause) ->
        match clause.kind with
        | Modifies targets -> (
            match List.filter (fun target -> not (is_captures target)) targets with
            | [] -> None
            | parts -> Some { clause with kind = Modifies parts })
        | _ -> Some clause)
      written_clauses
  in
  List.iter
    (fun (clause : Syntax.clause) ->
      let has_unless =
        match clause.kind with
        | Uses uses ->
            List.exists
              (fun (use : Syntax.capability_use) -> use.unless <> [] || use.unless_values <> [])
              uses
        | Requires _ | Ensures _ | Decreases _ | Modifies _ | Views _ | Cost _ | Clause_error ->
            false
      in
      if clause.condition <> [] || has_unless then
        Cursor.report cursor
          (Cursor.read_span cursor clause.id |> Cursor.make_file_span cursor)
          Function_type_condition)
    clauses;
  List.iter
    (fun (clause : Syntax.clause) ->
      match clause.kind with
      | Cost { amortized; expected; bound = Big_o amount | At_most amount | Exactly amount; _ } -> (
          let clause_span = Cursor.read_span cursor clause.id |> Cursor.make_file_span cursor in
          if amortized then Cursor.report cursor clause_span Amortized_function_type_cost;
          if expected then Cursor.report cursor clause_span Expected_function_type_cost;
          match amount.kind with
          | Integer _ -> ()
          | _ ->
              Cursor.report cursor (Cursor.read_file_span cursor amount.id) Function_type_cost_bound
          )
      | Requires _ | Ensures _ | Decreases _ | Modifies _ | Views _ | Uses _ | Clause_error -> ())
    clauses;
  let is_named (parameter : Syntax.function_parameter) = Option.is_some parameter.name in
  let needs_named_parameters =
    List.exists (fun (clause : Syntax.clause) ->
        match clause.kind with
        | Requires _ | Ensures _ | Modifies _ -> true
        | Views targets -> targets <> []
        | Uses _ | Decreases _ | Cost _ | Clause_error -> false)
  in
  let span = (Cursor.lookup_token cursor start).span in
  if needs_named_parameters clauses then
    begin if not (List.for_all is_named parameters) then
      Cursor.report cursor span Function_type_needs_names
    end
  else if List.exists is_named parameters then Cursor.report cursor span Function_type_extra_names;
  { parameters; return_type; clauses; may_modify_captures }

and parse_tuple_type_rest cursor ~closer first =
  let rec collect acc =
    if Cursor.index cursor >= closer then List.rev acc
    else
      let element = parse_type_expression cursor in
      let acc = element :: acc in
      if Cursor.accept_punctuation cursor Comma then collect acc
      else if Cursor.index cursor < closer then Cursor.fail cursor (Token_punctuation (Close Paren))
      else List.rev acc
  in
  if Cursor.index cursor >= closer then Cursor.fail cursor Type_name;
  collect [ first ]

and parse_parenthesized_type cursor =
  let start = Cursor.index cursor in
  let closer = Cursor.lookup_closer cursor start in
  Cursor.advance cursor;
  match
    if Cursor.is_keyword cursor Fn then
      let element_start = Cursor.index cursor in
      let function_type = parse_function_type cursor ~clauses:true in
      if
        function_type.clauses = []
        && (not function_type.may_modify_captures)
        && Cursor.accept_punctuation cursor Comma
      then
        let first = Atoms.make_type_node cursor element_start (Function_type function_type) in
        Syntax.Tuple_type (parse_tuple_type_rest cursor ~closer first)
      else begin
        if function_type.clauses = [] && not function_type.may_modify_captures then begin
          Cursor.report cursor (Cursor.lookup_token cursor start).span Parenthesized_type;
          raise Cursor.Failed
        end;
        if Cursor.index cursor < closer then Cursor.fail cursor Function_type_clauses_end;
        Function_type function_type
      end
    else
      let first = parse_type_expression cursor in
      if Cursor.accept_punctuation cursor Comma then
        Syntax.Tuple_type (parse_tuple_type_rest cursor ~closer first)
      else begin
        Cursor.report cursor (Cursor.lookup_token cursor start).span Parenthesized_type;
        raise Cursor.Failed
      end
  with
  | kind ->
      Cursor.skip_to cursor (closer + 1);
      Atoms.make_type_node cursor start kind
  | exception Cursor.Failed ->
      Cursor.skip_to cursor (closer + 1);
      Atoms.make_type_node cursor start Type_error

and parse_bounds cursor = Cursor.parse_separated cursor ~separator:Plus parse_path_type

and parse_generics cursor : Syntax.generic_parameter list =
  if Cursor.is_punctuation cursor Less then begin
    skip_angle_brackets cursor;
    []
  end
  else if not (Cursor.is_punctuation cursor (Open Square)) then []
  else
    let start = Cursor.index cursor in
    let parameters =
      Cursor.parse_bracketed cursor ~parse_item:parse_generic_parameter ~recover:(fun span ->
          { kind = Generic_error; id = Cursor.allocate_id cursor span })
    in
    if parameters = [] then begin
      Cursor.report cursor (Cursor.lookup_token cursor start).span Empty_generic_parameters;
      raise Cursor.Failed
    end;
    parameters

and parse_generic_parameter cursor : Syntax.generic_parameter =
  let start = Cursor.index cursor in
  let kind =
    match Cursor.peek_kind cursor with
    | Upper _ ->
        let name = Atoms.make_name cursor (Cursor.take cursor) in
        Syntax.Type_parameter
          (name, if Cursor.accept_punctuation cursor Colon then parse_bounds cursor else [])
    | Lower _ ->
        let name = Atoms.make_name cursor (Cursor.take cursor) in
        Cursor.expect_punctuation cursor Colon;
        Value_parameter (name, parse_type_expression cursor)
    | _ -> Cursor.fail cursor Generic_parameter
  in
  { kind; id = Cursor.allocate_id_from cursor start }

and parse_path_type_list cursor = Cursor.parse_separated cursor ~separator:Comma parse_path_type

and parse_capability_reference cursor : Syntax.capability_reference =
  let start = Cursor.index cursor in
  let kind =
    match (Cursor.peek_kind cursor, Cursor.peek_ahead cursor 1, Cursor.peek_ahead cursor 2) with
    | Keyword Self_type, _, _ ->
        Cursor.advance cursor;
        if not (Cursor.accept_punctuation cursor Dot) then Cursor.fail cursor Self_capability_set;
        Syntax.Self_capabilities (Atoms.parse_upper_name cursor Self_associated_capability_set)
    | Upper _, Punctuation Dot, Upper _ ->
        let parameter = Atoms.make_name cursor (Cursor.take cursor) in
        Cursor.advance cursor;
        Associated_capabilities (parameter, Atoms.parse_upper_name cursor Associated_capability_set)
    | word, Upper _, _ when Contextual_keyword.of_token word = Some Generic ->
        Cursor.advance cursor;
        Generic_capability (Atoms.parse_upper_name cursor Capability_parameter_name)
    | _ -> Capability_path (parse_path_type cursor)
  in
  { kind; id = Cursor.allocate_id_from cursor start }

and parse_capability_list cursor =
  Cursor.parse_separated cursor ~separator:Comma parse_capability_reference

and parse_capability_uses cursor =
  Cursor.parse_separated cursor ~separator:Comma (fun cursor : Syntax.capability_use ->
      let capability = parse_capability_reference cursor in
      if Contextual_keyword.accept_after_optional_newline cursor Unless then (
        let atoms = parse_condition_atoms cursor in
        let bounds =
          List.filter_map (function `Bound bound -> Some bound | `Value _ -> None) atoms
        and values =
          List.filter_map (function `Value value -> Some value | `Bound _ -> None) atoms
        in
        List.iter
          (fun (value : Syntax.expression) ->
            match value.kind with
            | Return _ | Echo _ ->
                Cursor.report cursor (Cursor.read_file_span cursor value.id) Lowest_operand
            | _ -> ())
          values;
        { capability; unless = bounds; unless_values = values })
      else { capability; unless = []; unless_values = [] })

and parse_condition_after cursor (keyword : Contextual_keyword.t) =
  if Contextual_keyword.accept_after_optional_newline cursor keyword then
    List.filter_map
      (function
        | `Bound bound -> Some bound
        | `Value (value : Syntax.expression) ->
            Cursor.report cursor
              (Cursor.read_span cursor value.id |> Cursor.make_file_span cursor)
              Value_condition_in_when;
            None)
      (parse_condition_atoms cursor)
  else []

and is_bound_atom cursor =
  let rec skip_arguments offset depth =
    match Cursor.peek_ahead cursor offset with
    | Punctuation (Open Square) -> skip_arguments (offset + 1) (depth + 1)
    | _ when depth = 0 -> offset
    | Punctuation (Close Square) when depth = 1 -> offset + 1
    | Punctuation (Close Square) -> skip_arguments (offset + 1) (depth - 1)
    | End_of_file -> offset
    | _ -> skip_arguments (offset + 1) depth
  in
  let rec skip_projections offset =
    match (Cursor.peek_ahead cursor offset, Cursor.peek_ahead cursor (offset + 1)) with
    | Punctuation Dot, Upper _ -> skip_projections (offset + 2)
    | _ -> offset
  in
  match Cursor.peek_kind cursor with
  | Upper _ | Keyword Self_type ->
      Cursor.peek_ahead cursor (skip_projections (skip_arguments 1 0)) = Punctuation Colon
  | _ -> false

and parse_condition_atoms cursor =
  Cursor.parse_separated cursor ~separator:And_and (fun cursor ->
      if is_bound_atom cursor then begin
        let start = Cursor.index cursor in
        let subject = parse_type_expression cursor in
        Cursor.expect_punctuation cursor Colon;
        let bounds = parse_bounds cursor in
        `Bound { Syntax.subject; bounds; id = Cursor.allocate_id_from cursor start }
      end
      else
        `Value
          (Cursor.run_nested cursor (fun cursor ->
               parse_binary cursor ~level:(rank_binary (Connective And) + 1) ~open_range:false)))

and parse_expression_list cursor =
  Cursor.parse_separated cursor ~separator:Comma (fun cursor -> parse_expression cursor)

and parse_viewed_targets cursor : Syntax.viewed_target list =
  let next_after = Cursor.peek_ahead cursor 1 in
  if
    Contextual_keyword.is cursor Nothing
    && next_after <> Punctuation Comma && next_after <> Punctuation Dot
  then begin
    Cursor.advance cursor;
    []
  end
  else
    Cursor.parse_separated cursor ~separator:Comma (fun cursor ->
        let start = Cursor.index cursor in
        let carried_only =
          if Cursor.is cursor (Keyword In) then begin
            Cursor.advance cursor;
            true
          end
          else false
        in
        let path = parse_expression cursor in
        { Syntax.carried_only; path; id = Cursor.allocate_id_from cursor start })

and reject_repeated_clause cursor ~start clauses (clause : Syntax.clause) =
  let reject_repeated is_same problem =
    if List.exists (fun (earlier : Syntax.clause) -> is_same earlier.kind) clauses then
      Cursor.report cursor (Cursor.lookup_token cursor start).span problem
  in
  match clause.kind with
  | Uses _ -> reject_repeated (function Uses _ -> true | _ -> false) Repeated_uses
  | Decreases _ -> reject_repeated (function Decreases _ -> true | _ -> false) Repeated_decreases
  | Modifies _ -> reject_repeated (function Modifies _ -> true | _ -> false) Repeated_modifies
  | Views _ -> reject_repeated (function Views _ -> true | _ -> false) Repeated_views
  | Requires _ | Ensures _ | Cost _ | Clause_error -> ()

and parse_clauses cursor ~in_function_type =
  let rec gather clauses =
    let next_kind =
      if Cursor.is cursor Newline then Cursor.peek_ahead cursor 1 else Cursor.peek_kind cursor
    in
    match Contextual_keyword.of_token next_kind with
    | Some Decreases when in_function_type ->
        if Cursor.is cursor Newline then Cursor.advance cursor;
        Cursor.fail cursor (Function_type_clause "decreases")
    | Some (Uses | Requires | Ensures | Decreases | Modifies | Views | Cost) ->
        if Cursor.is cursor Newline then Cursor.advance cursor;
        let start = Cursor.index cursor in
        let clause =
          if in_function_type then parse_clause cursor
          else
            match parse_clause cursor with
            | clause -> clause
            | exception Cursor.Failed ->
                let rec skip () =
                  match Cursor.peek_kind cursor with
                  | kind when is_clause_keyword kind -> ()
                  | Punctuation (Open Curly) | End_of_file -> ()
                  | Newline
                    when Cursor.peek_ahead cursor 1 = Punctuation (Open Curly)
                         || is_clause_keyword (Cursor.peek_ahead cursor 1) ->
                      ()
                  | _ ->
                      Cursor.skip_one cursor;
                      skip ()
                in
                skip ();
                { kind = Clause_error; condition = []; id = Cursor.allocate_id_from cursor start }
        in
        reject_repeated_clause cursor ~start clauses clause;
        gather (clause :: clauses)
    | _ -> List.rev clauses
  in
  gather []

and parse_signature_clauses cursor = parse_clauses cursor ~in_function_type:false

and parse_clause cursor : Syntax.clause =
  let start = Cursor.index cursor in
  let keyword = Cursor.take cursor in
  let kind =
    match Contextual_keyword.of_token keyword.kind with
    | Some Uses -> Syntax.Uses (parse_capability_uses cursor)
    | Some Requires -> Requires (parse_expression cursor)
    | Some Ensures -> Ensures (parse_expression cursor)
    | Some Decreases -> Decreases (parse_expression_list cursor)
    | Some Modifies -> Modifies (parse_expression_list cursor)
    | Some Views -> Views (parse_viewed_targets cursor)
    | Some Cost -> Cost (parse_cost cursor)
    | _ -> Cursor.fail cursor Clause
  in
  let condition =
    match kind with
    | Uses _ ->
        if Contextual_keyword.is_after_optional_newline cursor When then begin
          if Cursor.is cursor Newline then Cursor.advance cursor;
          Cursor.fail cursor Uses_separator
        end
        else []
    | Modifies _ ->
        if Contextual_keyword.is_after_optional_newline cursor When then begin
          if Cursor.is cursor Newline then Cursor.advance cursor;
          Cursor.fail cursor Modifies_separator
        end
        else []
    | Views _ ->
        if Contextual_keyword.is_after_optional_newline cursor When then begin
          if Cursor.is cursor Newline then Cursor.advance cursor;
          Cursor.fail cursor Views_separator
        end
        else []
    | Requires _ | Ensures _ | Decreases _ | Cost _ | Clause_error ->
        parse_condition_after cursor When
  in
  { kind; condition; id = Cursor.allocate_id_from cursor start }

and parse_cost cursor =
  let amortized_word =
    match (Contextual_keyword.of_token (Cursor.peek_kind cursor), Cursor.peek_ahead cursor 1) with
    | Some Amortized, Lower _ -> Some (Cursor.take cursor)
    | _ -> None
  in
  let amortized = Option.is_some amortized_word in
  let expected_word =
    match (Contextual_keyword.of_token (Cursor.peek_kind cursor), Cursor.peek_ahead cursor 1) with
    | Some Expected, Lower _ -> Some (Cursor.take cursor)
    | _ -> None
  in
  let expected = Option.is_some expected_word in
  if Contextual_keyword.of_token (Cursor.peek_kind cursor) = Some Potential then begin
    Cursor.report cursor (Cursor.peek cursor).span Misplaced_potential;
    raise Cursor.Failed
  end;
  let resource =
    match
      Contextual_keyword.expect cursor ~accepted:Contextual_keyword.resources
        ~category:Resource_word ~expected:Resource
    with
    | Metric metric -> Syntax.Metric metric
    | _ -> Calls (parse_call_target cursor)
  in
  let bound =
    match Cursor.peek_kind cursor with
    | Punctuation Less_equal ->
        Cursor.advance cursor;
        Syntax.At_most (parse_expression cursor)
    | Punctuation Equal_equal ->
        Cursor.advance cursor;
        Exactly (parse_expression cursor)
    | _ ->
        ignore
          (Contextual_keyword.expect cursor ~accepted:[ O ] ~suggested:[ O ] ~category:Bound_word
             ~expected:Cost_bound);
        Big_o (parse_parenthesized_expression cursor)
  in
  (match (amortized_word, resource, bound) with
  | Some word, (Calls _ | Metric _), (At_most _ | Exactly _) | Some word, Calls _, Big_o _ ->
      Cursor.report cursor word.span Amortized_bound
  | Some _, Metric _, Big_o _ | None, _, _ -> ());
  (match (expected_word, resource, bound) with
  | Some word, (Calls _ | Metric _), (At_most _ | Exactly _) | Some word, Calls _, Big_o _ ->
      Cursor.report cursor word.span Expected_bound
  | Some _, Metric _, Big_o _ | None, _, _ -> ());
  { amortized; expected; resource; bound }

and parse_call_target cursor =
  let opener = Cursor.index cursor in
  if not (Cursor.is_punctuation cursor (Open Paren)) then Cursor.fail cursor Open_paren_after_calls;
  let closer = Cursor.lookup_closer cursor opener in
  Cursor.advance cursor;
  let target =
    match (Cursor.peek_kind cursor, Cursor.peek_ahead cursor 1) with
    | Lower _, next when next <> Punctuation Dot ->
        Syntax.Call_parameter (Atoms.make_name cursor (Cursor.take cursor))
    | _ ->
        let capability = parse_path_type cursor in
        if Cursor.accept_punctuation cursor Dot then
          Call_method (capability, Atoms.lower_name cursor Method_name)
        else Call_capability capability
  in
  if Cursor.index cursor < closer then Cursor.fail cursor Calls_target_end;
  Cursor.skip_to cursor (closer + 1);
  target

and parse_parenthesized_expression cursor =
  let opener = Cursor.index cursor in
  if not (Cursor.is_punctuation cursor (Open Paren)) then
    Cursor.fail cursor (Token_punctuation (Open Paren));
  let closer = Cursor.lookup_closer cursor opener in
  Cursor.advance cursor;
  let value = parse_expression cursor in
  if Cursor.index cursor < closer then Cursor.fail cursor (Token_punctuation (Close Paren));
  Cursor.skip_to cursor (closer + 1);
  value

and parse_expression ?(open_range = false) cursor =
  Cursor.run_nested cursor (fun cursor ->
      let start = Cursor.index cursor in
      let value = parse_pipes cursor start (parse_binary cursor ~level:0 ~open_range) in
      match Cursor.peek cursor with
      | { kind = Punctuation Question; _ } when coalescing_follows cursor ->
          parse_coalescing cursor start
      | { kind = Punctuation Question; _ } as question -> (
          match conditional_follows cursor with
          | true ->
              Cursor.advance cursor;
              parse_conditional cursor start question
          | false -> value)
      | _ -> value)

and parse_pipes cursor start (value : Syntax.expression) =
  match Cursor.peek cursor with
  | { kind = Foreign Pipe_greater; _ } as operator ->
      Cursor.advance cursor;
      ignore (parse_binary cursor ~level:0 ~open_range:false);
      Habits.pipe_operator cursor ~operator;
      parse_pipes cursor start (Atoms.make_error_expression cursor start)
  | _ -> value

and parse_coalescing cursor start =
  let first = Cursor.take cursor in
  let second = Cursor.take cursor in
  ignore (parse_binary cursor ~level:0 ~open_range:false);
  Habits.report_null_coalescing cursor ~first ~second;
  Atoms.make_error_expression cursor start

and parse_binary cursor ~level ~open_range =
  let start = Cursor.index cursor in
  let left =
    match Cursor.peek_kind cursor with
    | Punctuation ((Dot_dot | Dot_dot_equal) as range) when level <= range_level ->
        let token = Cursor.take cursor in
        if not open_range then open_range_error cursor token Syntax_catalog.Parsing.Range_start;
        let stop =
          parse_range_stop cursor ~open_range ~inclusive:(range = Dot_dot_equal) ~operator:token
        in
        Atoms.make_expression_node cursor start
          (Range
             {
               start = None;
               operator_id =
                 Cursor.allocate_id cursor (Cursor.make_definition_span cursor token.span);
               stop;
               inclusive = range = Dot_dot_equal;
             })
    | _ -> parse_prefix cursor
  in
  let rec climb ~chain_length (left : Syntax.expression) =
    match find_operator (Cursor.peek_kind cursor) with
    | Some operator when rank_operator operator >= level -> (
        Cursor.check_chain_length cursor ~chain_length;
        let climb = climb ~chain_length:(chain_length + 1) in
        let operator_token = Cursor.take cursor in
        let operator_id =
          Cursor.allocate_id cursor (Cursor.make_definition_span cursor operator_token.span)
        in
        match operator with
        | Binary_operator operator ->
            let right = parse_binary cursor ~level:(rank_binary operator + 1) ~open_range:false in
            climb
              (Atoms.make_expression_node cursor start
                 (Binary { operator; operator_id; left; right }))
        | Is_operator ->
            let pattern = Parse_pattern.parse_pattern cursor in
            climb
              (Atoms.make_expression_node cursor start (Is { value = left; operator_id; pattern }))
        | Range_operator inclusive ->
            let stop = parse_range_stop cursor ~open_range ~inclusive ~operator:operator_token in
            climb
              (Atoms.make_expression_node cursor start
                 (Range { start = Some left; operator_id; stop; inclusive })))
    | _ -> (
        match Cursor.peek cursor with
        | { kind = Foreign Star_star; _ } as power ->
            Cursor.check_chain_length cursor ~chain_length;
            Habits.report_power_operator cursor ~operator:power;
            Cursor.advance cursor;
            ignore (parse_prefix cursor);
            climb ~chain_length:(chain_length + 1) (Atoms.make_error_expression cursor start)
        | _ -> left)
  in
  climb ~chain_length:0 left

and parse_range_stop cursor ~open_range ~inclusive ~(operator : Token.t) =
  match Cursor.peek_kind cursor with
  | Punctuation (Close Square | Comma) when open_range ->
      if inclusive then Cursor.report cursor operator.span Inclusive_range_without_end;
      None
  | kind when Atoms.begins_expression kind ->
      Some (parse_binary cursor ~level:(range_level + 1) ~open_range:false)
  | _ ->
      open_range_error cursor operator Syntax_catalog.Parsing.Range_stop;
      None

and open_range_error cursor (token : Token.t) part =
  Cursor.report cursor token.span (Open_range_outside_brackets part);
  raise Cursor.Failed

and parse_prefix cursor : Syntax.expression =
  let start = Cursor.index cursor in
  let value =
    match Cursor.peek_kind cursor with
    | Punctuation Minus -> parse_prefix_operator cursor start Syntax.Negate
    | Punctuation Bang -> parse_prefix_operator cursor start Not
    | Punctuation Tilde -> parse_prefix_operator cursor start Complement
    | Keyword Mut ->
        Cursor.advance cursor;
        Atoms.make_expression_node cursor start (Mode (Mut, parse_postfix cursor))
    | Keyword Own ->
        Cursor.advance cursor;
        Atoms.make_expression_node cursor start (Mode (Own, parse_postfix cursor))
    | Keyword (Forall | Exists) -> parse_quantified cursor
    | Keyword Echo ->
        Cursor.advance cursor;
        Atoms.make_expression_node cursor start (Echo (parse_expression cursor))
    | Keyword Return ->
        Cursor.advance cursor;
        let value =
          if Atoms.begins_expression (Cursor.peek_kind cursor) then Some (parse_expression cursor)
          else None
        in
        Atoms.make_expression_node cursor start (Return value)
    | Foreign Minus_minus ->
        let operator = Cursor.take cursor in
        ignore (Cursor.run_nested cursor parse_prefix);
        Habits.report_double_negation cursor ~operator;
        Atoms.make_error_expression cursor start
    | Punctuation Ampersand ->
        let ampersand = Cursor.take cursor in
        Habits.report_address_of cursor ~ampersand ~next:(Cursor.peek cursor);
        Cursor.run_nested cursor parse_prefix
    | Punctuation (Bar | Or_or) -> parse_closure_bars cursor
    | _ -> parse_postfix cursor
  in
  match Cursor.peek_kind cursor with
  | Lower "as" -> (
      let next = Cursor.lookup_token cursor (Cursor.index cursor + 1) in
      match next.kind with
      | Newline | End_of_file -> value
      | _ when next.line_break_before -> value
      | _ ->
          let as_token = Cursor.take cursor in
          let target = parse_type_expression cursor in
          Habits.report_as_conversion cursor ~as_token ~target;
          Atoms.make_error_expression cursor start)
  | _ -> value

and parse_prefix_operator cursor start operator =
  Cursor.advance cursor;
  let operand = Cursor.run_nested cursor parse_prefix in
  Atoms.make_expression_node cursor start (Prefix (operator, operand))

and parse_quantified cursor =
  let start = Cursor.index cursor in
  let quantifier =
    if (Cursor.take cursor).kind = Keyword Forall then Language.Quantifier.Forall else Exists
  in
  let binder =
    match (Cursor.peek_kind cursor, Cursor.peek_ahead cursor 1) with
    | Lower _, Punctuation Colon ->
        let name = Atoms.make_name cursor (Cursor.take cursor) in
        Cursor.advance cursor;
        Syntax.Binder_type (name, parse_type_expression cursor)
    | _ ->
        let pattern = Parse_pattern.parse_pattern cursor in
        Cursor.expect_keyword cursor In;
        Binder_in (pattern, parse_expression cursor)
  in
  Cursor.expect_punctuation cursor Fat_arrow;
  Atoms.make_expression_node cursor start
    (Quantified { quantifier; binder; body = parse_expression cursor })

and parse_closure_bars cursor =
  let start = Cursor.index cursor in
  let opening = Cursor.take cursor in
  if opening.kind <> Punctuation Or_or then begin
    let rec skip_parameters () =
      if Cursor.is_punctuation cursor Bar then Cursor.advance cursor
      else begin
        ignore (Parse_pattern.parse_primary cursor);
        if not (Cursor.is_punctuation cursor Bar) then Cursor.expect_punctuation cursor Comma;
        skip_parameters ()
      end
    in
    skip_parameters ()
  end;
  ignore (parse_expression cursor);
  Habits.report_closure_bars cursor ~opening;
  Atoms.make_error_expression cursor start

and parse_postfix cursor : Syntax.expression =
  let start = Cursor.index cursor in
  let rec with_postfixes ~chain_length (value : Syntax.expression) =
    let with_postfixes value =
      Cursor.check_chain_length cursor ~chain_length;
      with_postfixes ~chain_length:(chain_length + 1) value
    in
    match Cursor.peek_kind cursor with
    | Punctuation Dot -> (
        Cursor.advance cursor;
        match Cursor.peek_kind cursor with
        | Lower _ ->
            let name = Atoms.make_name cursor (Cursor.take cursor) in
            with_postfixes (Atoms.make_expression_node cursor start (Member (value, name)))
        | Upper _ ->
            let name = Atoms.make_name cursor (Cursor.take cursor) in
            with_postfixes
              (parse_type_name_habits cursor start
                 (Atoms.make_expression_node cursor start (Member (value, name))))
        | Integer _ | Float _ -> Habits.report_tuple_field cursor ~field:(Cursor.peek cursor)
        | _ -> Cursor.fail cursor Name_after_dot)
    | Punctuation (Open Square) ->
        if Cursor.peek_ahead cursor 1 = Punctuation (Close Square) then begin
          Cursor.advance cursor;
          Cursor.fail cursor Index_or_type_arguments
        end;
        let opener = Cursor.index cursor in
        let items =
          Cursor.parse_bracketed cursor ~parse_item:parse_bracket_item ~recover:(fun span ->
              Syntax.Item { kind = Expression_error; id = Cursor.allocate_id cursor span })
        in
        let is_open_range = function
          | Syntax.Item { kind = Range { start = None; _ } | Range { stop = None; _ }; _ } -> true
          | _ -> false
        in
        (match items with
        | [ item ] when is_open_range item -> (
            match Cursor.lookup_token cursor (Cursor.lookup_closer cursor opener - 1) with
            | { kind = Punctuation Comma; span; _ } -> Cursor.report cursor span Open_range_comma
            | _ -> ())
        | _ -> ());
        if List.compare_length_with items 1 > 0 then
          List.iter
            (function
              | Syntax.Item
                  {
                    kind =
                      Range { start = None; operator_id; _ } | Range { stop = None; operator_id; _ };
                    _;
                  } ->
                  Cursor.report cursor
                    (Cursor.read_file_span cursor operator_id)
                    Open_range_with_items
              | _ -> ())
            items;
        with_postfixes (Atoms.make_expression_node cursor start (Bracket (value, items)))
    | Punctuation (Open Paren) ->
        let arguments = parse_arguments cursor in
        with_postfixes (Atoms.make_expression_node cursor start (Call (value, arguments)))
    | Foreign Colon_colon ->
        Cursor.advance cursor;
        with_postfixes (parse_turbofish cursor start)
    | Punctuation Question when coalescing_follows cursor -> value
    | Punctuation Question when not (conditional_follows cursor) ->
        Cursor.advance cursor;
        with_postfixes (Atoms.make_expression_node cursor start (Try value))
    | Keyword With ->
        Cursor.advance cursor;
        if not (Cursor.is_punctuation cursor (Open Paren)) then
          Cursor.fail cursor Open_paren_after_with;
        let updates =
          Cursor.parse_bracketed cursor ~parse_item:update ~recover:(fun span ->
              { kind = Update_error; id = Cursor.allocate_id cursor span })
        in
        with_postfixes (Atoms.make_expression_node cursor start (With (value, updates)))
    | _ -> value
  in
  with_postfixes ~chain_length:0 (parse_primary cursor)

and conditional_follows cursor =
  match Cursor.peek_ahead cursor 1 with
  | Punctuation (Open _ | Minus | Dot_dot | Dot_dot_equal) -> false
  | kind -> Atoms.begins_expression kind && Option.is_none (find_proof_method cursor ~offset:1)

and find_proof_method cursor ~offset : Language.Proof_method.t option =
  match
    ( Contextual_keyword.of_token (Cursor.peek_ahead cursor offset),
      Contextual_keyword.of_token (Cursor.peek_ahead cursor (offset + 1)) )
  with
  | Some By, Some Bit_vector -> Some Bit_vector
  | Some By, Some Evaluation -> Some Evaluation
  | _ -> None

and parse_conditional cursor start question =
  ignore (parse_expression cursor);
  Cursor.expect_punctuation cursor Colon;
  ignore (parse_expression cursor);
  Habits.report_conditional cursor ~question;
  Atoms.make_error_expression cursor start

and parse_bracket_item cursor =
  match (Cursor.peek_kind cursor, Cursor.peek_ahead cursor 1) with
  | Upper _, Punctuation Equal ->
      let name = Atoms.make_name cursor (Cursor.take cursor) in
      Cursor.advance cursor;
      Item_constraint (name, parse_type_expression cursor)
  | Keyword View, _ -> Item_type (parse_type_expression cursor)
  | Punctuation (Open Paren), _ when has_view_tuple_element cursor ~opener:(Cursor.index cursor) ->
      Item_type (parse_type_expression cursor)
  | _ -> Item (parse_expression cursor ~open_range:true)

and parse_arguments cursor =
  Cursor.parse_bracketed cursor ~parse_item:parse_argument ~recover:(fun span ->
      {
        Syntax.label = None;
        value = { kind = Expression_error; id = Cursor.allocate_id cursor span };
      })

and parse_argument cursor =
  match (Cursor.peek_kind cursor, Cursor.peek_ahead cursor 1) with
  | Lower _, Punctuation Colon ->
      let label = Atoms.make_name cursor (Cursor.take cursor) in
      Cursor.advance cursor;
      { label = Some label; value = parse_expression cursor }
  | _ -> { label = None; value = parse_expression cursor }

and update cursor : Syntax.update =
  let start = Cursor.index cursor in
  let first = parse_expression cursor in
  let rec read_path (written : Syntax.expression) =
    match written.kind with
    | Name last -> Some [ last ]
    | Member (base, field) -> Option.map (fun path -> path @ [ field ]) (read_path base)
    | _ -> None
  in
  let path, value =
    if Cursor.accept_punctuation cursor Colon then (
      match read_path first with
      | Some path -> (path, parse_expression cursor)
      | None ->
          Cursor.report cursor (Cursor.read_file_span cursor first.id) Update_label;
          raise Cursor.Failed)
    else ([], first)
  in
  { kind = Update { path; value }; id = Cursor.allocate_id_from cursor start }

and parse_primary cursor : Syntax.expression =
  let start = Cursor.index cursor in
  let parse_simple kind =
    Cursor.advance cursor;
    Atoms.make_expression_node cursor start kind
  in
  match Cursor.peek_kind cursor with
  | Integer value -> parse_simple (Integer value)
  | Float value -> parse_simple (Float value)
  | String literal ->
      Atoms.make_expression_node cursor start
        (String (parse_string_literal cursor ~start ~modules:[] literal))
  | Keyword True -> parse_simple True
  | Keyword False -> parse_simple False
  | Keyword Todo -> parse_keyword_macro cursor (parse_simple Todo)
  | Keyword Unreachable -> parse_keyword_macro cursor (parse_simple Unreachable)
  | Keyword Break -> parse_simple Break
  | Keyword Continue -> parse_simple Continue
  | Keyword Self_value -> parse_simple Self_value
  | Keyword Self_type -> parse_simple Self_type_value
  | Lower _ | Upper _ -> parse_name_expression cursor start
  | Punctuation (Open Paren) -> (
      let closer = Cursor.lookup_closer cursor start in
      Cursor.advance cursor;
      match
        let first = parse_expression cursor in
        if Cursor.accept_punctuation cursor Comma then (
          if Cursor.index cursor >= closer then Cursor.fail cursor Expression;
          let rec collect acc =
            if Cursor.index cursor >= closer then List.rev acc
            else
              let element = parse_expression cursor in
              let acc = element :: acc in
              if Cursor.accept_punctuation cursor Comma then collect acc
              else if Cursor.index cursor < closer then
                Cursor.fail cursor (Token_punctuation (Close Paren))
              else List.rev acc
          in
          Syntax.Tuple_expression (collect [ first ]))
        else begin
          if Cursor.index cursor < closer then Cursor.fail cursor (Token_punctuation (Close Paren));
          Syntax.Parenthesized first
        end
      with
      | kind ->
          Cursor.skip_to cursor (closer + 1);
          Atoms.make_expression_node cursor start kind
      | exception Cursor.Failed ->
          Cursor.skip_to cursor (closer + 1);
          Atoms.make_error_expression cursor start)
  | Punctuation (Open Square) -> parse_collection cursor
  | Punctuation (Open Curly) -> Atoms.make_expression_node cursor start (Block (parse_block cursor))
  | Keyword Fn -> parse_lambda cursor
  | Keyword If -> parse_if_expression cursor
  | Keyword Match -> match_expression cursor
  | Keyword Provide ->
      Cursor.advance cursor;
      let implementations = parse_expression_list cursor in
      Atoms.make_expression_node cursor start
        (Provide { implementations; body = parse_body cursor })
  | _ -> Cursor.fail cursor Expression

and parse_name_expression cursor start =
  match Cursor.peek_kind cursor with
  | Lower _ when tagged_string_follows_path cursor ->
      let modules = Atoms.parse_module_prefix cursor in
      let literal =
        match Cursor.peek_kind cursor with
        | String literal -> literal
        | _ -> Cursor.fail cursor Tagged_string
      in
      Atoms.make_expression_node cursor start
        (String (parse_string_literal cursor ~start ~modules literal))
  | Lower _ ->
      let token = Cursor.take cursor in
      let name = Atoms.make_name cursor token in
      if macro_follows cursor ~name_stop:token.span.stop then parse_macro cursor start name
      else Atoms.make_expression_node cursor start (Name name)
  | _ ->
      let name = Atoms.parse_upper_name cursor Name in
      parse_type_name_habits cursor start (Atoms.make_expression_node cursor start (Name name))

and tagged_string_follows_path cursor =
  let rec scan offset =
    match (Cursor.peek_ahead cursor offset, Cursor.peek_ahead cursor (offset + 1)) with
    | Punctuation Dot, Lower _ -> scan (offset + 2)
    | Punctuation Dot, String { tag = Some _; _ } -> true
    | _ -> false
  in
  scan 1

and parse_type_name_habits cursor start (type_name : Syntax.expression) =
  let value = parse_angle_arguments cursor start type_name in
  if brace_record_follows cursor then parse_brace_record cursor start else value

and parse_angle_arguments cursor start (value : Syntax.expression) =
  let follows_closer closer =
    match (Cursor.lookup_token cursor (closer + 1)).kind with
    | Punctuation (Dot | Open Paren) -> true
    | _ -> false
  in
  match if Cursor.is_punctuation cursor Less then Cursor.find_angle_closer cursor else None with
  | Some closer when follows_closer closer ->
      skip_angle_brackets cursor;
      Atoms.make_error_expression cursor start
  | _ -> value

and parse_macro cursor start (name : Syntax.name) =
  let bang = Cursor.take cursor in
  let opening = Cursor.peek cursor in
  Habits.report_macro_call cursor ~name ~bang;
  (match opening.kind with
  | Punctuation (Open Square) -> ignore (parse_collection cursor)
  | _ -> ignore (parse_arguments cursor));
  Atoms.make_error_expression cursor start

and parse_keyword_macro cursor (value : Syntax.expression) =
  if macro_follows cursor ~name_stop:(Cursor.compute_previous_stop cursor) then begin
    let bang = Cursor.take cursor in
    let closer = Cursor.lookup_closer cursor (Cursor.index cursor) in
    Habits.report_keyword_macro cursor ~bang;
    Cursor.skip_to cursor (closer + 1)
  end;
  value

and brace_record_follows cursor =
  let opening = Cursor.peek cursor in
  opening.kind = Punctuation (Open Curly)
  && (not opening.line_break_before)
  &&
  match (Cursor.peek_ahead cursor 1, Cursor.peek_ahead cursor 2) with
  | Lower _, Punctuation Colon -> true
  | _ -> false

and parse_brace_record cursor start =
  let opening = Cursor.peek cursor in
  let closer = Cursor.lookup_closer cursor (Cursor.index cursor) in
  Cursor.advance cursor;
  let rec skip_arguments () =
    if Cursor.index cursor < closer then begin
      ignore (parse_argument cursor);
      if Cursor.index cursor < closer then Cursor.expect_punctuation cursor Comma;
      skip_arguments ()
    end
  in
  skip_arguments ();
  Cursor.skip_to cursor (closer + 1);
  Habits.report_brace_record cursor ~opening;
  Atoms.make_error_expression cursor start

and parse_turbofish cursor start =
  let less = Cursor.take cursor in
  ignore (Cursor.parse_separated cursor ~separator:Comma parse_type_expression);
  if not (Cursor.is_punctuation cursor Greater) then Cursor.fail cursor Type_arguments_end;
  Cursor.advance cursor;
  Habits.report_turbofish cursor ~less;
  Atoms.make_error_expression cursor start

and parse_string_literal cursor ~start ~modules literal =
  Atoms.make_string_literal cursor ~start ~modules literal
    ~parse_interpolation:(parse_interpolation cursor)

and parse_interpolation cursor (inner : Token.interpolation) : Syntax.expression =
  let nested = Cursor.enter_interpolation cursor inner in
  if Cursor.is_at_end nested then
    {
      kind = Expression_error;
      id = Cursor.allocate_id cursor (Cursor.make_definition_span cursor inner.span);
    }
  else
    match
      let value = parse_expression nested in
      if not (Cursor.is_at_end nested) then Cursor.fail nested Interpolation_end;
      value
    with
    | value -> value
    | exception Cursor.Failed ->
        {
          kind = Expression_error;
          id = Cursor.allocate_id cursor (Cursor.make_definition_span cursor inner.span);
        }

and parse_collection cursor =
  let start = Cursor.index cursor in
  match (Cursor.peek_ahead cursor 1, Cursor.peek_ahead cursor 2) with
  | Punctuation Colon, Punctuation (Close Square) ->
      Cursor.advance cursor;
      Cursor.advance cursor;
      Cursor.advance cursor;
      Atoms.make_expression_node cursor start (Map [])
  | _ -> (
      let parse_element cursor =
        let key = parse_expression cursor in
        let value =
          if Cursor.accept_punctuation cursor Colon then Some (parse_expression cursor) else None
        in
        (key, value)
      in
      let elements =
        Cursor.parse_bracketed cursor ~parse_item:parse_element ~recover:(fun span ->
            ({ kind = Expression_error; id = Cursor.allocate_id cursor span }, None))
      in
      let is_error ((key : Syntax.expression), _) = key.kind = Expression_error in
      let entries =
        List.filter_map (fun (key, value) -> Option.map (fun value -> (key, value)) value) elements
      in
      match elements with
      | first :: _ when (not (is_error first)) && snd first <> None ->
          if List.length entries = List.length elements then
            Atoms.make_expression_node cursor start (Map entries)
          else
            parse_mixed_collection cursor start
              (List.find (fun (_, value) -> value = None) elements)
      | _ -> (
          match List.find_opt (fun (_, value) -> value <> None) elements with
          | None -> Atoms.make_expression_node cursor start (List (List.map fst elements))
          | Some entry -> parse_mixed_collection cursor start entry))

and parse_mixed_collection cursor start ((key : Syntax.expression), _) =
  Cursor.report cursor (Cursor.read_file_span cursor key.id) Mixed_collection;
  Atoms.make_error_expression cursor start

and parse_lambda cursor =
  let start = Cursor.index cursor in
  Cursor.advance cursor;
  if not (Cursor.is_punctuation cursor (Open Paren)) then Cursor.fail cursor Open_paren_in_lambda;
  let parse_parameter cursor : Syntax.lambda_parameter =
    let pattern = Parse_pattern.parse_pattern cursor in
    let annotation : Syntax.parameter_annotation option =
      if Cursor.accept_punctuation cursor Colon then
        let annotation_start = Cursor.index cursor in
        let mode = Atoms.parse_mode cursor in
        let type_ = parse_type_expression cursor in
        Some { mode; type_; id = Cursor.allocate_id_from cursor annotation_start }
      else None
    in
    { pattern; annotation }
  in
  let parameters =
    Cursor.parse_bracketed cursor ~parse_item:parse_parameter ~recover:(fun span ->
        {
          pattern = { kind = Pattern_error; id = Cursor.allocate_id cursor span };
          annotation = None;
        })
  in
  if Cursor.is_punctuation cursor Arrow then begin
    let from = Cursor.compute_previous_stop cursor in
    Cursor.advance cursor;
    ignore (parse_type_expression cursor);
    Habits.report_lambda_result_type cursor ~from ~stop:(Cursor.compute_previous_stop cursor)
  end;
  let modified_captures =
    if Contextual_keyword.accept_after_optional_newline cursor Modifies then
      Cursor.parse_separated cursor ~separator:Comma parse_modified_capture
    else []
  in
  Atoms.make_expression_node cursor start
    (Lambda { parameters; modified_captures; body = parse_body cursor })

and parse_modified_capture cursor : Syntax.modified_capture =
  let start = Cursor.index cursor in
  let kind : Syntax.modified_capture_kind =
    match Cursor.peek_kind cursor with
    | Keyword Self_value ->
        Cursor.advance cursor;
        Capture_self
    | Lower _ -> Capture_name (Atoms.make_name cursor (Cursor.take cursor))
    | _ -> Cursor.fail cursor Modified_capture
  in
  { kind; id = Cursor.allocate_id_from cursor start }

and parse_if_expression ?(chain_length = 0) cursor =
  let start = Cursor.index cursor in
  Cursor.expect_keyword cursor If;
  let condition = parse_expression cursor in
  let then_ = parse_body cursor in
  Atoms.make_expression_node cursor start
    (If { condition; then_; else_ = parse_else_block cursor ~chain_length })

and parse_else_block cursor ~chain_length =
  if Cursor.accept_keyword cursor Else then
    if Cursor.is_keyword cursor If then begin
      Cursor.check_chain_length cursor ~chain_length;
      let nested = parse_if_expression cursor ~chain_length:(chain_length + 1) in
      Some
        {
          Syntax.statements = [ make_expression_statement cursor nested ];
          id = Cursor.allocate_id cursor (Cursor.read_span cursor nested.id);
        }
    end
    else Some (parse_body cursor)
  else None

and match_expression cursor =
  let start = Cursor.index cursor in
  Cursor.advance cursor;
  let scrutinees = parse_expression_list cursor in
  expect_body_opening cursor;
  let arms =
    Cursor.parse_lines cursor ~parse_item:parse_arm ~recover:(fun span ->
        {
          patterns = [];
          guard = None;
          body = { kind = Statement_error; id = Cursor.allocate_id cursor span };
          id = Cursor.allocate_id cursor span;
        })
  in
  Atoms.make_expression_node cursor start (Match { scrutinees; arms })

and parse_arm cursor : Syntax.arm =
  let start = Cursor.index cursor in
  let patterns = Cursor.parse_separated cursor ~separator:Comma Parse_pattern.parse_pattern in
  let guard = if Cursor.accept_keyword cursor If then Some (parse_expression cursor) else None in
  Cursor.expect_punctuation cursor Fat_arrow;
  let body = parse_statement cursor in
  (match Cursor.peek cursor with
  | { kind = Punctuation Comma; _ } as comma ->
      Habits.match_arm_comma cursor ~comma;
      Cursor.advance cursor
  | _ -> ());
  { patterns; guard; body; id = Cursor.allocate_id_from cursor start }

and opens_body cursor =
  Cursor.is_punctuation cursor (Open Curly)
  || (Cursor.is cursor Newline && Cursor.peek_ahead cursor 1 = Punctuation (Open Curly))

and expect_body_opening cursor =
  if Cursor.is cursor Newline && Cursor.peek_ahead cursor 1 = Punctuation (Open Curly) then
    Cursor.advance cursor;
  if not (Cursor.is_punctuation cursor (Open Curly)) then Cursor.fail cursor Body_start

and parse_body cursor =
  expect_body_opening cursor;
  parse_block cursor

and parse_block cursor : Syntax.block =
  Cursor.run_nested cursor @@ fun cursor ->
  let start = Cursor.index cursor in
  let previous = ref None in
  let parse_item cursor =
    let statement = parse_statement_line cursor ~previous:!previous in
    previous := Some statement;
    statement
  in
  let statements =
    Cursor.parse_lines cursor ~parse_item ~recover:(fun span ->
        previous := None;
        { kind = Statement_error; id = Cursor.allocate_id cursor span })
  in
  { Syntax.statements; id = Cursor.allocate_id_from cursor start }

and parse_statement_line cursor ~previous : Syntax.statement =
  match (Cursor.peek cursor, previous) with
  | ({ kind = Lower "elif"; _ } as elif_token), Some { kind = Expression { kind = If _; _ }; _ }
    when Atoms.begins_expression (Cursor.peek_ahead cursor 1) ->
      let start = Cursor.index cursor in
      Habits.report_elif cursor ~elif_token;
      Cursor.advance cursor;
      let condition = parse_expression cursor in
      let then_ = parse_body cursor in
      let else_ = parse_else_block cursor ~chain_length:0 in
      make_expression_statement cursor
        (Atoms.make_expression_node cursor start (If { condition; then_; else_ }))
  | _ ->
      let statement = parse_statement cursor in
      parse_trailing_habits cursor statement

and parse_trailing_habits cursor (statement : Syntax.statement) =
  match (Cursor.peek_kind cursor, statement.kind) with
  | Foreign (Plus_plus | Minus_minus), Expression target
    when Atoms.ends_statement (Cursor.peek_ahead cursor 1) ->
      let operator = Cursor.take cursor in
      Habits.increment cursor ~target ~operator;
      parse_statement_error_through cursor statement
        (Cursor.make_definition_span cursor operator.span)
  | Punctuation (Open Curly), _ when not (Cursor.peek cursor).line_break_before ->
      parse_trailing_lambda cursor statement
  | _ -> statement

and parse_statement_error_through cursor (statement : Syntax.statement)
    (last : Source.Definition_span.t) =
  Cursor.set_span cursor statement.id
    (Source.Definition_span.make (Cursor.read_span cursor statement.id).start last.stop);
  { statement with kind = Statement_error }

and find_trailing_callee (statement : Syntax.statement) =
  let rec find_rightmost (value : Syntax.expression) =
    match value.kind with
    | Name _ | Member _ -> Some value
    | Binary { right = inner; _ } | Return (Some inner) | Echo inner | Mode (_, inner) ->
        find_rightmost inner
    | _ -> None
  in
  match statement.kind with
  | Expression value | Let { value; _ } | Assignment { value; _ } -> find_rightmost value
  | _ -> None

and contains_it (tokens : Token.t array) =
  Array.exists
    (fun (token : Token.t) ->
      match token.kind with
      | Lower "it" -> true
      | String literal ->
          Array.exists
            (fun (inner : Token.interpolation) -> contains_it inner.tokens)
            (Token.list_interpolations literal)
      | _ -> false)
    tokens

and parse_trailing_lambda cursor (statement : Syntax.statement) =
  let opening = Cursor.peek cursor in
  let closer = Cursor.lookup_closer cursor (Cursor.index cursor) in
  let closing = Cursor.lookup_token cursor closer in
  match (contains_it (Cursor.group cursor), find_trailing_callee statement) with
  | true, Some callee ->
      Habits.report_trailing_lambda cursor ~callee ~opening;
      ignore (parse_block cursor);
      parse_statement_error_through cursor statement
        (Cursor.make_definition_span cursor closing.span)
  | _ -> statement

and parse_statement cursor : Syntax.statement =
  let start = Cursor.index cursor in
  let make_statement_node kind : Syntax.statement =
    { kind; id = Cursor.allocate_id_from cursor start }
  in
  match Cursor.peek_kind cursor with
  | Keyword Let ->
      Cursor.advance cursor;
      if Cursor.is_keyword cursor Mut then begin
        let mut_token = Cursor.take cursor in
        Habits.report_let_mut cursor ~mut_token;
        make_statement_node (parse_binding cursor ~is_var:true)
      end
      else make_statement_node (parse_binding cursor ~is_var:false)
  | Keyword Var ->
      Cursor.advance cursor;
      make_statement_node (parse_binding cursor ~is_var:true)
  | Keyword For ->
      Cursor.advance cursor;
      make_statement_node (parse_for_loop cursor ~mode:Language.Loop_mode.Sequential)
  | Keyword While ->
      Cursor.advance cursor;
      let condition = parse_expression cursor in
      let clauses = parse_loop_clauses cursor in
      make_statement_node (While { condition; clauses; body = parse_body cursor })
  | Keyword Concurrent ->
      Cursor.advance cursor;
      if Cursor.accept_keyword cursor For then
        make_statement_node (parse_for_loop cursor ~mode:Concurrent)
      else make_statement_node (Concurrent (parse_body cursor))
  | Keyword Proof ->
      Cursor.advance cursor;
      make_statement_node (Proof (parse_body cursor))
  | Keyword Assert ->
      Cursor.advance cursor;
      let value = parse_expression cursor in
      let by = find_proof_method cursor ~offset:0 in
      if Option.is_some by then begin
        Cursor.advance cursor;
        Cursor.advance cursor
      end;
      make_statement_node (Assert { value; by })
  | Lower "loop" when Cursor.peek_ahead cursor 1 = Punctuation (Open Curly) ->
      let loop_token = Cursor.take cursor in
      Habits.report_loop cursor ~loop_token;
      ignore (parse_body cursor);
      make_statement_node Statement_error
  | _ -> (
      let target = parse_expression cursor in
      match (find_assignment_operator (Cursor.peek_kind cursor), Cursor.peek cursor) with
      | Some operator, _ ->
          Cursor.advance cursor;
          make_statement_node (Assignment { target; operator; value = parse_expression cursor })
      | None, ({ kind = Foreign Colon_equal; _ } as operator) ->
          Cursor.advance cursor;
          Habits.report_short_declaration cursor ~operator;
          make_statement_node
            (Assignment { target; operator = Assign; value = parse_expression cursor })
      | None, _ -> make_statement_node (Expression target))

and parse_binding_annotation cursor (pattern : Syntax.pattern) =
  match (pattern.kind, Cursor.peek cursor) with
  | Tuple _, ({ kind = Punctuation Colon; _ } as colon) ->
      Cursor.report cursor colon.span Tuple_pattern_annotation;
      raise Cursor.Failed
  | _ ->
      if Cursor.accept_punctuation cursor Colon then Some (parse_type_expression cursor) else None

and parse_binding cursor ~is_var =
  let pattern = Parse_pattern.parse_binding_pattern cursor in
  let annotation = parse_binding_annotation cursor pattern in
  Cursor.expect_punctuation cursor Equal;
  let value = parse_expression cursor in
  let else_ =
    if Cursor.is_keyword cursor Else then begin
      (match Cursor.find_previous_token cursor with
      | Some { kind = Punctuation (Close Curly); _ } ->
          Cursor.report cursor (Cursor.peek cursor).span Let_else_brace
      | _ -> ());
      Cursor.advance cursor;
      Some (parse_body cursor)
    end
    else None
  in
  Let { is_var; pattern; annotation; value; else_ }

and parse_for_loop cursor ~mode =
  let pattern = Parse_pattern.parse_binding_pattern cursor in
  let annotation = parse_binding_annotation cursor pattern in
  Cursor.expect_keyword cursor In;
  let iterable = parse_expression cursor in
  (match iterable.kind with
  | Range { stop = Some { kind = Block _; _ }; operator_id; _ } when not (opens_body cursor) ->
      Cursor.report cursor
        (Cursor.read_file_span cursor operator_id)
        (Open_range_outside_brackets Range_stop);
      raise Cursor.Failed
  | _ -> ());
  let clauses = parse_loop_clauses cursor in
  For { mode; pattern; annotation; iterable; clauses; body = parse_body cursor }

and parse_loop_clauses cursor =
  let rec gather clauses =
    match Contextual_keyword.peek_after_optional_newline cursor with
    | Some Cost ->
        if Cursor.is cursor Newline then Cursor.advance cursor;
        let start = Cursor.index cursor in
        let keyword = Cursor.take cursor in
        let cost = parse_cost cursor in
        if
          cost.amortized
          &&
          match (cost.resource, cost.bound) with
          | Metric _, Big_o _ -> true
          | (Metric _ | Calls _), (Big_o _ | At_most _ | Exactly _) -> false
        then Cursor.report cursor keyword.span Amortized_loop_cost;
        if cost.expected then Cursor.report cursor keyword.span Expected_loop_cost;
        gather
          (({
              kind = Loop_cost cost;
              condition = parse_condition_after cursor When;
              id = Cursor.allocate_id_from cursor start;
            }
             : Syntax.loop_clause)
          :: clauses)
    | Some Invariant ->
        if Cursor.is cursor Newline then Cursor.advance cursor;
        let start = Cursor.index cursor in
        Cursor.advance cursor;
        let value = parse_expression cursor in
        gather
          (({
              kind = Invariant value;
              condition = parse_condition_after cursor When;
              id = Cursor.allocate_id_from cursor start;
            }
             : Syntax.loop_clause)
          :: clauses)
    | Some Decreases ->
        if Cursor.is cursor Newline then Cursor.advance cursor;
        let start = Cursor.index cursor in
        let keyword = Cursor.take cursor in
        if
          List.exists
            (fun (clause : Syntax.loop_clause) ->
              match clause.kind with Loop_decreases _ -> true | _ -> false)
            clauses
        then Cursor.report cursor keyword.span Repeated_loop_decreases;
        let measures = parse_expression_list cursor in
        gather
          (({
              kind = Loop_decreases measures;
              condition = parse_condition_after cursor When;
              id = Cursor.allocate_id_from cursor start;
            }
             : Syntax.loop_clause)
          :: clauses)
    | _ -> List.rev clauses
  in
  gather []
