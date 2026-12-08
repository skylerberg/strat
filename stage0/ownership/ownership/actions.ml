type view = Borrow_of of Place.t | Copy_of_view_in of Place.t | Capture_of of Mir.source_local

let extract_viewed_place = function
  | Borrow_of place | Copy_of_view_in place -> place
  | Capture_of local -> { root = Local local; steps = [] }

type mut_borrow = { borrowed : Place.t; is_exact : bool }
type mut_source = Reborrow of mut_borrow | Inherit_of of Place.root
type loan = { borrowed : Place.t; mode : Language.Mode.t; duration : Mir.loan_duration }

type borrowed_argument = {
  place : Place.t;
  modified : Place.t list;
  access : Catalog.Ownership.argument_access;
  origin : Source.origin;
  position : int;
}

let modifies_through_captures (argument : borrowed_argument) =
  match argument.access with Listed_by_lambda | Modifying_function -> true | Passed _ -> false

type view_argument = { position : int; views : view list; origin : Source.origin }
type scope_end = { root : Place.root; origin : Source.origin }

type action =
  | Read of Place.t
  | Move of {
      place : Place.t;
      type_ : Types.ty;
      is_returned : bool;
      is_captured : bool;
      is_inside_view : bool;
    }
  | Move_out_of_borrow
  | Mutate of { place : Place.t; modified : Place.t list }
  | Call_modifying_function of Place.t
  | Assign of Place.t
  | Bind of Mir.source_local list
  | Bind_views of { locals : Mir.source_local list; views : view list }
  | Bind_mut_borrows of { holder : Place.root; sources : mut_source list }
  | Store of { place : Place.t; views : view list; replaces_root : bool }
  | Return_view of view list
  | Return_mut_borrow of mut_source list
  | End_scopes of scope_end list
  | Pass_owned_function of view list
  | Start_loan of { loan : int; loans : loan list }
  | End_loans of int list
  | Mut_operands of (mut_source list * Source.origin) list
  | Arguments of {
      borrowed_arguments : borrowed_argument list;
      view_arguments : view_argument list;
    }

type position = { block : Mir.Graph.block; index : int }
type step = { action : action; origin : Source.origin }
type fork_join_block = { branches : position list list }

type fork_join_loop = {
  body : position list;
  pattern_locals : Mir.source_local list;
  temporaries : Mir.local list;
}

type t = {
  body : Mir.Graph.body;
  steps : step list array array;
  fork_join_blocks : fork_join_block list;
  fork_join_loops : fork_join_loop list;
}

type held = Alias of Mir.place | Value of { views : view list; mut_sources : mut_source list }

let make_value ?(mut_sources = []) views = Value { views; mut_sources }

type reach = Place_of of view | Views of view list

let list_reach_views = function Place_of view -> [ view ] | Views views -> views

type builder = {
  context : Context.context;
  moves : Moves.t;
  body : Mir.Graph.body;
  captured : Mir.source_local list;
  modifying_functions : Mir.source_local list;
  held : (Mir.local, held) Hashtbl.t;
  carried_sources : (Mir.local, view list) Hashtbl.t;
  returned_temporaries : Mir.local list;
  loop_body_starts : (Mir.Graph.block, int) Hashtbl.t;
  mutable unassigned_locals : Mir.local list;
  mutable position : position;
  mutable written : step list;
}

let raise_bug message = Compiler_bug.raise_bug ~stage:"Ownership" message
let emit builder action origin = builder.written <- { action; origin } :: builder.written
let lookup_local_info (builder : builder) local = builder.body.locals.(local)

let find_core_local builder (local : Mir.local) =
  match (lookup_local_info builder local).kind with
  | Source { local; _ } -> Some local
  | Temporary | Alias -> None

let union known added = known @ List.filter (fun item -> not (List.mem item known)) added

let list_held_views (held : held) =
  match held with
  | Value { views; _ } -> views
  | Alias _ -> raise_bug "the views of a local that stands for a place"

let list_held_mut_sources (held : held) =
  match held with Value { mut_sources; _ } -> mut_sources | Alias _ -> []

let merge_held (known : held) (value : held) : held =
  if known = value then value
  else
    match (known, value) with
    | Value known, Value value ->
        Value
          {
            views = union known.views value.views;
            mut_sources = union known.mut_sources value.mut_sources;
          }
    | (Alias _ | Value _), _ -> raise_bug "a local assigned values of two kinds"

let hold builder (place : Mir.place) (value : held) =
  match place with
  | { root = Local local; projections = [] } ->
      Hashtbl.replace builder.held local
        (match Hashtbl.find_opt builder.held local with
        | Some known -> merge_held known value
        | None -> value)
  | _ -> ()

let rec resolve_alias builder (place : Mir.place) : Mir.place =
  match place.root with
  | Local local -> (
      match Hashtbl.find_opt builder.held local with
      | Some (Alias aliased) ->
          let aliased = resolve_alias builder aliased in
          { aliased with projections = aliased.projections @ place.projections }
      | _ -> place)
  | Constant _ | Literal _ -> place

let is_alias builder local =
  match Hashtbl.find_opt builder.held local with Some (Alias _) -> true | _ -> false

let make_place (root : Place.root) (projections : Mir.projection list) : Place.t =
  List.fold_left
    (fun (place : Place.t) (projection : Mir.projection) ->
      match projection with
      | Field field | Variant_field { field; _ } ->
          { place with steps = place.steps @ [ Field field ] }
      | Tuple_element index -> { place with steps = place.steps @ [ Tuple_element index ] }
      | Deref -> place
      | Element { node; _ } -> { place with steps = place.steps @ [ Element node ] }
      | Range { node; _ } -> { place with steps = place.steps @ [ Range node ] })
    { root; steps = [] } projections

