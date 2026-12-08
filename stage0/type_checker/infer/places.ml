let find_target (resolved : Resolve.resolved) (name : Syntax.name) = resolved.names.(name.id)

let is_member_constant (tables : Tables.t) (value : Syntax.expression) =
  match tables.resolutions.(value.id) with
  | Some (Global { path = Member_constant _; _ }) -> true
  | _ -> false

let is_named_place resolved (name : Syntax.name) =
  match find_target resolved name with
  | Some (Local _ | Law_parameter _ | Field _ | Definition (Constant, _)) -> true
  | _ -> false

let rec is_place resolved tables (value : Syntax.expression) =
  match value.kind with
  | Name name -> is_named_place resolved name
  | Self_value -> true
  | Member (_, name) when Option.is_some (find_target resolved name) -> is_named_place resolved name
  | Member (base, _) -> is_place resolved tables base || is_member_constant tables value
  | Bracket (base, _) -> (
      match resolved.brackets.(value.id) with
      | Some Index -> is_place resolved tables base
      | Some Method_bracket -> (
          match base.kind with Member _ -> is_place resolved tables base | _ -> false)
      | _ -> false)
  | Parenthesized inner -> is_place resolved tables inner
  | _ -> false

let rec find_keyword_operation (value : Syntax.expression) =
  match value.kind with
  | Call ({ kind = Member (base, _); _ }, _)
  | Call ({ kind = Bracket ({ kind = Member (base, _); _ }, _); _ }, _)
  | With (base, _) -> (
      match find_keyword_operation base with
      | Some _ as operation -> operation
      | None -> Some (value.id, base))
  | Member (base, _) | Bracket (base, _) | Try base -> find_keyword_operation base
  | _ -> None

type keyword_operand = Operation of { receiver : Syntax.expression } | Place | Temporary

let classify_keyword_operand resolved tables operand =
  match find_keyword_operation operand with
  | Some (_, receiver) when is_place resolved tables receiver -> Operation { receiver }
  | Some _ -> Temporary
  | None -> if is_place resolved tables operand then Place else Temporary

let is_mut_typed (tables : Tables.t) (value : Syntax.expression) =
  match tables.types.(value.id) with Some type_ -> Types.is_mut type_ | None -> false

let rec is_mut_borrow resolved (tables : Tables.t) (value : Syntax.expression) =
  is_mut_typed tables value
  ||
  match value.kind with
  | Call _ -> (
      match Tables.find_call tables value.id with
      | Some call -> Types.is_mut call.callee_result
      | None -> false)
  | Member (base, _) | Parenthesized base -> is_mut_borrow resolved tables base
  | Bracket (base, _) when resolved.Resolve.brackets.(value.id) <> Some Type_arguments ->
      is_mut_borrow resolved tables base
  | Mode (_, inner) when Option.is_some (find_keyword_operation inner) ->
      is_mut_borrow resolved tables inner
  | _ -> false

let rec is_plain_string_literal (value : Syntax.expression) =
  match value.kind with
  | String { tag = None; rest = []; _ } -> true
  | Parenthesized inner -> is_plain_string_literal inner
  | _ -> false

let rec is_in_sequence (resolved : Resolve.resolved) (value : Syntax.expression) =
  match value.kind with
  | Bracket _ when resolved.brackets.(value.id) = Some Index -> true
  | Member (base, _) | Parenthesized base -> is_in_sequence resolved base
  | _ -> false

let holds_view (tables : Tables.t) (value : Syntax.expression) =
  match tables.types.(value.id) with
  | Some type_ -> Types.exists Types.is_view type_
  | None -> false

let rec is_reached_through_view tables (value : Syntax.expression) =
  holds_view tables value
  ||
  match value.kind with
  | Member (base, _) | Bracket (base, _) | Parenthesized base -> is_reached_through_view tables base
  | _ -> false

let rec is_part_of_view tables (value : Syntax.expression) =
  match value.kind with
  | Member (base, _) | Bracket (base, _) -> is_reached_through_view tables base
  | Parenthesized inner -> is_part_of_view tables inner
  | _ -> false

let is_borrowed resolved tables (value : Syntax.expression) =
  (not (is_mut_typed tables value))
  && (is_place resolved tables value || is_plain_string_literal value
     || is_mut_borrow resolved tables value
     || is_in_sequence resolved value || is_part_of_view tables value)

let classify_scrutinee_mode resolved tables (scrutinee : Syntax.expression) : Language.Mode.t =
  match scrutinee.kind with
  | Mode (Own, inner) when Option.is_none (find_keyword_operation inner) -> Own
  | Mode (Mut, inner) when Option.is_none (find_keyword_operation inner) -> Mut
  | Mode (Mut, _) when is_mut_typed tables scrutinee -> Mut
  | _ ->
      if is_mut_typed tables scrutinee then Read
      else if is_reached_through_view tables scrutinee || is_borrowed resolved tables scrutinee then
        Read
      else Own
