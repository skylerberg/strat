let merge_known_on_paths (paths : (Logic.term * State.symbolic_state) list) =
  let merge_known pick ~is_same ~on_differing =
    let keys =
      List.fold_left
        (fun keys ((_, state) : Logic.term * State.symbolic_state) ->
          Locals.fold (fun key _ keys -> Locals.add key () keys) (pick state) keys)
        Locals.empty paths
    in
    Locals.mapi
      (fun key () ->
        let each =
          List.map (fun (condition, state) -> (condition, Locals.find_opt key (pick state))) paths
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
  let aliases = merge_known (fun state -> state.aliases) ~is_same:( = ) ~on_differing:guard_each in
  let lends = merge_known (fun state -> state.lends) ~is_same:( == ) ~on_differing:guard_each in
  (aliases, lends)

let name_path_condition (state : State.symbolic_state) condition =
  match condition with
  | Logic.Boolean _ | Logic.Symbol _ -> condition
  | _ when (not state.makes_obligations) || Logic.mentions state.bound condition -> condition
  | _ ->
      let path = Facts.declare_fresh state "path" Logic.Bool in
      Facts.define state path condition;
      path

let merge ?value_type ~condition
    (paths : (Logic.term * State.symbolic_state * Logic.term option) list) =
  let first =
    match paths with (_, first, _) :: _ -> first | [] -> Facts.raise_bug "no paths meet"
  in
  let is_expression = not first.makes_obligations in
  let aliases, lends = merge_known_on_paths (List.map (fun (on, state, _) -> (on, state)) paths) in
  let choose values =
    match List.rev values with
    | (_, _, last) :: earlier ->
        List.fold_left (fun otherwise (on, _, term) -> Logic.ite on term otherwise) last earlier
    | [] -> Facts.raise_bug "a value that no path gives"
  in
  let define prefix sort (values : (Logic.term * State.symbolic_state * Logic.term) list) =
    (match values with
    | (_, _, term) :: rest when List.exists (fun (_, _, other) -> other <> term) rest ->
        List.iter (fun (_, state, merged) -> Callbacks.check_read state merged) values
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
                (fun (on, (state : State.symbolic_state), term) ->
                  Logic.mentions first.bound on
                  || Logic.mentions first.bound state.condition
                  || Logic.mentions first.bound term)
                values ->
        choose values
    | _ ->
        let symbol = Facts.declare_fresh first prefix sort in
        List.iter
          (fun (_, (state : State.symbolic_state), term) ->
            Facts.add_theorem first ~because:(Specifies symbol)
              (Logic.( ==> ) state.condition (Logic.equal symbol term)))
          values;
        symbol
  in
  let find_held pick =
    let values =
      List.filter_map
        (fun (on, state, _) -> Option.map (fun term -> (on, state, term)) (pick state))
        paths
    in
    if List.length values = List.length paths then Some values else None
  in
  let keys =
    List.fold_left
      (fun keys (_, (state : State.symbolic_state), _) ->
        Locals.fold (fun key _ keys -> Locals.add key () keys) state.locals keys)
      Locals.empty paths
  in
  let locals =
    Locals.mapi
      (fun id () ->
        match find_held (fun state -> Locals.find_opt id state.locals) with
        | Some values ->
            let sort =
              match Encoding.find_local_type first id with
              | Some ty -> Encoding.sort_of ty
              | None -> (
                  match values with (_, _, Logic.Boolean _) :: _ -> Logic.Bool | _ -> Logic.Int)
            in
            define "joined" sort values
        | None -> (
            match
              List.find_map
                (fun (_, (state : State.symbolic_state), _) -> Locals.find_opt id state.locals)
                paths
            with
            | Some term -> term
            | None -> Facts.raise_bug "a local that no path binds"))
      keys
  in
  let types =
    List.fold_left
      (fun types (_, (state : State.symbolic_state), _) ->
        Locals.union (fun _ ty _ -> Some ty) types state.types)
      Locals.empty paths
  in
  let list_renamings (state : State.symbolic_state) =
    Locals.fold
      (fun id joined renamings ->
        match Locals.find_opt id state.locals with
        | Some incoming when incoming != joined && incoming <> joined ->
            (incoming, joined) :: renamings
        | _ -> renamings)
      locals []
  in
  let spent =
    Costs.join_spent first.spent
      ~paths:
        (List.map
           (fun (on, (state : State.symbolic_state), _) -> (on, list_renamings state, state.spent))
           paths)
      ~name:(fun amount ->
        if Logic.mentions first.bound amount then amount
        else
          let symbol = Facts.declare_fresh first "spent" Logic.Int in
          Facts.define first symbol amount;
          symbol)
  in
  let value =
    let values =
      List.filter_map
        (fun (on, state, value) -> Option.map (fun term -> (on, state, term)) value)
        paths
    in
    if values = [] || List.length values <> List.length paths then None
    else
      match value_type with
      | Some ty -> Some (define "value" (Encoding.sort_of ty) values)
      | None -> Some (choose values)
  in
  let merge_part pick =
    match (Option.map Encoding.sort_of first.lent_part_type, find_held pick) with
    | Some sort, Some values -> Some (define "part" sort values)
    | _ -> pick first
  in
  ( State.join_state first ~condition ~locals ~types ~aliases ~lends ~spent
      ~result:(merge_part (fun state -> state.result))
      ~final_result:(merge_part (fun state -> state.final_result)),
    value )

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
          else name_path_condition outer (Logic.( ||| ) after.condition after_otherwise.condition))
       [ (condition, after, None); (Logic.not_ condition, after_otherwise, None) ])