let track_place builder (place : Mir.place) : Place.t option =
  let place = resolve_alias builder place in
  let root =
    match place.root with
    | Constant { path; _ } -> Some (Place.Constant path)
    | Literal _ -> None
    | Local local -> (
        match find_core_local builder local with
        | Some local -> Some (Place.Local local)
        | None when Mir.is_in_sequence place && (lookup_local_info builder local).kind = Temporary
          ->
            Some (Place.Temporary local)
        | None -> None)
  in
  Option.map (fun root -> make_place root place.projections) root

let is_temporary builder (place : Mir.place) =
  match (resolve_alias builder place).root with
  | Local local -> (lookup_local_info builder local).kind = Temporary
  | Constant _ | Literal _ -> false

let is_inside_view builder (place : Mir.place) =
  let interface = builder.context.lookups.interface in
  let normalize type_ =
    Interface.Impls.normalize interface ~list_bounds:builder.context.list_bounds type_
  in
  let find_field_type type_ ~variant field =
    match Types.strip_view (normalize type_) with
    | Types.Named { path; arguments } -> (
        match Interface.Definition.find_type_interface interface path with
        | Some type_interface ->
            let fields =
              match variant with
              | None -> Types.instantiate_fields type_interface arguments
              | Some variant ->
                  Option.bind (Types.instantiate_variants type_interface arguments) (fun variants ->
                      Option.bind
                        (List.find_opt
                           (fun (declared : Types.variant) -> declared.variant_name = variant)
                           variants)
                        (fun (declared : Types.variant) -> declared.fields))
            in
            Option.bind fields (fun fields ->
                Option.map
                  (fun (declared : Types.field) -> declared.field_type)
                  (List.find_opt
                     (fun (declared : Types.field) -> declared.field_name = field)
                     fields))
        | None -> None)
    | _ -> None
  in
  let rec walk type_ (projections : Mir.projection list) =
    match projections with
    | _ when Types.is_view (normalize type_) -> true
    | [] -> false
    | Field field :: rest -> (
        match find_field_type type_ ~variant:None field with
        | Some field_type -> walk field_type rest
        | None -> false)
    | Tuple_element index :: rest -> (
        match Types.strip_view (normalize type_) with
        | Types.Tuple elements -> (
            match List.nth_opt elements index with
            | Some element_type -> walk element_type rest
            | None -> false)
        | _ -> false)
    | Variant_field { variant; field } :: rest -> (
        match find_field_type type_ ~variant:(Some variant) field with
        | Some field_type -> walk field_type rest
        | None -> false)
    | Deref :: rest -> walk (Types.strip_mut (normalize type_)) rest
    | Element { sequence; _ } :: rest -> (
        Types.is_view sequence
        ||
        match Types.find_sequence_element (Types.strip_view (normalize sequence)) with
        | Some element -> walk element rest
        | None -> false)
    | Range { sequence; _ } :: rest -> Types.is_view sequence || walk sequence rest
  in
  match place.root with
  | Local local -> walk (lookup_local_info builder local).type_ place.projections
  | Constant _ | Literal _ -> false

let access_place builder (place : Mir.place) ~(borrowed_as : Types.ty option) =
  let place = resolve_alias builder place in
  let ranges_an_owner =
    match List.rev place.projections with
    | Range { sequence; _ } :: _ -> not (Types.is_view sequence)
    | (Element _ | Field _ | Tuple_element _ | Variant_field _ | Deref) :: _ | [] -> false
  in
  match (track_place builder place, borrowed_as) with
  | Some tracked, None when ranges_an_owner -> Views [ Borrow_of tracked ]
  | Some tracked, None -> Views [ Copy_of_view_in tracked ]
  | Some tracked, Some type_ ->
      Place_of
        (if
           is_inside_view builder place
           || (Context.borrows_nothing builder.context type_ && not ranges_an_owner)
         then Copy_of_view_in tracked
         else Borrow_of tracked)
  | None, _ -> (
      match place.root with
      | Constant _ | Literal _ -> Views []
      | Local local -> (
          let info = lookup_local_info builder local in
          let is_owned_temporary =
            info.kind = Temporary
            && (not (Types.is_mut info.type_))
            && (not (is_inside_view builder place))
            &&
            match borrowed_as with
            | Some type_ ->
                (not (Context.borrows_nothing builder.context type_))
                && not (Context.is_view builder.context type_)
            | None -> false
          in
          match Hashtbl.find_opt builder.held local with
          | (Some (Value _) | None) when is_owned_temporary ->
              Views [ Borrow_of { root = Temporary local; steps = [] } ]
          | Some (Value { views; _ }) -> Views views
          | None -> Views []
          | Some (Alias _) -> raise_bug "an untracked local that names a place"))

let list_copy_views builder place = list_reach_views (access_place builder place ~borrowed_as:None)

let list_operand_carried_views builder (operand : Mir.operand) =
  match operand with
  | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> (
      let resolved = resolve_alias builder place in
      match resolved.root with
      | Local local when Hashtbl.mem builder.carried_sources local ->
          Hashtbl.find builder.carried_sources local
      | _ -> (
          match track_place builder resolved with
          | Some tracked -> [ Copy_of_view_in tracked ]
          | None -> list_copy_views builder resolved))
  | Immediate _ -> []

let access_operand builder ~is_use_by_reference (operand : Mir.operand) =
  match operand with
  | Borrow { place; type_; _ } -> access_place builder place ~borrowed_as:(Some type_)
  | Use { place; type_; _ } ->
      access_place builder place ~borrowed_as:(if is_use_by_reference then Some type_ else None)
  | Take { place; _ } -> access_place builder place ~borrowed_as:None
  | Immediate _ -> Views []

let access_value builder operand = access_operand builder ~is_use_by_reference:false operand

