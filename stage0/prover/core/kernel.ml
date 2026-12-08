let merge_known_on_paths (paths : (Logic.term * State.symbolic_state) list) =
  let merge_known pick ~is_same ~on_differing =
    let keys =
      List.fold_left
        (fun keys ((_, symbolic_state) : Logic.term * State.symbolic_state) ->
          Locals.fold (fun key _ keys -> Locals.add key () keys) (pick symbolic_state) keys)
        Locals.empty paths
    in
    Locals.mapi
      (fun key () ->
        let each =
          List.map
            (fun (condition, symbolic_state) ->
              (condition, Locals.find_opt key (pick symbolic_state)))
            paths
        in
        match each with
        | (_, Some one) :: rest
          when List.for_all
                 (fun (_, other) ->
                   match other with Some other -> is_same one other | None -> false)
                 rest ->
            one
        | _ -> on_differing each)
      keys
  in
  let guard condition = List.map (fun (on, known) -> (Logic.( &&& ) condition on, known)) in
  let guard_each each =
    List.concat_map
      (fun (condition, known) -> guard condition (Option.value ~default:[] known))
      each
  in
  let aliases =
    merge_known
      (fun symbolic_state -> symbolic_state.aliases)
      ~is_same:( = ) ~on_differing:guard_each
  in
  let moved_mut_paths =
    merge_known
      (fun symbolic_state -> symbolic_state.moved_mut_paths)
      ~is_same:( = ) ~on_differing:guard_each
  in
  (aliases, moved_mut_paths)

let name_path_condition (symbolic_state : State.symbolic_state) ~parent condition =
  match condition with
  | Logic.Boolean _ | Logic.Symbol _ -> condition
  | _ when (not symbolic_state.makes_obligations) || Logic.mentions symbolic_state.bound condition
    ->
      condition
  | _ ->
      let path = Facts.declare_fresh symbolic_state "path" Logic.Bool in
      Facts.define symbolic_state path condition;
      Query.note_path_parent symbolic_state.query ~child:path ~parent;
      path

let assume_valid_on_every_path (joined : State.symbolic_state) ty
    (values : (Logic.term * State.symbolic_state * Logic.term) list) merged =
  if
    Validity.has_invariants joined.environment ty
    && (not (Validity.is_known_valid joined ty merged))
    && List.for_all
         (fun (_, (symbolic_state : State.symbolic_state), term) ->
           Validity.is_known_valid symbolic_state ty term)
         values
  then Validity.assume_valid joined ty merged

