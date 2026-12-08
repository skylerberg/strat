type held_views = (Place.root * Actions.view list) list
type held_mut_borrows = (Place.root * Actions.mut_borrow list) list

type state = {
  views : held_views;
  mut_borrows : held_mut_borrows;
  loans : (int * Actions.loan list) list;
}

let find_views_held_by (held_views : held_views) (holder : Place.root) =
  List.assoc_opt holder held_views

let find_mut_borrows_held_by (held_mut_borrows : held_mut_borrows) (holder : Place.root) =
  List.assoc_opt holder held_mut_borrows

let add_views (held_views : held_views) holder views : held_views =
  let known = Option.value ~default:[] (find_views_held_by held_views holder) in
  let added = List.filter (fun view -> not (List.mem view known)) views in
  (holder, known @ added) :: List.remove_assoc holder held_views

let add_mut_borrows (held_mut_borrows : held_mut_borrows) holder borrows : held_mut_borrows =
  let known = Option.value ~default:[] (find_mut_borrows_held_by held_mut_borrows holder) in
  let added = List.filter (fun borrow -> not (List.mem borrow known)) borrows in
  (holder, known @ added) :: List.remove_assoc holder held_mut_borrows

let aliases_place (context : Context.context) (root : Place.root) =
  match root with
  | Local local ->
      local <> Self
      && (not (List.mem local context.parameters))
      && Context.classify_binding_mode context root <> Own
  | Temporary _ | Constant _ | Environment -> false

let extend_view_steps (steps : Place.step list) (view : Actions.view) : Actions.view =
  if steps = [] then view
  else
    match view with
    | Borrow_of place -> Borrow_of { place with steps = place.steps @ steps }
    | Copy_of_view_in place -> Copy_of_view_in { place with steps = place.steps @ steps }
    | Capture_of _ -> view

let list_aliased_places context (held_views : held_views) (place : Place.t) =
  if aliases_place context place.root then
    match find_views_held_by held_views place.root with
    | Some (_ :: _ as known) ->
        List.map
          (fun view ->
            let viewed = Actions.extract_viewed_place view in
            { viewed with steps = viewed.steps @ place.steps })
          known
    | Some [] | None -> [ place ]
  else [ place ]

let resolve_mut_borrows (held_mut_borrows : held_mut_borrows) (sources : Actions.mut_source list) :
    Actions.mut_borrow list =
  let append_unique existing added =
    existing @ List.filter (fun item -> not (List.mem item existing)) added
  in
  let resolve_one (source : Actions.mut_source) =
    match source with
    | Reborrow ({ borrowed; is_exact } as direct) ->
        let parents =
          match find_mut_borrows_held_by held_mut_borrows borrowed.root with
          | Some parent_borrows ->
              List.map
                (fun (parent : Actions.mut_borrow) ->
                  if is_exact && parent.is_exact then
                    {
                      Actions.borrowed =
                        { parent.borrowed with steps = parent.borrowed.steps @ borrowed.steps };
                      is_exact = true;
                    }
                  else { Actions.borrowed = parent.borrowed; is_exact = false })
                parent_borrows
          | None -> []
        in
        append_unique [ direct ] parents
    | Inherit_of root -> Option.value ~default:[] (find_mut_borrows_held_by held_mut_borrows root)
  in
  List.fold_left (fun resolved source -> append_unique resolved (resolve_one source)) [] sources

let list_ultimate_mut_roots (held_mut_borrows : held_mut_borrows)
    (sources : Actions.mut_source list) : Place.root list =
  let rec collect seen roots = function
    | [] -> List.rev roots
    | Actions.Reborrow { borrowed; _ } :: rest -> (
        match find_mut_borrows_held_by held_mut_borrows borrowed.root with
        | Some parent_borrows when not (List.mem borrowed.root seen) ->
            let parent_sources = List.map (fun borrow -> Actions.Reborrow borrow) parent_borrows in
            collect (borrowed.root :: seen) roots (parent_sources @ rest)
        | Some _ -> collect seen roots rest
        | None ->
            let roots = if List.mem borrowed.root roots then roots else borrowed.root :: roots in
            collect seen roots rest)
    | Actions.Inherit_of root :: rest -> (
        match find_mut_borrows_held_by held_mut_borrows root with
        | Some parent_borrows when not (List.mem root seen) ->
            let parent_sources = List.map (fun borrow -> Actions.Reborrow borrow) parent_borrows in
            collect (root :: seen) roots (parent_sources @ rest)
        | Some _ | None -> collect seen roots rest)
  in
  collect [] [] sources

let resolve context (held_views : held_views) (held_mut_borrows : held_mut_borrows)
    (views : Actions.view list) : Actions.view list =
  let resolve_through_mut place =
    match find_mut_borrows_held_by held_mut_borrows place.Place.root with
    | Some borrows ->
        List.map
          (fun ({ borrowed; is_exact } : Actions.mut_borrow) ->
            let target =
              if is_exact then { borrowed with steps = borrowed.steps @ place.steps } else borrowed
            in
            Actions.Borrow_of target)
          borrows
    | None -> []
  in
  List.concat_map
    (fun (view : Actions.view) ->
      let place = Actions.extract_viewed_place view in
      let from_mut =
        match view with
        | Borrow_of _ -> resolve_through_mut place
        | Copy_of_view_in _ | Capture_of _ -> []
      in
      match (find_views_held_by held_views place.root, view) with
      | Some known, Copy_of_view_in _ -> known @ from_mut
      | Some known, Borrow_of _ when aliases_place context place.root ->
          List.map (extend_view_steps place.steps) known @ from_mut
      | Some known, (Borrow_of _ | Capture_of _) -> known @ (view :: from_mut)
      | None, _ -> view :: from_mut)
    views

