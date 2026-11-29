type group =
  | Arithmetic
  | Shift
  | Bitwise of Syntax.bitwise
  | Range_group
  | Comparison
  | And_group
  | Or_group
  | Implies_group
  | Lowest

let classify_binary : Syntax.binary -> group = function
  | Operation (Arithmetic _) -> Arithmetic
  | Operation (Shift _) -> Shift
  | Operation (Bitwise bitwise) -> Bitwise bitwise
  | Comparison _ -> Comparison
  | Connective And -> And_group
  | Connective Or -> Or_group
  | Connective Implies -> Implies_group

let group (value : Syntax.expression) =
  match value.kind with
  | Binary { operator; _ } -> Some (classify_binary operator)
  | Is _ -> Some Comparison
  | Range _ -> Some Range_group
  | Quantified _ | Echo _ | Return _ -> Some Lowest
  | _ -> None

let extract_operator_id (value : Syntax.expression) =
  match value.kind with
  | Binary { operator_id; _ } | Is { operator_id; _ } | Range { operator_id; _ } -> operator_id
  | _ -> value.id

let report cursor id (problem : Syntax_catalog.Parsing.problem) =
  Cursor.report cursor (Cursor.read_file_span cursor id) problem

type problem =
  | Lowest_operand
  | Chained of Syntax_catalog.Parsing.chain
  | Mixed of { is_and_or : bool }
  | Mixed_bitwise

let find_problem parent child ~right (operand : Syntax.expression) =
  let is_bitwise = function Shift | Bitwise _ -> true | _ -> false in
  match (parent, child) with
  | (And_group | Or_group | Implies_group), Lowest
    when right && match operand.kind with Quantified _ -> true | _ -> false ->
      None
  | _, Lowest -> Some Lowest_operand
  | Arithmetic, Arithmetic | Shift, Shift | And_group, And_group | Or_group, Or_group -> None
  | Bitwise left_item, Bitwise right_item when left_item = right_item -> None
  | (Range_group | Comparison | And_group | Or_group | Implies_group), Arithmetic -> None
  | (Comparison | And_group | Or_group | Implies_group), Range_group -> None
  | (And_group | Or_group | Implies_group), Comparison -> None
  | Implies_group, (And_group | Or_group) -> None
  | Range_group, Range_group -> Some (Chained Range_chain)
  | Comparison, Comparison -> Some (Chained Comparison_chain)
  | Implies_group, Implies_group -> Some (Chained Implication_chain)
  | And_group, Or_group | Or_group, And_group -> Some (Mixed { is_and_or = true })
  | _ when is_bitwise parent || is_bitwise child -> Some Mixed_bitwise
  | _ -> Some (Mixed { is_and_or = false })

let report_problem cursor (whole : Syntax.expression) (operand : Syntax.expression) = function
  | Lowest_operand -> report cursor operand.id Lowest_operand
  | Mixed { is_and_or } ->
      report cursor (extract_operator_id whole)
        (if is_and_or then Mixed_and_or else Unordered_operators)
  | Mixed_bitwise -> report cursor (extract_operator_id whole) Mixed_bitwise
  | Chained chain -> report cursor (extract_operator_id whole) (Chained chain)

let rec check_expression cursor (value : Syntax.expression) =
  let check_operand parent ~right (operand : Syntax.expression) =
    check_expression cursor operand;
    match Option.bind (group operand) (fun child -> find_problem parent child ~right operand) with
    | Some problem -> report_problem cursor value operand problem
    | None -> ()
  in
  match value.kind with
  | Binary { operator; left; right; _ } ->
      let group = classify_binary operator in
      check_operand group ~right:false left;
      check_operand group ~right:true right
  | Is { value = left; operator_id; _ } ->
      (match left.kind with
      | Prefix (Not, _) -> report cursor operator_id Negation_and_is
      | _ -> ());
      check_operand Comparison ~right:false left
  | Range { start; stop; _ } ->
      Option.iter (check_operand Range_group ~right:false) start;
      Option.iter (check_operand Range_group ~right:true) stop
  | Prefix (_, inner) -> (
      check_expression cursor inner;
      match group inner with Some Lowest -> report cursor inner.id Lowest_operand | _ -> ())
  | _ ->
      Syntax_walk.walk_expression_children
        (Syntax_walk.make_expression_visitor (check_expression cursor))
        value

let check_definition cursor definition =
  Syntax_walk.walk_definition_children
    (Syntax_walk.make_expression_visitor (check_expression cursor))
    definition

let check_trait_header cursor header =
  Syntax_walk.walk_trait_header
    (Syntax_walk.make_expression_visitor (check_expression cursor))
    header

let check_impl_header cursor header =
  Syntax_walk.walk_impl_header
    (Syntax_walk.make_expression_visitor (check_expression cursor))
    header

let check_trait_method cursor method_ =
  Syntax_walk.walk_trait_method
    (Syntax_walk.make_expression_visitor (check_expression cursor))
    method_

let check_impl_method cursor method_ =
  Syntax_walk.walk_impl_method
    (Syntax_walk.make_expression_visitor (check_expression cursor))
    method_

let check_capability_method cursor method_ =
  Syntax_walk.walk_capability_method
    (Syntax_walk.make_expression_visitor (check_expression cursor))
    method_