let access_argument builder (mode : Language.Mode.t) operand =
  access_operand builder ~is_use_by_reference:(mode <> Own) operand

let find_reached_place = function
  | Place_of view -> Some (extract_viewed_place view)
  | Views _ -> None

let find_operand_type : Mir.operand -> Types.ty option = function
  | Use { type_; _ } | Borrow { type_; _ } | Take { type_; _ } -> Some type_
  | Immediate _ -> None

let find_operand_origin : Mir.operand -> Source.origin option = function
  | Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ } -> Some origin
  | Immediate _ -> None

let is_view_operand builder operand =
  match find_operand_type operand with
  | Some type_ -> Context.may_be_view builder.context type_
  | None -> false

let list_operand_views builder operand = list_reach_views (access_value builder operand)

let list_argument_views builder mode operand =
  list_reach_views (access_argument builder mode operand)

let list_given_views builder (operand : Mir.operand) =
  match operand with
  | (Use _ | Take _) when not (is_view_operand builder operand) -> []
  | Use _ | Take _ | Borrow _ | Immediate _ -> list_operand_views builder operand

let find_borrowed_place builder (mode : Language.Mode.t) operand =
  match access_argument builder mode operand with
  | Place_of view -> Some (extract_viewed_place view)
  | Views _ -> None

let find_stored_type builder (mode : Language.Mode.t) operand =
  match access_argument builder mode operand with
  | Place_of _ -> find_operand_type operand
  | Views _ -> None

let list_borrow_mut_sources builder (place : Mir.place) : mut_source list =
  let place = resolve_alias builder place in
  match track_place builder place with
  | Some tracked -> [ Reborrow { borrowed = tracked; is_exact = true } ]
  | None -> (
      match place.root with
      | Local local when (lookup_local_info builder local).kind = Temporary ->
          if Types.is_mut (lookup_local_info builder local).type_ then
            [ Inherit_of (Temporary local) ]
          else
            [
              Reborrow
                { borrowed = make_place (Temporary local) place.projections; is_exact = true };
            ]
      | Local _ | Constant _ | Literal _ -> [])

let list_operand_mut_sources builder (operand : Mir.operand) : mut_source list =
  match operand with
  | Borrow { place; mode = Mut; type_; _ } when Types.is_mut type_ ->
      list_borrow_mut_sources builder place
  | (Use { place; type_; _ } | Take { place; type_; _ })
    when Context.holds_mut builder.context type_ -> (
      let place = resolve_alias builder place in
      match track_place builder place with
      | Some tracked -> [ Inherit_of tracked.root ]
      | None -> (
          match place.root with
          | Local local when (lookup_local_info builder local).kind = Temporary ->
              [ Inherit_of (Temporary local) ]
          | Local _ | Constant _ | Literal _ -> []))
  | Use _ | Borrow _ | Take _ | Immediate _ -> []

let result_may_view builder (mode : Language.Mode.t) type_ =
  (mode <> Own && not (Context.borrows_nothing builder.context type_))
  || Context.may_be_view builder.context type_

let find_viewable_argument builder ({ mode; value; _ } : Mir.argument) =
  match find_operand_type value with
  | Some type_ when result_may_view builder mode type_ -> Some (mode, value)
  | _ -> None

let list_viewable_arguments builder (call : Mir.call) =
  List.filter_map (find_viewable_argument builder) (Mir.list_parameter_arguments call)

let is_captured builder (place : Place.t) =
  match place.root with
  | Local local -> List.mem local builder.captured
  | Temporary _ | Constant _ | Environment -> false

let evaluate builder ~is_returned (use : Moves.use) =
  let read place origin =
    Option.iter (fun tracked -> emit builder (Read tracked) origin) (track_place builder place)
  in
  match use.operand with
  | Some
      ( Use { place; type_; origin; _ }
      | Borrow { place; type_; origin; _ }
      | Take { place; type_; origin } )
    when use.moves -> (
      let place = resolve_alias builder place in
      let is_inside_view = is_inside_view builder place in
      let emit_move tracked =
        emit builder
          (Move
             {
               place = tracked;
               type_;
               is_returned;
               is_captured = is_captured builder tracked;
               is_inside_view;
             })
          origin
      in
      let moves_through_untracked_deref =
        List.mem Mir.Deref place.projections
        &&
        match place.root with
        | Local local -> not (Moves.is_borrowed_mut builder.moves local)
        | Constant _ | Literal _ -> true
      in
      if moves_through_untracked_deref then emit builder Move_out_of_borrow origin
      else
        match (track_place builder place, place.root) with
        | Some ({ root = Constant _; _ } as tracked), _
          when builder.context.is_constant && Option.is_none use.passed ->
            emit builder (Read tracked) origin
        | Some tracked, _ -> emit_move tracked
        | None, Local local
          when is_inside_view && (lookup_local_info builder local).kind = Temporary ->
            emit_move (make_place (Temporary local) place.projections)
        | None, _ -> ())
  | Some (Use { place; origin; _ } | Take { place; origin; _ }) -> read place origin
  | Some (Borrow { place; mode = Read | Own; origin; _ }) -> (
      match place.root with Local local when is_alias builder local -> () | _ -> read place origin)
  | None -> read use.place use.origin
  | Some (Borrow { mode = Mut; _ } | Immediate _) -> ()

let find_modified_parts builder (callee : Mir.callee) position (operand : Mir.operand)
    (place : Place.t) =
  Option.bind (find_operand_type operand) (fun argument_type ->
      Context.list_modified_parts builder.context callee position argument_type place)

