let find_collection_type (body : Mir.Graph.body) ~(inside : Mir.Graph.block) part =
  List.find_map
    (fun (statement : Mir.Graph.statement) ->
      match statement.kind with
      | Basic
          (Call
             {
               destination = Some { root = Local destination; projections = [] };
               call = { arguments = { value = Borrow { type_; _ }; _ } :: _; _ };
             })
        when destination = part ->
          Some type_
      | Basic _ | Provide_start _ | Provide_end -> None)
    body.blocks.(inside).statements

let check context (mir : Mir.Graph.t) =
  List.iter
    (fun (body : Mir.Graph.body) ->
      Array.iter
        (fun (block : Mir.Graph.basic_block) ->
          match block.terminator with
          | For
              {
                loop = { schedule = Concurrent; origin; _ };
                iteration;
                part;
                elements;
                body = inside;
                _;
              } -> (
              (match elements with
              | Some { element = From_call part; _ } when Types.is_mut body.locals.(part).type_ ->
                  Context.report context
                    (Borrowed_element_race
                       { at = origin; collection = find_collection_type body ~inside part })
              | Some { element = From_call _ | Sequence_element _; _ } | None -> ());
              match iteration with
              | Pull _ when Context.may_be_view context body.locals.(part).type_ ->
                  Context.report context
                    (Pulled_view
                       { at = block.terminator_origin; element = body.locals.(part).type_ })
              | _ -> ())
          | _ -> ())
        body.blocks)
    (mir.body :: Array.to_list mir.lambdas)