let branch (state : State.symbolic_state) condition ~then_ ~else_ ~choose =
  let entered_then = State.restrict state condition
  and entered_else = State.restrict state (Logic.not_ condition) in
  let read_reachable read (entered : State.symbolic_state) =
    if State.is_unreachable entered then None else read entered
  in
  match (read_reachable then_ entered_then, read_reachable else_ entered_else) with
  | None, None -> None
  | Some after, None | None, Some after -> Some after
  | Some (after_then, value_then), Some (after_else, value_else) ->
      Some
        ( join_either ~outer:state ~condition (entered_then, after_then) (entered_else, after_else),
          choose condition value_then value_else )

let when_ (state : State.symbolic_state) condition update =
  match condition with
  | Logic.Boolean true -> update state
  | Logic.Boolean false -> state
  | _ ->
      let entered_then = State.restrict state condition
      and entered_else = State.restrict state (Logic.not_ condition) in
      if State.is_unreachable entered_then then state
      else if State.is_unreachable entered_else then update state
      else
        join_either ~outer:state ~condition
          (entered_then, update entered_then)
          (entered_else, entered_else)

let join ?value_type states =
  match states with
  | [] -> None
  | [ (state, value) ] -> Some (state, value)
  | (first, _) :: _ ->
      let condition =
        name_path_condition first
          (Logic.disjunction
             (List.map (fun ((state : State.symbolic_state), _) -> state.condition) states))
      in
      Some
        (merge ?value_type ~condition
           (List.map
              (fun ((state : State.symbolic_state), value) -> (state.condition, state, value))
              states))

let join_states states = Option.map fst (join (List.map (fun state -> (state, None)) states))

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
              Validity.make_validity entry ~assuming:true ty before,
              fun (at : State.symbolic_state) -> Option.map snd (Encoding.find_root at root) )
      | Some _ | None -> None)
    (List.sort_uniq compare
       (List.map (fun (part : State.changed_part) -> (part.root, part.root_description)) changed))

let assume_preserved_validity (after : State.symbolic_state) (preserved : preserved_validity) =
  List.iter
    (fun (_, ty, valid_on_entry, read) ->
      match read after with
      | Some term ->
          Facts.assume after
            (Logic.( ==> ) valid_on_entry
               (Validity.make_validity after ~assuming:true ~deep:true ty term))
      | None -> ())
    preserved

let check_preserved_validity (end_ : State.symbolic_state) location (preserved : preserved_validity)
    =
  List.iter
    (fun (described, ty, valid_on_entry, read) ->
      match read end_ with
      | Some term ->
          Obligations.oblige end_ location
            (Preserved_invariant { type_ = ty; value = described })
            (Logic.( ==> ) valid_on_entry
               (Validity.make_validity end_ ~assuming:false ~deep:true ty term))
      | None -> ())
    preserved

let havoc (state : State.symbolic_state) (changed : State.changed_part list) =
  let preserved = list_preserved_validity state changed in
  let after =
    List.fold_left
      (fun (current : State.symbolic_state) (part : State.changed_part) ->
        match Encoding.find_root current part.root with
        | None -> current
        | Some (ty, whole) -> (
            match
              Encoding.replace_part current.environment ty whole part.fields (fun part_type _ ->
                  Encoding.arrive current "havoc" part_type)
            with
            | None ->
                Facts.raise_bug "code changes a field of `%s`, whose fields the prover cannot see"
                  (Types.show ty)
            | Some term -> State.update_local current part.root term))
      state changed
  in
  assume_preserved_validity after preserved;
  (after, preserved)

let forget_changes (state : State.symbolic_state) (changed : State.changed_part list) =
  let after, _ = havoc state changed in
  let roots =
    List.sort_uniq compare
      (List.map (fun (part : State.changed_part) -> (part.root, part.declared_root_type)) changed)
  in
  Potentials.spend_forgotten roots ~before:state ~after