let find_place_type builder (place : Mir.place) =
  let place = resolve_alias builder place in
  let interface = builder.context.lookups.interface in
  let normalize type_ =
    Interface.Impls.normalize interface ~list_bounds:builder.context.list_bounds type_
  in
  let rec step_projections type_ = function
    | [] -> Some type_
    | Mir.Deref :: rest -> step_projections (Types.strip_mut (normalize type_)) rest
    | Mir.Field field :: rest -> (
        match
          Interface.Definition.find_field_path_type interface ~package:builder.context.package
            (normalize type_) [ field ]
        with
        | Ok field_type -> step_projections field_type rest
        | Error _ -> None)
    | (Tuple_element _ | Variant_field _ | Element _ | Range _) :: _ -> None
  in
  match place.root with
  | Local local -> step_projections (lookup_local_info builder local).type_ place.projections
  | Constant _ | Literal _ -> None

let borrow_mut builder (operand : Mir.operand) =
  Option.iter
    (fun origin ->
      Option.iter
        (fun place -> emit builder (Mutate { place; modified = [ place ] }) origin)
        (find_reached_place (access_argument builder Mut operand)))
    (find_operand_origin operand)

let is_modifying_function builder (place : Place.t) =
  match place with
  | { root = Local local; steps = [] } -> List.mem local builder.modifying_functions
  | _ -> false

let list_modifying_functions builder mode operand =
  match builder.modifying_functions with
  | [] -> []
  | _ :: _ ->
      List.sort_uniq compare
        (List.filter (is_modifying_function builder)
           (List.map extract_viewed_place (list_argument_views builder mode operand)))

let list_argument_modified builder (call : Mir.call) position (argument : Mir.argument) place =
  if argument.is_borrowed_capture then [ place ]
  else
    match find_modified_parts builder call.callee position argument.value place with
    | Some parts -> List.map fst parts
    | None -> [ place ]

let emit_call builder (call : Mir.call) origin =
  let emit_calls_of mode operand =
    Option.iter
      (fun operand_origin ->
        List.iter
          (fun place -> emit builder (Call_modifying_function place) operand_origin)
          (list_modifying_functions builder mode operand))
      (find_operand_origin operand)
  in
  (match call.callee.target with
  | Indirect callee -> emit_calls_of Read callee
  | Function _ | Trait_method _ | Capability_method _ | Intrinsic _ -> ());
  List.iteri
    (fun position ({ mode; value; _ } as argument : Mir.argument) ->
      emit_calls_of mode value;
      if mode = Mut then
        Option.iter
          (fun argument_origin ->
            Option.iter
              (fun place ->
                emit builder
                  (Mutate
                     {
                       place;
                       modified = list_argument_modified builder call position argument place;
                     })
                  argument_origin)
              (find_reached_place (access_argument builder Mut value)))
          (find_operand_origin value))
    call.arguments;
  let borrowed_arguments =
    List.concat
      (List.mapi
         (fun position ({ mode; value; is_borrowed_capture; _ } as argument : Mir.argument) ->
           match find_operand_origin value with
           | None -> []
           | Some origin ->
               let modifying_functions = list_modifying_functions builder mode value in
               let passed =
                 match find_borrowed_place builder mode value with
                 | Some place when not (List.mem place modifying_functions) ->
                     let modified =
                       if mode = Mut then
                         list_argument_modified builder call position argument place
                       else []
                     and access : Catalog.Ownership.argument_access =
                       if is_borrowed_capture then Listed_by_lambda else Passed mode
                     in
                     [ { place; modified; access; origin; position } ]
                 | Some _ | None -> []
               in
               passed
               @ List.map
                   (fun place ->
                     { place; modified = [ place ]; access = Modifying_function; origin; position })
                   modifying_functions)
         call.arguments)
  in
  let view_arguments =
    List.concat
      (List.mapi
         (fun position ({ mode; value; _ } : Mir.argument) ->
           if is_view_operand builder value then
             let borrowed = find_borrowed_place builder mode value in
             match
               ( find_operand_origin value,
                 List.filter
                   (fun view ->
                     Some view <> Option.map (fun place -> Borrow_of place) borrowed
                     && not (is_modifying_function builder (extract_viewed_place view)))
                   (list_argument_views builder mode value) )
             with
             | Some _, [] | None, _ -> []
             | Some origin, views -> [ { position; views; origin } ]
           else [])
         call.arguments)
  in
  if List.length borrowed_arguments > 1 || (borrowed_arguments <> [] && view_arguments <> []) then
    emit builder (Arguments { borrowed_arguments; view_arguments }) origin;
  let can_store_in target (other : Mir.operand) =
    match find_operand_type other with
    | Some (Types.Function stored) when not (Context.may_be_view builder.context stored.return_type)
      ->
        Context.holds_function_accepting builder.context stored target
    | _ -> true
  in
  List.iteri
    (fun position (argument : Mir.argument) ->
      match argument with
      | { mode = Mut; value = target; _ } -> (
          match (find_borrowed_place builder Mut target, find_stored_type builder Mut target) with
          | Some place, Some stored_type ->
              let targets =
                match find_modified_parts builder call.callee position target place with
                | Some parts -> parts
                | None -> [ (place, stored_type) ]
              in
              List.iter
                (fun (target_place, target_type) ->
                  if Context.may_be_view builder.context target_type then
                    let stored_views =
                      List.concat
                        (List.mapi
                           (fun other_position (argument : Mir.argument) ->
                             match find_viewable_argument builder argument with
                             | Some (other_mode, other)
                               when other != target && is_view_operand builder other
                                    && can_store_in target_type other
                                    && Context.can_callee_store_argument builder.context call.callee
                                         other_position -> (
                                 match find_operand_type other with
                                 | Some other_type
                                   when Context.is_view builder.context other_type
                                        && not
                                             (Context.is_read_only_self_parameter builder.context
                                                call.callee other_position) ->
                                     list_argument_views builder other_mode other
                                 | Some _ | None -> list_operand_carried_views builder other)
                             | _ -> [])
                           (Mir.list_parameter_arguments call))
                    in
                    emit builder
                      (Store { place = target_place; views = stored_views; replaces_root = false })
                      origin)
                targets
          | _ -> ())
      | _ -> ())
    (Mir.list_parameter_arguments call);
  List.iteri
    (fun position (argument : Mir.argument) ->
      match argument with
      | { mode = Own; value = Use { type_ = Types.Function _; origin; _ } as value; _ }
        when Context.stores_function builder.context call.callee position ->
          emit builder (Pass_owned_function (list_argument_views builder Own value)) origin
      | _ -> ())
    call.arguments