let merge ?value_type ~condition
    (paths : (Logic.term * State.symbolic_state * Logic.term option) list) =
  let first =
    match paths with (_, first, _) :: _ -> first | [] -> Facts.raise_bug "no paths meet"
  in
  let is_expression = not first.makes_obligations in
  let aliases, moved_mut_paths =
    merge_known_on_paths (List.map (fun (on, symbolic_state, _) -> (on, symbolic_state)) paths)
  in
  let choose values =
    match List.rev values with
    | (_, _, last) :: earlier ->
        List.fold_left (fun otherwise (on, _, term) -> Logic.ite on term otherwise) last earlier
    | [] -> Facts.raise_bug "a value that no path gives"
  in
  let define prefix sort (values : (Logic.term * State.symbolic_state * Logic.term) list) =
    (match values with
    | (_, _, term) :: rest when List.exists (fun (_, _, other) -> other <> term) rest ->
        List.iter
          (fun (_, symbolic_state, merged) -> Callbacks.check_read symbolic_state merged)
          values
    | _ -> ());
    match values with
    | (_, _, term) :: rest
      when List.for_all (fun (_, _, other) -> other == term || other = term) rest ->
        term
    | _
      when List.for_all
             (fun (_, _, term) -> match term with Logic.Boolean _ -> true | _ -> false)
             values ->
        Logic.disjunction
          (List.filter_map
             (fun (on, _, term) -> if term = Logic.Boolean true then Some on else None)
             values)
    | _
      when is_expression
           || List.exists
                (fun (on, (symbolic_state : State.symbolic_state), term) ->
                  Logic.mentions first.bound on
                  || Logic.mentions first.bound symbolic_state.condition
                  || Logic.mentions first.bound term)
                values ->
        choose values
    | _ ->
        let symbol = Facts.declare_fresh first prefix sort in
        List.iter
          (fun (_, (symbolic_state : State.symbolic_state), term) ->
            Facts.add_theorem first ~because:(Specifies symbol)
              (Logic.( ==> ) symbolic_state.condition (Logic.equal symbol term)))
          values;
        symbol
  in
  let find_held pick =
    let values =
      List.filter_map
        (fun (on, symbolic_state, _) ->
          Option.map (fun term -> (on, symbolic_state, term)) (pick symbolic_state))
        paths
    in
    if List.length values = List.length paths then Some values else None
  in
  let keys =
    List.fold_left
      (fun keys (_, (symbolic_state : State.symbolic_state), _) ->
        Locals.fold (fun key _ keys -> Locals.add key () keys) symbolic_state.locals keys)
      Locals.empty paths
  in
  let joined_locals =
    Locals.mapi
      (fun id () ->
        match find_held (fun symbolic_state -> Locals.find_opt id symbolic_state.locals) with
        | Some values -> (
            match Encoding.find_local_type first id with
            | Some ty -> (define "joined" (Encoding.sort_of ty) values, Some (ty, values))
            | None ->
                ( define "joined"
                    (match values with
                    | (_, _, Logic.Boolean _) :: _ -> Logic.Bool
                    | _ -> Logic.Int)
                    values,
                  None ))
        | None -> (
            let values =
              List.filter_map
                (fun (on, (symbolic_state : State.symbolic_state), _) ->
                  Option.map
                    (fun term -> (on, symbolic_state, term))
                    (Locals.find_opt id symbolic_state.locals))
                paths
            in
            match values with
            | (_, holding, term) :: _ ->
                let sort =
                  match Encoding.find_local_type holding id with
                  | Some ty -> Encoding.sort_of ty
                  | None -> ( match term with Logic.Boolean _ -> Logic.Bool | _ -> Logic.Int)
                in
                (define "joined" sort values, None)
            | [] -> Facts.raise_bug "a local that no path binds"))
      keys
  in
  let locals = Locals.map fst joined_locals in
  let types =
    List.fold_left
      (fun types (_, (symbolic_state : State.symbolic_state), _) ->
        Locals.union (fun _ ty _ -> Some ty) types symbolic_state.types)
      Locals.empty paths
  in
  let list_renamings (symbolic_state : State.symbolic_state) =
    Locals.fold
      (fun id joined renamings ->
        match Locals.find_opt id symbolic_state.locals with
        | Some incoming when incoming != joined && incoming <> joined ->
            (incoming, joined) :: renamings
        | _ -> renamings)
      locals []
  in
  let spent =
    Costs.join_spent first.spent
      ~paths:
        (List.map
           (fun (on, (symbolic_state : State.symbolic_state), _) ->
             (on, list_renamings symbolic_state, symbolic_state.spent))
           paths)
      ~name:(fun amount ->
        if Logic.mentions first.bound amount then amount
        else
          let symbol = Facts.declare_fresh first "spent" Logic.Int in
          Facts.define first symbol amount;
          symbol)
  in
  let joined_value =
    let values =
      List.filter_map
        (fun (on, symbolic_state, value) ->
          Option.map (fun term -> (on, symbolic_state, term)) value)
        paths
    in
    if values = [] || List.length values <> List.length paths then None
    else
      match value_type with
      | Some ty -> Some (define "value" (Encoding.sort_of ty) values, Some (ty, values))
      | None -> Some (choose values, None)
  in
  let joined = State.join_state first ~condition ~locals ~types ~aliases ~moved_mut_paths ~spent in
  let assume_joined_valid (merged, typed_values) =
    Option.iter
      (fun (ty, values) -> assume_valid_on_every_path joined ty values merged)
      typed_values
  in
  Locals.iter (fun _ joined_local -> assume_joined_valid joined_local) joined_locals;
  Option.iter assume_joined_valid joined_value;
  (joined, Option.map fst joined_value)

let join_either ~(outer : State.symbolic_state) ~condition
    ((entered : State.symbolic_state), (after : State.symbolic_state))
    ((entered_otherwise : State.symbolic_state), (after_otherwise : State.symbolic_state)) =
  fst
    (merge
       ~condition:
         (if
            after.condition == entered.condition
            && after_otherwise.condition == entered_otherwise.condition
          then outer.condition
          else
            name_path_condition outer ~parent:outer.condition
              (Logic.( ||| ) after.condition after_otherwise.condition))
       [ (condition, after, None); (Logic.not_ condition, after_otherwise, None) ])

let branch (symbolic_state : State.symbolic_state) condition ~then_ ~else_ ~choose =
  let entered_then = State.restrict symbolic_state condition
  and entered_else = State.restrict symbolic_state (Logic.not_ condition) in
  let read_reachable read (entered : State.symbolic_state) =
    if State.is_unreachable entered then None else read entered
  in
  match (read_reachable then_ entered_then, read_reachable else_ entered_else) with
  | None, None -> None
  | Some after, None | None, Some after -> Some after
  | Some (after_then, value_then), Some (after_else, value_else) ->
      Some
        ( join_either ~outer:symbolic_state ~condition (entered_then, after_then)
            (entered_else, after_else),
          choose condition value_then value_else )

