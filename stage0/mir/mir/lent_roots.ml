type root = Outside_call | Part_of_parameter of Tree.local | Ends_at_return of Tree.local

let outlives_call roots =
  List.for_all
    (function Ends_at_return _ -> false | Outside_call | Part_of_parameter _ -> true)
    roots

exception Computed

let list_roots ~(owns : Tree.local -> bool) ~(is_view : Types.ty -> bool) (body : Graph.body)
    (place : Tree.place) : root list =
  let find_operand_place (operand : Tree.operand) =
    match operand with
    | Borrow { place; type_; _ } | Use { place; type_; _ } | Take { place; type_; _ } ->
        Some (place, is_view type_)
    | Immediate _ -> None
  in
  let list_viewed_by (call : Tree.call) =
    List.filter_map
      (fun ({ mode; value; _ } : Tree.argument) ->
        match find_operand_place value with
        | Some (place, holds_view) when holds_view || mode <> Own -> Some (place, holds_view)
        | _ -> None)
      (Walk.list_parameter_arguments call)
  in
  let list_receiver_places (call : Tree.call) =
    match call.arguments with
    | { mode = Read | Mut; value; _ } :: _ -> Option.to_list (find_operand_place value)
    | _ -> []
  in
  let list_sources ~holds_view local : (Tree.place * bool) list =
    let is_local (target : Tree.place) = target = { root = Local local; projections = [] } in
    let list_passed_places (statement : Graph.statement) =
      match statement.kind with
      | Basic (Assign { target; value; _ }) when is_local target -> (
          match value with
          | Operand (Borrow { place; _ }) -> [ (place, holds_view) ]
          | Operand ((Use _ | Take _) as operand) when holds_view ->
              Option.to_list (find_operand_place operand)
          | Construct { fields; _ } when holds_view ->
              List.filter_map
                (fun (_, (field : Tree.operand)) ->
                  match field with
                  | Borrow { place; _ } -> Some (place, false)
                  | operand ->
                      Option.bind (find_operand_place operand) (fun (place, holds_view) ->
                          if holds_view then Some (place, true) else None))
                fields
          | Tuple elements when holds_view ->
              List.filter_map
                (fun (element : Tree.operand) ->
                  match element with
                  | Borrow { place; _ } -> Some (place, false)
                  | operand ->
                      Option.bind (find_operand_place operand) (fun (place, holds_view) ->
                          if holds_view then Some (place, true) else None))
                elements
          | _ -> raise Computed)
      | Basic (Lend { part; call }) when part = local ->
          if holds_view then list_receiver_places call @ list_viewed_by call
          else list_receiver_places call
      | Basic (Call { destination = Some target; call }) when is_local target ->
          if holds_view then list_viewed_by call else raise Computed
      | Basic
          ( Assign _ | Lend _ | Call _ | Live _ | Dead _ | Assert _ | Echo _ | Loan_start _
          | Loan_end _ | Ghost_assert _ | Ghost_assign _ | Ghost_choose _ | Proof _
          | Evaluated_assert _ )
      | Provide_start _ | Provide_end ->
          []
    in
    Array.fold_left
      (fun places (block : Graph.basic_block) ->
        let places =
          List.fold_left
            (fun places statement -> list_passed_places statement @ places)
            places block.statements
        in
        match block.terminator with
        | For { iteration = Pull { cursor; _ }; part; _ } when part = local && holds_view ->
            (cursor, true) :: places
        | For { part; _ } when part = local -> raise Computed
        | (For { resumption = Some resumption; _ } | Fork { resumption = Some resumption; _ })
          when List.exists
                 (fun (exit : Graph.early_exit) -> exit.returned = Some local)
                 resumption.exits ->
            raise Computed
        | Cancel { winner; returned; _ } when winner = local || Option.map snd returned = Some local
          ->
            raise Computed
        | For _ | Cancel _ | Goto _ | Branch _ | Fork _ | Join _ | Iteration_end _ | Yield _
        | Return _ | Unreachable | Written_unreachable | Todo ->
            places)
      [] body.blocks
  in
  let rec list_place_roots seen ~holds_view (place : Tree.place) =
    match place.root with
    | Constant _ | Literal _ -> [ Outside_call ]
    | Local local when List.mem (local, holds_view) seen -> []
    | Local local -> (
        let is_parameter = List.mem local body.parameters in
        match body.locals.(local).kind with
        | _ when is_parameter && holds_view -> [ Outside_call ]
        | Source { mode = Read | Mut; _ } when is_parameter -> [ Part_of_parameter local ]
        | _ when is_parameter -> [ Ends_at_return local ]
        | _ when owns local && not holds_view -> [ Ends_at_return local ]
        | _ -> (
            match list_sources ~holds_view local with
            | places ->
                List.concat_map
                  (fun (place, holds_view) ->
                    list_place_roots ((local, holds_view) :: seen) ~holds_view place)
                  places
            | exception Computed -> [ Ends_at_return local ]))
  in
  list_place_roots [] ~holds_view:false place