let list_result_views builder (call : Mir.call) =
  match Context.find_callee_views builder.context call.callee with
  | None ->
      List.concat_map
        (fun (mode, value) -> list_argument_views builder mode value)
        (list_viewable_arguments builder call)
  | Some targets ->
      let arguments = Mir.list_parameter_arguments call in
      let list_target_views ({ position; field_path; carried_only } : Types.viewed) =
        match List.nth_opt arguments position with
        | None -> []
        | Some ({ mode; value; _ } : Mir.argument) -> (
            match find_operand_type value with
            | None -> []
            | Some argument_type -> (
                let extend_place (place : Mir.place) =
                  {
                    place with
                    projections =
                      place.projections @ List.map (fun field -> Mir.Field field) field_path;
                  }
                in
                if carried_only then
                  if not (Context.may_be_view builder.context argument_type) then []
                  else
                    match value with
                    | Borrow { place; _ } | Use { place; _ } | Take { place; _ } ->
                        list_reach_views
                          (access_place builder (extend_place place) ~borrowed_as:None)
                    | Immediate _ -> []
                else if field_path = [] then
                  if result_may_view builder mode argument_type then
                    list_argument_views builder mode value
                  else []
                else
                  match
                    (value, Context.resolve_viewed_field builder.context argument_type field_path)
                  with
                  | (Borrow { place; _ } | Use { place; _ } | Take { place; _ }), Some field_type ->
                      if not (result_may_view builder mode field_type) then []
                      else
                        let borrowed_as = if mode = Own then None else Some field_type in
                        list_reach_views (access_place builder (extend_place place) ~borrowed_as)
                  | _ ->
                      if result_may_view builder mode argument_type then
                        list_argument_views builder mode value
                      else []))
      in
      List.concat_map list_target_views targets

let list_call_mut_sources builder (call : Mir.call) : mut_source list =
  List.concat
    (List.mapi
       (fun position ({ mode; value; _ } as argument : Mir.argument) ->
         if mode = Language.Mode.Mut then
           match find_borrowed_place builder Mut value with
           | Some place ->
               List.map
                 (fun modified -> Reborrow { borrowed = modified; is_exact = false })
                 (list_argument_modified builder call position argument place)
           | None -> (
               match value with
               | Borrow { place; _ } | Use { place; _ } -> (
                   match (resolve_alias builder place).root with
                   | Local local when (lookup_local_info builder local).kind = Temporary ->
                       if Types.is_mut (lookup_local_info builder local).type_ then
                         [ Inherit_of (Temporary local) ]
                       else
                         [
                           Reborrow
                             { borrowed = { root = Temporary local; steps = [] }; is_exact = false };
                         ]
                   | Local _ | Constant _ | Literal _ -> [])
               | Take _ | Immediate _ -> [])
         else if
           Option.fold ~none:false
             ~some:(Context.holds_mut builder.context)
             (find_operand_type value)
         then list_operand_mut_sources builder value
         else [])
       call.arguments)

let emit_mut_borrow_mutations builder (value : Mir.rvalue) origin =
  let emit_operand = function
    | Mir.Borrow { place; mode = Mut; type_; origin = borrow_origin } when Types.is_mut type_ ->
        Option.iter
          (fun tracked ->
            emit builder (Mutate { place = tracked; modified = [ tracked ] }) borrow_origin)
          (track_place builder place)
    | _ -> ()
  in
  let emit_operands operands =
    List.iter emit_operand operands;
    let mut_operands =
      List.filter_map
        (fun operand ->
          match (find_operand_type operand, find_operand_origin operand) with
          | Some type_, Some operand_origin when Context.holds_mut builder.context type_ ->
              Some (list_operand_mut_sources builder operand, operand_origin)
          | _ -> None)
        operands
    in
    if List.length mut_operands > 1 then emit builder (Mut_operands mut_operands) origin
  in
  match value with
  | Operand operand -> emit_operand operand
  | Tuple elements | Array elements -> emit_operands elements
  | Construct { fields; _ } -> emit_operands (List.map snd fields)
  | Operation _ | Compare _ | Not _ | Is_variant _ | Convert _ | Copy _ | Function_value _
  | Lambda _ | Value_parameter _ ->
      ()