let when_ (symbolic_state : State.symbolic_state) condition update =
  match condition with
  | Logic.Boolean true -> update symbolic_state
  | Logic.Boolean false -> symbolic_state
  | _ ->
      let entered_then = State.restrict symbolic_state condition
      and entered_else = State.restrict symbolic_state (Logic.not_ condition) in
      if State.is_unreachable entered_then then symbolic_state
      else if State.is_unreachable entered_else then update symbolic_state
      else
        join_either ~outer:symbolic_state ~condition
          (entered_then, update entered_then)
          (entered_else, entered_else)

let join ?value_type symbolic_states =
  match symbolic_states with
  | [] -> None
  | [ (symbolic_state, value) ] -> Some (symbolic_state, value)
  | (first, _) :: _ ->
      let conditions =
        List.map
          (fun ((symbolic_state : State.symbolic_state), _) -> symbolic_state.condition)
          symbolic_states
      in
      let condition =
        name_path_condition first
          ~parent:(Query.find_common_parent first.query conditions)
          (Logic.disjunction conditions)
      in
      Some
        (merge ?value_type ~condition
           (List.map
              (fun ((symbolic_state : State.symbolic_state), value) ->
                (symbolic_state.condition, symbolic_state, value))
              symbolic_states))

let join_states symbolic_states =
  Option.map fst (join (List.map (fun symbolic_state -> (symbolic_state, None)) symbolic_states))

let leave_loop_scope ~(outer : State.symbolic_state) exits =
  join_states
    (List.map
       (fun (exit_state : State.symbolic_state) ->
         let dropped =
           Locals.fold
             (fun key _ keys -> if Locals.mem key outer.locals then keys else key :: keys)
             exit_state.locals []
         in
         State.drop_locals (State.with_visited exit_state outer.visited) dropped)
       exits)

type preserved_validity =
  (Catalog.Prover.value * Types.ty * Logic.term * (State.symbolic_state -> Logic.term option)) list

let list_preserved_validity (entry : State.symbolic_state) (changed : State.changed_part list) =
  List.filter_map
    (fun (root, root_description) ->
      match Encoding.find_root entry root with
      | Some (ty, before) when Validity.has_invariants entry.environment ty ->
          Some
            ( root_description,
              ty,
              (if Validity.is_known_valid entry ty before then Logic.Boolean true
               else Validity.make_validity entry ~assuming:true ty before),
              fun (at : State.symbolic_state) -> Option.map snd (Encoding.find_root at root) )
      | Some _ | None -> None)
    (List.sort_uniq compare
       (List.map (fun (part : State.changed_part) -> (part.root, part.root_description)) changed))

let assume_preserved_validity (after : State.symbolic_state) (preserved : preserved_validity) =
  List.iter
    (fun (_, ty, valid_on_entry, read) ->
      Option.iter (Validity.assume_valid ~premise:valid_on_entry after ty) (read after))
    preserved

let check_preserved_validity (end_ : State.symbolic_state) location (preserved : preserved_validity)
    =
  List.iter
    (fun (described, ty, valid_on_entry, read) ->
      match read end_ with
      | Some term ->
          Obligations.oblige end_ location
            (Preserved_invariant { type_ = ty; value = described })
            (Logic.( ==> ) valid_on_entry (Validity.make_validity end_ ~assuming:false ty term))
      | None -> ())
    preserved

let havoc (symbolic_state : State.symbolic_state) (changed : State.changed_part list) =
  let preserved = list_preserved_validity symbolic_state changed in
  let havoc_value current part_type existing =
    if Types.is_mut part_type then
      let inner = Types.strip_mut part_type in
      Encoding.replace_field current.State.environment part_type None "current" existing
        (Encoding.arrive current "havoc" inner)
    else Encoding.arrive current "havoc" part_type
  in
  let after =
    List.fold_left
      (fun (current : State.symbolic_state) (part : State.changed_part) ->
        match Encoding.find_root current part.root with
        | None -> current
        | Some (ty, whole) -> (
            match
              Encoding.replace_part current.environment ty whole part.fields (havoc_value current)
            with
            | None ->
                Facts.raise_bug "code changes a field of `%s`, whose fields the prover cannot see"
                  (Types.show ty)
            | Some term -> State.update_local current part.root term))
      symbolic_state changed
  in
  assume_preserved_validity after preserved;
  (after, preserved)

let forget_changes (symbolic_state : State.symbolic_state) (changed : State.changed_part list) =
  fst (havoc symbolic_state changed)