let transfer context (step : Actions.step) (before : state) : state =
  match step.action with
  | Bind locals ->
      let not_rebound (holder, _) =
        not (List.exists (fun local -> holder = Place.Local local) locals)
      in
      {
        before with
        views = List.filter not_rebound before.views;
        mut_borrows = List.filter not_rebound before.mut_borrows;
      }
  | Bind_views { locals; views } ->
      let viewed = resolve context before.views before.mut_borrows views in
      {
        before with
        views =
          List.fold_left
            (fun held_views holder ->
              (Place.Local holder, viewed) :: List.remove_assoc (Place.Local holder) held_views)
            before.views locals;
      }
  | Bind_mut_borrows { holder; sources } ->
      let borrows = resolve_mut_borrows before.mut_borrows sources in
      { before with mut_borrows = (holder, borrows) :: List.remove_assoc holder before.mut_borrows }
  | Store { place; views; replaces_root } -> (
      let viewed = resolve context before.views before.mut_borrows views in
      if replaces_root then
        { before with views = (place.root, viewed) :: List.remove_assoc place.root before.views }
      else
        match viewed with
        | [] -> before
        | viewed -> { before with views = add_views before.views place.root viewed })
  | Start_loan { loan; loans } ->
      if List.mem_assoc loan before.loans then before
      else { before with loans = (loan, loans) :: before.loans }
  | End_loans ended ->
      { before with loans = List.filter (fun (loan, _) -> not (List.mem loan ended)) before.loans }
  | End_scopes ended ->
      let is_ended_root root =
        List.exists (fun (ended : Actions.scope_end) -> root = ended.root) ended
      in
      let ended_borrow_holders =
        List.filter_map
          (fun (holder, _) -> if is_ended_root holder then Some holder else None)
          before.mut_borrows
      in
      let strip_ended_holders borrows =
        List.filter
          (fun (borrow : Actions.mut_borrow) ->
            not (List.mem borrow.borrowed.root ended_borrow_holders))
          borrows
      in
      {
        before with
        mut_borrows =
          List.filter_map
            (fun (holder, borrows) ->
              if is_ended_root holder then None else Some (holder, strip_ended_holders borrows))
            before.mut_borrows;
      }
  | Read _ | Move _ | Move_out_of_borrow | Mutate _ | Call_modifying_function _ | Assign _
  | Return_view _ | Return_mut_borrow _ | Pass_owned_function _ | Mut_operands _ | Arguments _ ->
      before

let join (after : state) ~(into : state) =
  let views =
    List.filter
      (fun (holder, places) ->
        match find_views_held_by into.views holder with
        | Some known -> List.exists (fun place -> not (List.mem place known)) places
        | None -> true)
      after.views
  and mut_borrows =
    List.filter
      (fun (holder, borrows) ->
        match find_mut_borrows_held_by into.mut_borrows holder with
        | Some known -> List.exists (fun borrow -> not (List.mem borrow known)) borrows
        | None -> true)
      after.mut_borrows
  and loans = List.filter (fun loan -> not (List.mem loan into.loans)) after.loans in
  if views = [] && mut_borrows = [] && loans = [] then None
  else
    Some
      {
        views =
          List.fold_left
            (fun held_views (holder, places) -> add_views held_views holder places)
            into.views views;
        mut_borrows =
          List.fold_left
            (fun held_mut_borrows (holder, borrows) ->
              add_mut_borrows held_mut_borrows holder borrows)
            into.mut_borrows mut_borrows;
        loans = into.loans @ loans;
      }

let forward context (actions : Actions.t) =
  let blocks = Array.length actions.steps in
  let entries = Array.make blocks None and pending = Queue.create () in
  if blocks > 0 then begin
    entries.(0) <- Some { views = []; mut_borrows = []; loans = [] };
    Queue.add 0 pending
  end;
  let transfer_through steps state =
    List.fold_left (fun state step -> transfer context step state) state steps
  in
  let list_successors = Mir.Graph.list_block_successors actions.body in
  while not (Queue.is_empty pending) do
    let block = Queue.pop pending in
    let after =
      Array.fold_left
        (fun state steps -> transfer_through steps state)
        (Option.get entries.(block))
        actions.steps.(block)
    in
    List.iter
      (fun successor ->
        match entries.(successor) with
        | None ->
            entries.(successor) <- Some after;
            Queue.add successor pending
        | Some known -> (
            match join after ~into:known with
            | Some merged ->
                entries.(successor) <- Some merged;
                Queue.add successor pending
            | None -> ()))
      (list_successors block)
  done;
  Array.mapi
    (fun block entry ->
      Option.map
        (fun entry ->
          let state = ref entry in
          Array.map
            (fun steps ->
              Array.of_list
                (List.map
                   (fun step ->
                     let before = !state in
                     state := transfer context step before;
                     before)
                   steps))
            actions.steps.(block))
        entry)
    entries