let compute_rvalue_held builder ?result_type (value : Mir.rvalue) : held =
  match value with
  | Operand (Use { place = { root = Local local; projections } as place; _ } as operand)
    when (lookup_local_info builder local).kind = Temporary && not (Mir.is_in_sequence place) -> (
      let mut_sources = list_operand_mut_sources builder operand in
      match (Hashtbl.find_opt builder.held local, projections) with
      | Some (Value value), _ :: _ -> Value { value with mut_sources }
      | Some (Value value), [] ->
          Value { value with mut_sources = union value.mut_sources mut_sources }
      | Some copied, _ -> copied
      | None, _ -> make_value ~mut_sources [])
  | Operand operand ->
      make_value
        ~mut_sources:(list_operand_mut_sources builder operand)
        (list_operand_views builder operand)
  | Operation _ | Compare _ | Is_variant _ | Function_value _ | Value_parameter _ -> make_value []
  | Not operand | Convert { value = operand; _ } -> make_value (list_operand_views builder operand)
  | Copy operand ->
      make_value
        (match result_type with
        | Some type_ when Context.is_view builder.context type_ ->
            list_operand_views builder operand
        | Some type_ when Context.may_be_view builder.context type_ ->
            list_operand_carried_views builder operand
        | None when is_view_operand builder operand -> list_operand_carried_views builder operand
        | _ -> [])
  | Construct { fields; _ } ->
      let supplied = List.map snd fields in
      Value
        {
          views = List.concat_map (list_given_views builder) supplied;
          mut_sources = List.concat_map (list_operand_mut_sources builder) supplied;
        }
  | Tuple elements ->
      Value
        {
          views = List.concat_map (list_given_views builder) elements;
          mut_sources = List.concat_map (list_operand_mut_sources builder) elements;
        }
  | Array elements -> make_value (List.concat_map (list_given_views builder) elements)
  | Lambda { captures = []; _ } -> make_value []
  | Lambda { captures; _ } ->
      make_value
        (Borrow_of { root = Environment; steps = [] }
        :: List.filter_map
             (fun (capture : Mir.capture) ->
               if capture.is_modified then None else Some (Capture_of capture.local))
             captures)

let emit_bound_value builder (local : Mir.local) (source_local : Mir.source_local)
    (value : Mir.rvalue) origin =
  let type_ = (lookup_local_info builder local).type_ in
  let holds_views = Context.may_be_view builder.context type_ in
  let holds_mut = Context.holds_mut builder.context type_ in
  let views =
    match value with
    | Operand (Borrow { place; mode = Read; type_ = part_type; _ } as borrowed) ->
        if
          holds_views || is_temporary builder place
          || Option.is_some (track_place builder place)
             && not (Context.is_plain builder.context part_type)
        then list_operand_views builder borrowed
        else []
    | _ when holds_views -> list_held_views (compute_rvalue_held builder ~result_type:type_ value)
    | _ -> []
  in
  if views <> [] then begin
    let demote = List.map (function Borrow_of place -> Copy_of_view_in place | other -> other) in
    let carried =
      match value with
      | Operand (Borrow { place; _ } | Use { place; _ } | Take { place; _ }) -> (
          match (resolve_alias builder place).root with
          | Local root when Hashtbl.mem builder.carried_sources root ->
              Hashtbl.find builder.carried_sources root
          | _ -> demote views)
      | _ -> demote views
    in
    Hashtbl.replace builder.carried_sources local carried
  end;
  let aliases_literal =
    match value with
    | Operand (Borrow { place = { root = Literal _; _ }; mode = Read; _ }) -> true
    | _ -> false
  in
  if holds_views || aliases_literal || views <> [] then
    emit builder (Bind_views { locals = [ source_local ]; views }) origin;
  let mut_sources =
    match value with
    | Operand (Borrow { place; mode = Mut; type_ = part_type; _ }) when not (Types.is_mut part_type)
      ->
        list_borrow_mut_sources builder place
    | _ when holds_mut ->
        list_held_mut_sources (compute_rvalue_held builder ~result_type:type_ value)
    | _ -> []
  in
  if holds_mut || mut_sources <> [] then
    emit builder
      (Bind_mut_borrows { holder = Place.Local source_local; sources = mut_sources })
      origin

let list_returned_temporaries (body : Mir.Graph.body) =
  let returned = ref [] in
  Array.iter
    (fun (block : Mir.Graph.basic_block) ->
      match block.terminator with
      | Return (Some (Use { place = { root = Local local; projections = [] }; _ }))
      | Cancel
          { returned = Some (Use { place = { root = Local local; projections = [] }; _ }, _); _ }
        when body.locals.(local).kind = Temporary ->
          returned := local :: !returned
      | _ -> ())
    body.blocks;
  let changed = ref true in
  while !changed do
    changed := false;
    Array.iter
      (fun (block : Mir.Graph.basic_block) ->
        List.iter
          (fun (statement : Mir.Graph.statement) ->
            match statement.kind with
            | Basic
                (Assign
                   {
                     target = { root = Local target; projections = [] };
                     value = Operand (Use { place = { root = Local source; projections = [] }; _ });
                     _;
                   })
              when List.mem target !returned
                   && body.locals.(source).kind = Temporary
                   && not (List.mem source !returned) ->
                returned := source :: !returned;
                changed := true
            | Basic _ | Provide_start _ | Provide_end -> ())
          block.statements)
      body.blocks
  done;
  !returned

let list_loans builder (borrowed : Mir.operand) mode duration : loan list =
  List.map
    (fun view : loan -> { borrowed = extract_viewed_place view; mode; duration })
    (list_given_views builder borrowed)

let read_uses builder ?(is_returned = fun _ -> false) ?(skip = fun _ -> false) uses =
  List.iter
    (fun (use : Moves.use) ->
      if not (skip use) then evaluate builder ~is_returned:(is_returned use) use)
    uses

let record_temporary_views builder (place : Mir.place) (held : held) origin =
  match place with
  | { root = Local local; projections = [] }
    when (lookup_local_info builder local).kind = Temporary
         && (not (List.mem local builder.returned_temporaries))
         && Context.may_be_view builder.context (lookup_local_info builder local).type_ ->
      let views = list_held_views held in
      if views <> [] then
        emit builder
          (Store
             { place = { root = Place.Temporary local; steps = [] }; views; replaces_root = true })
          origin
  | _ -> ()

let record_temporary_mut_borrows builder (place : Mir.place) (held : held) origin =
  match place with
  | { root = Local local; projections = [] }
    when (lookup_local_info builder local).kind = Temporary
         && Context.holds_mut builder.context (lookup_local_info builder local).type_ ->
      emit builder
        (Bind_mut_borrows { holder = Place.Temporary local; sources = list_held_mut_sources held })
        origin
  | _ -> ()

let emit_statement builder (statement : Mir.Graph.statement) =
  let origin = statement.origin in
  let uses = Moves.list_statement_uses builder.moves statement in
  match statement.kind with
  | Provide_start { provided; _ } ->
      read_uses builder uses;
      List.iter
        (fun (provided : Mir.provided) ->
          if provided.mode = Mut then borrow_mut builder provided.value)
        provided
  | Provide_end -> ()
  | Basic basic -> (
      match basic with
      | Live locals ->
          builder.unassigned_locals <- locals @ builder.unassigned_locals;
          let core = List.filter_map (find_core_local builder) locals in
          if core <> [] then emit builder (Bind core) origin
      | Dead locals ->
          let ended =
            List.filter_map
              (fun local ->
                let info = lookup_local_info builder local in
                match info.kind with
                | Temporary -> Some { root = Place.Temporary local; origin = info.origin }
                | Source { local = core; _ } ->
                    Some { root = Place.Local core; origin = info.origin }
                | Alias -> None)
              locals
          in
          if ended <> [] then emit builder (End_scopes ended) origin
      | Assign { target = { root = Local local; projections = [] } as target; value; _ }
        when List.mem local builder.unassigned_locals
             ||
             match (lookup_local_info builder local).kind with
             | Temporary -> true
             | Alias -> not (Hashtbl.mem builder.held local)
             | Source _ -> false -> (
          builder.unassigned_locals <-
            List.filter (fun unassigned -> unassigned <> local) builder.unassigned_locals;
          match (lookup_local_info builder local).kind with
          | Temporary -> (
              match value with
              | Operand (Use { place; _ } as operand)
                when List.mem local builder.returned_temporaries
                     && Option.is_some (track_place builder place) ->
                  read_uses builder ~is_returned:(fun _ -> true) uses;
                  let held =
                    make_value
                      ~mut_sources:(list_operand_mut_sources builder operand)
                      (list_copy_views builder place)
                  in
                  hold builder target held;
                  record_temporary_views builder target held origin;
                  record_temporary_mut_borrows builder target held origin
              | Operand (Borrow { mode = Read | Own; _ }) ->
                  raise_bug "a temporary assigned a non-mut borrow"
              | _ ->
                  read_uses builder uses;
                  emit_mut_borrow_mutations builder value origin;
                  let held =
                    compute_rvalue_held builder ~result_type:(lookup_local_info builder local).type_
                      value
                  in
                  hold builder target held;
                  record_temporary_views builder target held origin;
                  record_temporary_mut_borrows builder target held origin)
          | Alias -> (
              read_uses builder uses;
              match value with
              | Operand (Borrow { place; _ }) -> hold builder target (Alias place)
              | _ -> raise_bug "an alias local that holds no borrow")
          | Source { local = core; _ } ->
              read_uses builder uses;
              emit_mut_borrow_mutations builder value origin;
              emit_bound_value builder local core value origin)
      | Assign { target; value; _ } -> (
          read_uses builder uses;
          emit_mut_borrow_mutations builder value origin;
          let target = resolve_alias builder target in
          let result =
            compute_rvalue_held builder ?result_type:(find_place_type builder target) value
          in
          match track_place builder target with
          | Some place -> (
              emit builder (Assign place) origin;
              match value with
              | Operand operand when is_view_operand builder operand ->
                  emit builder
                    (Store
                       { place; views = list_held_views result; replaces_root = place.steps = [] })
                    origin
              | _ -> ())
          | None -> hold builder { target with projections = [] } result)
      | Call { destination; call = called } ->
          read_uses builder uses;
          emit_call builder called origin;
          Option.iter
            (fun destination ->
              let mut_sources =
                match destination with
                | { Mir.root = Local local; projections = [] }
                  when Context.holds_mut builder.context (lookup_local_info builder local).type_ ->
                    list_call_mut_sources builder called
                | _ -> []
              in
              let views =
                match destination with
                | { Mir.root = Local local; projections = [] }
                  when Context.may_be_view builder.context (lookup_local_info builder local).type_
                  ->
                    list_result_views builder called
                | _ -> []
              in
              let held = make_value ~mut_sources views in
              hold builder destination held;
              record_temporary_views builder destination held origin;
              record_temporary_mut_borrows builder destination held origin;
              match destination with
              | { Mir.root = Local local; projections = [] }
                when Context.holds_mut builder.context (lookup_local_info builder local).type_ -> (
                  match find_core_local builder local with
                  | Some core ->
                      emit builder
                        (Bind_mut_borrows { holder = Place.Local core; sources = mut_sources })
                        origin
                  | None -> ())
              | _ -> ())
            destination
      | Assert _ | Echo _ -> read_uses builder uses
      | Loan_start { loan; borrowed; mode; duration } ->
          let loans = list_loans builder borrowed mode duration in
          emit builder (Start_loan { loan; loans }) origin;
          if duration = Loop_body then
            Hashtbl.replace builder.loop_body_starts builder.position.block
              (builder.position.index + 1)
      | Loan_end loans -> emit builder (End_loans loans) origin)

let pull builder (iteration : Mir.iteration) origin =
  match iteration with
  | Pull { cursor; next; _ } ->
      Option.iter
        (fun tracked ->
          let modified =
            match
              Option.bind (find_place_type builder cursor) (fun cursor_type ->
                  Context.list_modified_parts builder.context next 0 cursor_type tracked)
            with
            | Some parts -> List.map fst parts
            | None -> [ tracked ]
          in
          emit builder (Mutate { place = tracked; modified }) origin)
        (track_place builder cursor)
  | Range _ -> ()

let emit_terminator builder ~returns_to_caller ~has_views_clause (basic : Mir.Graph.basic_block) =
  let origin = basic.terminator_origin in
  let uses = Moves.list_terminator_uses builder.moves basic in
  let return_value value =
    read_uses builder
      ~is_returned:(fun (use : Moves.use) ->
        match use.operand with
        | Some (Use { place; _ }) -> not (is_temporary builder place)
        | _ -> false)
      uses;
    match value with
    | Some value -> (
        (match value with
        | Mir.Borrow { place; mode = Mut; type_; origin = borrow_origin } when Types.is_mut type_ ->
            Option.iter
              (fun tracked ->
                emit builder (Mutate { place = tracked; modified = [ tracked ] }) borrow_origin)
              (track_place builder place)
        | _ -> ());
        match find_operand_type value with
        | Some type_ when returns_to_caller || has_views_clause ->
            if Context.may_be_view builder.context type_ then
              emit builder (Return_view (list_operand_views builder value)) origin;
            if returns_to_caller && Context.holds_mut builder.context type_ then
              emit builder (Return_mut_borrow (list_operand_mut_sources builder value)) origin
        | _ -> ())
    | None -> ()
  in
  match basic.terminator with
  | Branch _ -> read_uses builder uses
  | For { iteration; part; _ } -> (
      let part_place = { Mir.root = Local part; projections = [] } in
      match iteration with
      | Range _ -> read_uses builder uses
      | Pull { cursor; _ } ->
          pull builder iteration origin;
          hold builder part_place (make_value (list_copy_views builder cursor)))
  | Return value -> return_value value
  | Cancel { returned; _ } -> return_value (Option.map fst returned)
  | Iteration_end { loop } ->
      pull builder (Mir.Graph.read_loop_head builder.body loop).iteration origin
  | Join _ | Goto _ | Fork _ | Unreachable | Written_unreachable | Todo -> ()

let of_body context moves (body : Mir.Graph.body) ~returns_to_caller ~has_views_clause : t =
  let builder =
    {
      context;
      moves;
      body;
      captured =
        List.filter_map
          (fun local ->
            match body.locals.(local).kind with
            | Source { local = core; mode = Read | Own; _ } -> Some core
            | Source { mode = Mut; _ } | Temporary | Alias -> None)
          body.captures;
      modifying_functions =
        List.filter_map
          (fun (info : Mir.local_info) ->
            match info.kind with
            | Source { local; _ } when Types.may_modify_captures info.type_ -> Some local
            | Source _ | Temporary | Alias -> None)
          (Array.to_list body.locals);
      held = Hashtbl.create 32;
      carried_sources = Hashtbl.create 16;
      returned_temporaries = list_returned_temporaries body;
      loop_body_starts = Hashtbl.create 4;
      unassigned_locals = [];
      position = { block = 0; index = 0 };
      written = [];
    }
  in
  let shape =
    Array.map (fun (basic : Mir.Graph.basic_block) -> List.length basic.statements + 1) body.blocks
  in
  let steps = Array.map (fun count -> Array.make count []) shape in
  let write position body =
    builder.position <- position;
    body ();
    steps.(position.block).(position.index) <- List.rev builder.written;
    builder.written <- []
  in
  Array.iteri
    (fun block (basic : Mir.Graph.basic_block) ->
      List.iteri
        (fun index statement' ->
          write { block; index } (fun () -> emit_statement builder statement'))
        basic.statements;
      write
        { block; index = List.length basic.statements }
        (fun () -> emit_terminator builder ~returns_to_caller ~has_views_clause basic))
    body.blocks;
  let is_terminator { block; index } = index = List.length body.blocks.(block).statements in
  let list_positions ?(find_start = fun _ -> None) blocks =
    List.concat_map
      (fun block ->
        let first = Option.value ~default:0 (find_start block) in
        List.init (max 0 (shape.(block) - first)) (fun offset -> { block; index = first + offset }))
      (List.sort_uniq compare blocks)
  in
  let fork_join_blocks =
    Array.to_list body.blocks
    |> List.filter_map (fun (basic : Mir.Graph.basic_block) ->
        match basic.terminator with
        | Fork { branches; _ } ->
            Some
              {
                branches =
                  List.map
                    (fun (branch : Mir.Graph.branch) -> list_positions branch.blocks)
                    branches;
              }
        | _ -> None)
  in
  let fork_join_loops =
    Array.to_list (Array.mapi (fun block basic -> (block, basic)) body.blocks)
    |> List.filter_map (fun (loop_block, (basic : Mir.Graph.basic_block)) ->
        match basic.terminator with
        | For { body = inside; blocks; loop = { schedule = Concurrent; _ }; _ } ->
            Some
              {
                body =
                  List.filter
                    (fun position ->
                      (not (is_terminator position))
                      || Mir.Graph.find_iteration_loop body.blocks.(position.block).terminator
                         <> Some loop_block)
                    (list_positions
                       ~find_start:(fun block ->
                         if block = inside then Hashtbl.find_opt builder.loop_body_starts inside
                         else None)
                       blocks);
                pattern_locals =
                  List.concat_map
                    (fun (statement : Mir.Graph.statement) ->
                      match statement.kind with
                      | Basic (Live locals) -> List.filter_map (find_core_local builder) locals
                      | Basic _ | Provide_start _ | Provide_end -> [])
                    body.blocks.(inside).statements;
                temporaries =
                  List.concat_map
                    (fun block ->
                      List.concat_map
                        (fun statement ->
                          List.filter_map
                            (fun (path : Moves.path) ->
                              if (lookup_local_info builder path.local).kind = Temporary then
                                Some path.local
                              else None)
                            (Moves.list_given_by statement))
                        body.blocks.(block).statements)
                    blocks;
              }
        | _ -> None)
  in
  { body; steps; fork_join_blocks; fork_join_loops }
