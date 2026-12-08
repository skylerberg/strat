let ( let* ) = Option.bind

type exit =
  | Returns of State.function_exit
  | Breaks of State.symbolic_state
  | Continues of State.symbolic_state
  | Leaves_iteration of { loop : Mir.node; symbolic_state : State.symbolic_state }
  | Leaves_branch of { task : Mir.task; exit : Forks.exit }

type run = {
  infos : Mir.local_info array;
  changed_in_place : (Mir.local, unit) Hashtbl.t;
  lambdas : Prover_tree.body array;
  mutable newest_exits : exit list;
}

let leave run exit = run.newest_exits <- exit :: run.newest_exits

let collect_exits run read =
  let enclosing = run.newest_exits in
  run.newest_exits <- [];
  let exits = ref [] in
  let reached =
    Fun.protect
      ~finally:(fun () ->
        exits := List.rev run.newest_exits;
        run.newest_exits <- enclosing)
      read
  in
  (reached, !exits)

let map_exit update = function
  | Returns exit_ -> Returns { exit_ with symbolic_state = update exit_.symbolic_state }
  | Breaks symbolic_state -> Breaks (update symbolic_state)
  | Continues symbolic_state -> Continues (update symbolic_state)
  | Leaves_iteration { loop; symbolic_state } ->
      Leaves_iteration { loop; symbolic_state = update symbolic_state }
  | Leaves_branch { task; exit } ->
      Leaves_branch { task; exit = { exit with exited = update exit.exited } }

let read_iteration run ~loop ~havoc_other_iterations read =
  let ended, exits = collect_exits run read in
  let ends, breaks =
    List.fold_left
      (fun (ends, breaks) exit ->
        match exit with
        | Continues symbolic_state -> (symbolic_state :: ends, breaks)
        | Breaks symbolic_state -> (ends, havoc_other_iterations symbolic_state :: breaks)
        | Leaves_iteration { loop = left; symbolic_state } when left = loop ->
            (ends, havoc_other_iterations symbolic_state :: breaks)
        | Returns _ | Leaves_iteration _ | Leaves_branch _ ->
            leave run exit;
            (ends, breaks))
      ([], []) exits
  in
  (List.rev ends @ Option.to_list ended, List.rev breaks)

let resolve_callee (symbolic_state : State.symbolic_state) (callee : Mir.callee) =
  Callee.resolve symbolic_state callee.target ~uses:callee.uses

let rec compute_place_type (symbolic_state : State.symbolic_state) run (place : Mir.place) =
  match place.Mir.projections with
  | [] -> (
      match place.Mir.root with
      | Local local -> Encoding.substitute_type symbolic_state run.infos.(local).type_
      | Constant { path; substitution } ->
          Encoding.substitute_type symbolic_state
            (Types.substitute substitution
               (Interface.Definition.read_constant_type symbolic_state.environment.lookups.interface
                  path))
      | Literal { type_; _ } -> Encoding.substitute_type symbolic_state type_)
  | _ -> (
      let base =
        { place with Mir.projections = List.rev (List.tl (List.rev place.Mir.projections)) }
      in
      let base_type = compute_place_type symbolic_state run base in
      let find_field_type variant field =
        match
          Option.bind
            (Option.bind
               (Encoding.find_representation symbolic_state.environment base_type)
               (List.assoc_opt variant))
            (List.assoc_opt field)
        with
        | Some field_type -> Encoding.substitute_type symbolic_state field_type
        | None -> Facts.raise_bug "`%s` has no field `%s`" (Types.show base_type) field
      in
      match List.nth place.Mir.projections (List.length place.Mir.projections - 1) with
      | Field field -> find_field_type None field
      | Tuple_element index -> find_field_type None (string_of_int index)
      | Variant_field { variant; field } -> find_field_type (Some variant) field
      | Deref -> Types.strip_mut base_type
      | Element _ -> Intrinsics.find_sequence_element symbolic_state base_type
      | Range _ -> (
          match Types.strip_view base_type with
          | Types.Named { path; _ } as sequence when Path.equal path Encoding.sequence_path ->
              sequence
          | _ when Types.is_well_known String base_type -> base_type
          | _ ->
              Types.make_named (Well_known.make_path List)
                [ Intrinsics.find_sequence_element symbolic_state base_type ]))

let rec resolve_aliases (symbolic_state : State.symbolic_state) run (place : Mir.place) :
    (Logic.term * Mir.place) list =
  match place.Mir.root with
  | Local local -> (
      match Locals.find_opt (Locals.make_key run.infos local) symbolic_state.aliases with
      | Some bound ->
          List.concat_map
            (fun (bound_on, bound_place) ->
              List.map
                (fun (condition, (resolved : Mir.place)) ->
                  ( Logic.( &&& ) bound_on condition,
                    {
                      resolved with
                      Mir.projections = resolved.Mir.projections @ place.Mir.projections;
                    } ))
                (resolve_aliases symbolic_state run bound_place))
            bound
      | None -> [ (Logic.Boolean true, place) ])
  | Constant _ | Literal _ -> [ (Logic.Boolean true, place) ]

let expand_place symbolic_state run (place : Mir.place) =
  match resolve_aliases symbolic_state run place with
  | [ (_, place) ] -> place
  | _ -> Facts.raise_unsupported Whole_definition Alternatives_binding_mut

let describe_local : Mir.local_kind -> string = function
  | Source { local; _ } -> (
      match Mir.find_local_name local with
      | Some name -> Printf.sprintf "`%s`" name
      | None -> "a local that the compiler introduces")
  | Temporary -> "a temporary"
  | Alias -> "an alias temporary"

let read_root (symbolic_state : State.symbolic_state) run (root : Mir.root) =
  match root with
  | Constant { path; substitution } -> Values.evaluate_constant symbolic_state path substitution
  | Literal { value; type_ } ->
      Values.make_literal_value symbolic_state (Encoding.substitute_type symbolic_state type_) value
  | Local local -> (
      let key = Locals.make_key run.infos local in
      match Locals.find_opt key symbolic_state.locals with
      | Some term ->
          Callbacks.check_read symbolic_state term;
          term
      | None ->
          Facts.raise_bug "`%s` reads %s before the prover binds it"
            (Names.show_key symbolic_state.source.key)
            (describe_local run.infos.(local).kind))

let rec read_resolved (symbolic_state : State.symbolic_state) run (place : Mir.place) =
  let _, term =
    List.fold_left
      (fun (prefix, term) (projection : Mir.projection) ->
        let base = { place with Mir.projections = prefix } in
        let base_type = compute_place_type symbolic_state run base in
        let projected = { place with Mir.projections = prefix @ [ projection ] } in
        let project_field variant field =
          Values.project_field symbolic_state base_type variant field
            (compute_place_type symbolic_state run projected)
            term
        in
        ( prefix @ [ projection ],
          match projection with
          | Field field -> project_field None field
          | Tuple_element index -> project_field None (string_of_int index)
          | Variant_field { variant; field } -> project_field (Some variant) field
          | Deref -> project_field None "current"
          | Element { node; index; origin; _ } ->
              Intrinsics.read_sequence_element symbolic_state base_type term
                (read_index symbolic_state run index)
                ~node ~origin
          | Range { node; start; stop; origin; _ } ->
              let _, viewed, _, _ =
                Intrinsics.apply_range symbolic_state ~node
                  { origin; type_ = compute_place_type symbolic_state run projected }
                  ~base_type ~collection:term
                  ~low:(read_index symbolic_state run start)
                  ~high:(Option.map (read_index symbolic_state run) stop)
              in
              viewed ))
      ([], read_root symbolic_state run place.Mir.root)
      place.Mir.projections
  in
  term

and read_index (symbolic_state : State.symbolic_state) run (index : Mir.operand) =
  match index with
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> (
      match (read_resolved symbolic_state run place, symbolic_state.bound) with
      | ((Logic.Symbol _ | Logic.Integer _) as term), _ | term, _ :: _ -> term
      | computed, [] ->
          let named = Facts.declare_fresh symbolic_state "index" Logic.Int in
          Facts.assume symbolic_state (Logic.equal named computed);
          named)
  | Immediate { value = Integer number; _ } -> Logic.Integer number
  | Immediate { value = Unit | Float _ | Boolean _; _ } ->
      Facts.raise_bug "an index that is not an integer"

let read_place (symbolic_state : State.symbolic_state) run (place : Mir.place) =
  match resolve_aliases symbolic_state run place with
  | [ (_, place) ] -> read_resolved symbolic_state run place
  | alternatives -> (
      match List.rev alternatives with
      | (first_condition, first) :: later ->
          List.fold_left
            (fun otherwise (condition, place) ->
              Logic.ite condition
                (read_resolved (State.restrict symbolic_state condition) run place)
                otherwise)
            (read_resolved (State.restrict symbolic_state first_condition) run first)
            later
      | [] -> Facts.raise_bug "a place that is no place")

let find_written_local (place : Mir.place) =
  match place.Mir.root with
  | Local local -> local
  | Constant _ | Literal _ -> Facts.raise_bug "a write to a place rooted at a constant or a literal"

let write_resolved (symbolic_state : State.symbolic_state) run (place : Mir.place) ~check_element
    new_value =
  let rec rebuild prefix whole = function
    | [] -> new_value
    | (projection : Mir.projection) :: rest -> (
        let base_type =
          compute_place_type symbolic_state run { place with Mir.projections = prefix }
        in
        let projected = { place with Mir.projections = prefix @ [ projection ] } in
        let part_type = compute_place_type symbolic_state run projected in
        let rebuilt part = rebuild (prefix @ [ projection ]) part rest in
        let replace_part variant field =
          let part = Values.project_field symbolic_state base_type variant field part_type whole in
          Encoding.replace_field symbolic_state.environment base_type variant field whole
            (rebuilt part)
        in
        match projection with
        | Field field -> replace_part None field
        | Tuple_element index -> replace_part None (string_of_int index)
        | Variant_field { variant; field } -> replace_part (Some variant) field
        | Deref -> replace_part None "current"
        | Element { node; index; origin; _ } ->
            let index = read_index symbolic_state run index in
            let replaced =
              Intrinsics.read_sequence_element symbolic_state base_type whole index ~node ~origin
            in
            let element = rebuilt replaced in
            if rest <> [] then check_element symbolic_state ~origin part_type element;
            Intrinsics.write_sequence_element symbolic_state base_type whole index element
        | Range { node; start; stop; origin; _ } ->
            let _, viewed, start, stop =
              Intrinsics.apply_range symbolic_state ~node { origin; type_ = part_type } ~base_type
                ~collection:whole
                ~low:(read_index symbolic_state run start)
                ~high:(Option.map (read_index symbolic_state run) stop)
            in
            Intrinsics.write_sequence_range symbolic_state base_type whole ~start ~stop
              ~range_type:part_type (rebuilt viewed))
  in
  let local = find_written_local place in
  if place.Mir.projections <> [] then Hashtbl.replace run.changed_in_place local ();
  let whole =
    if place.Mir.projections = [] then new_value
    else rebuild [] (read_root symbolic_state run place.Mir.root) place.Mir.projections
  in
  let key = Locals.make_key run.infos local in
  let symbolic_state =
    if place.Mir.projections = [] then State.clear_mut_moved symbolic_state key else symbolic_state
  in
  State.bind symbolic_state key
    (Encoding.substitute_type symbolic_state run.infos.(local).type_)
    whole

let write_alternatives (symbolic_state : State.symbolic_state) run alternatives ~check_element
    new_value =
  let write_resolved symbolic_state place =
    write_resolved symbolic_state run place ~check_element new_value
  in
  match alternatives with
  | [ (_, place) ] -> write_resolved symbolic_state place
  | alternatives ->
      List.fold_left
        (fun symbolic_state (condition, (place : Mir.place)) ->
          let written = write_resolved (State.restrict symbolic_state condition) place in
          let local = find_written_local place in
          let key = Locals.make_key run.infos local in
          match (Locals.find_opt key written.locals, Locals.find_opt key symbolic_state.locals) with
          | Some after, Some before ->
              State.bind symbolic_state key
                (Encoding.substitute_type symbolic_state run.infos.(local).type_)
                (Logic.ite condition after before)
          | _ -> symbolic_state)
        symbolic_state alternatives

let write_through (symbolic_state : State.symbolic_state) run (place : Mir.place) ~check_element
    new_value =
  let alternatives = resolve_aliases symbolic_state run place in
  Potentials.spend_enclosing_change ~before:symbolic_state
    ~after:(write_alternatives symbolic_state run alternatives ~check_element new_value)
    alternatives
    ~place_type:(fun at place -> compute_place_type at run place)
    ~read:(fun at place -> read_resolved at run place)

let check_changed_element (symbolic_state : State.symbolic_state) ~origin element_type element =
  Validity.check_valid symbolic_state
    (Facts.locate symbolic_state origin)
    element_type element ~moment:Element_changed

let write_place (symbolic_state : State.symbolic_state) run place new_value =
  write_through symbolic_state run place ~check_element:check_changed_element new_value

let write_place_until_its_write_ends (symbolic_state : State.symbolic_state) run place new_value =
  let changed_elements = ref [] in
  let written =
    write_through symbolic_state run place new_value
      ~check_element:(fun element_state ~origin element_type element ->
        changed_elements :=
          (element_state.condition, origin, element_type, element) :: !changed_elements)
  in
  ( written,
    fun (after : State.symbolic_state) ->
      List.iter
        (fun (element_condition, origin, element_type, element) ->
          check_changed_element
            (State.restrict after element_condition)
            ~origin element_type element)
        (List.rev !changed_elements) )

let describe_root (symbolic_state : State.symbolic_state) (info : Mir.local_info) :
    Catalog.Prover.value =
  match info.kind with
  | Source { local = Self; _ } -> Self_value
  | Source { local = Declared { name; _ } | Trait_parameter { name; _ }; _ } -> Named name
  | Source { local = Synthetic _; _ } -> Quoted (Facts.quote symbolic_state.source info.origin)
  | Temporary | Alias -> Temporary

let find_ghost_type (symbolic_state : State.symbolic_state) ghost =
  match Locals.find_opt (Ghost ghost) symbolic_state.types with
  | Some type_ -> type_
  | None ->
      Facts.raise_bug "`%s` names ghost %d, which its tree does not declare"
        (Names.show_key symbolic_state.source.key)
        ghost

let read_ghost (symbolic_state : State.symbolic_state) ghost =
  match Locals.find_opt (Ghost ghost) symbolic_state.locals with
  | Some term -> term
  | None ->
      Facts.raise_bug "`%s` reads ghost %d, which its tree does not declare"
        (Names.show_key symbolic_state.source.key)
        ghost

let bind_ghost (symbolic_state : State.symbolic_state) ghost term =
  State.bind symbolic_state (Ghost ghost) (find_ghost_type symbolic_state ghost) term

let rec list_encoded_fields : Mir.projection list -> string list = function
  | Field field :: projections -> field :: list_encoded_fields projections
  | Deref :: projections -> "current" :: list_encoded_fields projections
  | (Tuple_element _ | Variant_field _ | Element _ | Range _) :: _ | [] -> []

let compute_changes ?(also = []) (environment : State.environment) run
    (symbolic_state : State.symbolic_state) (blocks : Prover_tree.block list) =
  let list_parts (place : Mir.place) =
    List.filter_map
      (fun (_, (place : Mir.place)) ->
        match place.Mir.root with
        | Local local ->
            let root = Locals.make_key run.infos local in
            if Locals.mem root symbolic_state.locals then
              Some
                {
                  State.root;
                  root_description = describe_root symbolic_state run.infos.(local);
                  fields = list_encoded_fields place.Mir.projections;
                }
            else None
        | Constant _ | Literal _ -> None)
      (resolve_aliases symbolic_state run place)
  in
  let parts =
    List.sort_uniq compare
      (List.concat_map
         (fun (changed : Mir.changed) -> list_parts changed.place)
         (Prover_tree.list_changed_places
            ~list_modified:
              (Call_edges.list_callee_modified_parts
                 ~read_signature:(Contracts.read_signature environment)
                 environment.lookups.interface symbolic_state.substitution)
            blocks)
      @ List.concat_map list_parts also
      @ List.map
          (fun ghost : State.changed_part ->
            { root = Ghost ghost; root_description = Compiler_local; fields = [] })
          (Prover_tree.list_assigned_ghosts blocks))
  in
  List.filter
    (fun (part : State.changed_part) ->
      not
        (List.exists
           (fun (other : State.changed_part) ->
             other <> part && other.root = part.root
             && Types.is_field_path_prefix other.fields part.fields)
           parts))
    parts

let read_operand (symbolic_state : State.symbolic_state) run (operand : Mir.operand) =
  match operand with
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } ->
      read_place symbolic_state run place
  | Immediate { value; type_ } -> (
      let ty = Encoding.substitute_type symbolic_state type_ in
      match value with
      | Unit -> Logic.Apply (Logic.Symbol.Unit, [])
      | Integer number -> Logic.Integer number
      | Float number -> (
          match Encoding.find_float_format ty with
          | Some format -> Logic.make_float_literal format number
          | None -> Facts.raise_bug "a float literal of `%s`" (Types.show ty))
      | Boolean truth -> Logic.Boolean truth)

let compute_operand_type (symbolic_state : State.symbolic_state) operand =
  Encoding.substitute_type symbolic_state (Mir.extract_operand_type operand)

let holds_mut (symbolic_state : State.symbolic_state) ty =
  Interface.Impls.holds_mut symbolic_state.environment.lookups.interface
    ~list_bounds:symbolic_state.environment.bounds ty

let extract_mut_move_path (projections : Mir.projection list) =
  let rec collect steps = function
    | [] -> Some (List.rev steps)
    | Mir.Field field :: rest -> collect (field :: steps) rest
    | Mir.Tuple_element index :: rest -> collect (string_of_int index :: steps) rest
    | Mir.Variant_field { variant; field } :: rest -> collect (field :: variant :: steps) rest
    | (Mir.Deref | Mir.Element _ | Mir.Range _) :: _ -> None
  in
  collect [] projections

let read_value_operand (symbolic_state : State.symbolic_state) run (operand : Mir.operand) =
  match operand with
  | Borrow { place; mode = Mut; type_; origin } ->
      let ty = Encoding.substitute_type symbolic_state type_ in
      if Types.is_mut ty then begin
        let inner = Types.strip_mut ty in
        let current = read_place symbolic_state run place in
        if symbolic_state.makes_obligations then
          Validity.check_valid symbolic_state
            (Facts.locate symbolic_state origin)
            inner current ~moment:Part_borrowed;
        let final_value = Encoding.arrive symbolic_state "prophecy" inner in
        Validity.assume_valid symbolic_state inner final_value;
        let symbolic_state = write_place symbolic_state run place final_value in
        ( symbolic_state,
          Logic.Apply (Encoding.make_constructor_symbol ty None, [ current; final_value ]) )
      end
      else (symbolic_state, read_place symbolic_state run place)
  | Use { place; type_; _ } | Take { place; type_; _ } ->
      let ty = Encoding.substitute_type symbolic_state type_ in
      let term = read_place symbolic_state run place in
      let symbolic_state =
        if holds_mut symbolic_state ty then
          match (place.root, extract_mut_move_path place.projections) with
          | Local local, Some path ->
              State.mark_mut_moved symbolic_state (Locals.make_key run.infos local) path
          | _ -> symbolic_state
        else symbolic_state
      in
      (symbolic_state, term)
  | Borrow { mode = Read | Own; _ } | Immediate _ ->
      (symbolic_state, read_operand symbolic_state run operand)

let read_value_operands (symbolic_state : State.symbolic_state) run operands =
  let symbolic_state, terms =
    List.fold_left
      (fun (symbolic_state, terms) operand ->
        let symbolic_state, term = read_value_operand symbolic_state run operand in
        (symbolic_state, term :: terms))
      (symbolic_state, []) operands
  in
  (symbolic_state, List.rev terms)

let rec is_prefix_path prefix path =
  match (prefix, path) with
  | [], _ -> true
  | first :: prefix, second :: path -> first = second && is_prefix_path prefix path
  | _ :: _, [] -> false

let resolve_dead_borrows (symbolic_state : State.symbolic_state) run (local : Mir.local) =
  let info = run.infos.(local) in
  let ty = Encoding.substitute_type symbolic_state info.type_ in
  if holds_mut symbolic_state ty then
    let key = Locals.make_key run.infos local in
    match Locals.find_opt key symbolic_state.locals with
    | None -> ()
    | Some term ->
        let moved = Option.value ~default:[] (Locals.find_opt key symbolic_state.moved_mut_paths) in
        let rec visit (state : State.symbolic_state) ty term path =
          let moved_conditions =
            List.filter_map
              (fun (cond, moved_path) -> if is_prefix_path moved_path path then Some cond else None)
              moved
          in
          let state =
            match moved_conditions with
            | [] -> state
            | conditions -> State.restrict state (Logic.not_ (Logic.disjunction conditions))
          in
          if not (State.is_unreachable state) then
            if Types.is_mut ty then begin
              let inner = Types.strip_mut ty in
              let current = Encoding.select_field state.environment ty None "current" term in
              let final_value = Encoding.select_field state.environment ty None "final" term in
              if state.makes_obligations then
                Validity.check_valid state (Facts.locate state info.origin) inner current
                  ~moment:When_borrow_ends;
              Facts.assume state (Logic.equal final_value current)
            end
            else if holds_mut state ty then
              match Encoding.find_constructors state.environment ty with
              | Some constructors ->
                  List.iter
                    (fun (variant, fields) ->
                      if List.exists (fun (_, field_type) -> holds_mut state field_type) fields then
                        let variant_state =
                          match variant with
                          | None -> state
                          | Some name ->
                              State.restrict state
                                (Encoding.test_variant state.environment state.query ty name term)
                        in
                        if not (State.is_unreachable variant_state) then
                          List.iter
                            (fun (field, field_type) ->
                              if holds_mut variant_state field_type then
                                let field_term =
                                  Encoding.select_field variant_state.environment ty variant field
                                    term
                                in
                                let step =
                                  match variant with
                                  | None -> [ field ]
                                  | Some name -> [ name; field ]
                                in
                                visit variant_state field_type field_term (path @ step))
                            fields)
                    constructors
              | None -> ()
        in
        visit symbolic_state ty term []

let find_operand_origin : Mir.operand -> Source.origin option = function
  | Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ } -> Some origin
  | Immediate _ -> None

let make_passed_place run place =
  {
    State.read =
      (fun symbolic_state -> read_place (State.without_obligations symbolic_state) run place);
    write = (fun symbolic_state -> write_place_until_its_write_ends symbolic_state run place);
  }

let find_argument_place run (mode : Language.Mode.t) (value : Mir.operand) =
  match (mode, value) with
  | Mut, Borrow { place; _ } -> Some (make_passed_place run place)
  | Mut, (Use _ | Take _ | Immediate _) | (Read | Own), _ -> None

let evaluate_call_values (symbolic_state : State.symbolic_state) run ~at (callee : Callee.t)
    (arguments : Mir.argument list) =
  Lambdas.make_passed_values symbolic_state ~at callee
    (List.mapi
       (fun position ({ mode; value; function_; is_borrowed_capture } : Mir.argument) ->
         match function_ with
         | Some (Lambda_expression { body; origin; type_ }) ->
             State.Lambda_argument
               {
                 position;
                 mode;
                 site = { origin; type_ };
                 lambda = { code = run.lambdas.(body); lambdas = run.lambdas };
               }
         | Some (Function_reference _) | None ->
             Value_argument
               {
                 position;
                 mode;
                 origin = find_operand_origin value;
                 passed_place = find_argument_place run mode value;
                 type_ = compute_operand_type symbolic_state value;
                 term =
                   State.reading_callback symbolic_state (fun reading ->
                       read_operand reading run value);
                 is_borrowed_capture;
               })
       arguments)

let read_call (symbolic_state : State.symbolic_state) run (call : Mir.call) ~result_type =
  match (call.callee.target, call.arguments) with
  | ( Trait_method { trait; name; _ },
      [
        { value = tested; _ };
        {
          value =
            Borrow { place = { root = Literal { value = Text text; _ }; projections = [] }; _ };
          _;
        };
      ] )
    when Well_known.is_method Equal_equal (Method { owner = trait.trait; name }) ->
      let ty = compute_operand_type symbolic_state tested in
      Some
        ( symbolic_state,
          Values.make_text_match symbolic_state.environment symbolic_state.query
            (Facts.locate symbolic_state call.origin)
            ty
            (read_operand symbolic_state run tested)
            text )
  | _ ->
      let through =
        match call.callee.target with
        | Indirect callee ->
            Some
              ( compute_operand_type symbolic_state callee,
                State.reading_callback symbolic_state (fun reading ->
                    read_operand reading run callee) )
        | _ -> None
      in
      let callee = resolve_callee symbolic_state call.callee in
      let values = evaluate_call_values symbolic_state run ~at:call.origin callee call.arguments in
      Calls.apply_call symbolic_state
        { origin = call.origin; type_ = result_type }
        callee ~through values

let compute_target_type (symbolic_state : State.symbolic_state) run (target : Mir.place) =
  match target with
  | { root = Local local; projections = [] } -> run.infos.(local).type_
  | _ -> compute_place_type symbolic_state run target

let bind_parts (symbolic_state : State.symbolic_state) run =
  Locals.fold
    (fun key parts (symbolic_state : State.symbolic_state) ->
      match (key, Locals.find_opt key symbolic_state.types, List.rev parts) with
      | Locals.Mir_local _, _, _ -> symbolic_state
      | _, Some ty, (first_condition, first) :: later ->
          let read condition =
            read_place (State.without_obligations (State.restrict symbolic_state condition)) run
          in
          State.bind symbolic_state key ty
            (List.fold_left
               (fun otherwise (condition, part) ->
                 Logic.ite condition (read condition part) otherwise)
               (read first_condition first) later)
      | _ -> symbolic_state)
    symbolic_state.aliases symbolic_state

let refresh_place (symbolic_state : State.symbolic_state) ty (place : State.passed_place) =
  let fresh_value = Encoding.arrive symbolic_state "changed" ty in
  let symbolic_state, end_write = place.write symbolic_state fresh_value in
  end_write symbolic_state;
  Validity.assume_valid symbolic_state ty fresh_value;
  symbolic_state

let record_todo (symbolic_state : State.symbolic_state) origin =
  Query.add_hole symbolic_state.query (symbolic_state.source.key, Obligation.Node origin);
  if symbolic_state.is_ghost then Values.note_unfinished symbolic_state

let oblige_unreachable symbolic_state location =
  Obligations.reject symbolic_state location Unreachable_reached

let rec read_rvalue (symbolic_state : State.symbolic_state) run (value : Mir.rvalue)
    ~(site : Invocation.site) =
  let location = Facts.locate symbolic_state site.origin in
  let ty = Encoding.substitute_type symbolic_state site.type_ in
  let translate_operand = read_operand symbolic_state run in
  match value with
  | Operand value -> read_value_operand symbolic_state run value
  | Compare { comparison = compared; left; right } ->
      ( symbolic_state,
        Operations.compare_terms
          (compute_operand_type symbolic_state left)
          compared (translate_operand left) (translate_operand right) )
  | Not inner -> (symbolic_state, Logic.not_ (translate_operand inner))
  | Is_variant { place; variant } ->
      let ty = compute_place_type symbolic_state run place in
      ( symbolic_state,
        Encoding.test_variant symbolic_state.environment symbolic_state.query ty variant
          (read_place symbolic_state run place) )
  | Copy copied_operand ->
      let declared =
        Encoding.substitute_declared_type symbolic_state (Mir.extract_operand_type copied_operand)
      in
      let term = translate_operand copied_operand in
      let literal =
        match copied_operand with
        | Borrow { place = { root = Literal { value; _ }; projections = [] }; _ } -> Some value
        | _ -> None
      in
      (Amounts.spend_copy ?literal symbolic_state ~declared term, term)
  | Convert { conversion = Widen; value; converts_function_expression } ->
      Operations.check_widened location ~is_written:converts_function_expression
        (compute_operand_type symbolic_state value)
        ty;
      (symbolic_state, translate_operand value)
  | Value_parameter parameter ->
      (symbolic_state, Models.make_value_term symbolic_state (Value_parameter parameter))
  | Convert { conversion = To_integer | To_view; value; _ } ->
      (symbolic_state, translate_operand value)
  | Convert { conversion = From_integer; value; _ } ->
      (symbolic_state, Operations.convert_from_integer symbolic_state site (translate_operand value))
  | Function_value { path; instantiation; is_argument } ->
      ( symbolic_state,
        Callbacks.read_named_function symbolic_state site path instantiation ~is_argument )
  | Operation { operation; operands; type_arguments } ->
      let types =
        List.filter_map
          (function
            | Types.Type ty -> Some (Encoding.substitute_type symbolic_state ty) | _ -> None)
          type_arguments
      in
      let types = match types with [] -> [ ty ] | types -> types in
      let terms = List.map translate_operand operands in
      ( symbolic_state,
        Operations.translate_primitive_operation symbolic_state ~site operation types terms
          ~arguments:(List.map find_operand_origin operands) ~fallback:(fun () ->
            Encoding.arrive symbolic_state "result" ty) )
  | Construct { variant; fields; type_ } ->
      let symbolic_state, field_terms =
        read_value_operands symbolic_state run (List.map snd fields)
      in
      Values.apply_construct symbolic_state { site with type_ } variant
        (List.map2 (fun (name, _) term -> (name, term)) fields field_terms)
  | Tuple elements ->
      let symbolic_state, element_terms = read_value_operands symbolic_state run elements in
      Values.apply_construct symbolic_state site None
        (List.mapi (fun index term -> (string_of_int index, term)) element_terms)
  | Array elements ->
      Values.apply_list_literal symbolic_state site (List.map translate_operand elements)
  | Lambda { body; _ } ->
      Lambdas.translate_lambda symbolic_state ~site
        { code = run.lambdas.(body); lambdas = run.lambdas }
        ~stated:None

and read_specification_value (symbolic_state : State.symbolic_state) run
    (value : Prover_tree.specification) ~(site : Invocation.site) =
  let location = Facts.locate symbolic_state site.origin in
  let ty = Encoding.substitute_type symbolic_state site.type_ in
  let translate_operand = read_operand symbolic_state run in
  match value with
  | Result -> (
      match symbolic_state.result with
      | Some result -> (symbolic_state, result)
      | None ->
          Facts.raise_bug "`%s` reads `result` outside an `ensures`"
            (Names.show_key symbolic_state.source.key))
  | Entry local -> (
      match Locals.find_opt (Locals.make_key run.infos local) symbolic_state.old_locals with
      | Some term -> (symbolic_state, term)
      | None ->
          Facts.raise_bug "`%s` reads the entry value of %s, which the prover did not bind"
            (Names.show_key symbolic_state.source.key)
            (describe_local run.infos.(local).kind))
  | Visited -> (
      match symbolic_state.visited with
      | Some visited -> (symbolic_state, visited)
      | None ->
          Facts.raise_bug "`%s` reads `visited` outside a loop's clause"
            (Names.show_key symbolic_state.source.key))
  | Final operand ->
      let ty = compute_operand_type symbolic_state operand in
      ( symbolic_state,
        Encoding.select_field symbolic_state.environment ty None "final" (translate_operand operand)
      )
  | Identical (first, second) ->
      let first_value = translate_operand first and second_value = translate_operand second in
      Values.assume_extensional symbolic_state
        (compute_operand_type symbolic_state first)
        first_value second_value;
      (symbolic_state, Logic.equal first_value second_value)
  | Applied { function_; arguments; unconverted } ->
      let values =
        State.reading_callback symbolic_state (fun reading ->
            List.map (read_operand reading run) arguments)
      in
      Values.apply_specification_function symbolic_state ~location function_ values
        ~unconverted:(List.map (Encoding.substitute_type symbolic_state) unconverted)
        ~types:(List.map (compute_operand_type symbolic_state) arguments)
  | Method_cost { metric; method_ } ->
      ( symbolic_state,
        Amounts.compute_method_cost symbolic_state metric
          (Callee.resolve symbolic_state method_ ~uses:Types.no_capabilities) )
  | Map entries ->
      Values.apply_map_literal symbolic_state ~ty ~location
        (List.map
           (fun (key, entry) ->
             (find_operand_origin key, translate_operand key, translate_operand entry))
           entries)
  | Quantified { quantifier; range; parameter; matches; body } ->
      let range =
        match range with
        | Over_type ty -> Models.Range_of_type (Encoding.substitute_type symbolic_state ty)
        | Over_range { start; stop; inclusive } ->
            Range_of_integers
              {
                low = translate_operand start;
                high = translate_operand stop;
                inclusive;
                type_ = compute_operand_type symbolic_state start;
              }
      in
      translate_quantifier_value symbolic_state run quantifier range ~parameter ~matches ~body
  | Ghost_call { function_; arguments } ->
      if function_ >= Array.length symbolic_state.ghost_functions then
        Facts.raise_bug "`%s` calls ghost function %d, which its tree does not define"
          (Names.show_key symbolic_state.source.key)
          function_;
      ( symbolic_state,
        Logic.Apply
          (symbolic_state.ghost_functions.(function_), List.map translate_operand arguments) )
  | Ghost ghost -> (symbolic_state, read_ghost symbolic_state ghost)

and translate_quantifier_value (symbolic_state : State.symbolic_state) run quantifier range
    ~parameter ~(matches : Prover_tree.block) ~(body : Prover_tree.block) =
  Models.quantify_over symbolic_state quantifier range
    ~bind:(fun inner value ty -> State.bind inner (Locals.make_key run.infos parameter) ty value)
    ~read:(fun body_state _ ->
      let after_matches, matched = read_value body_state run matches in
      let after, holds = read_value (State.restrict after_matches matched) run body in
      ( State.copy_costs ~from:after body_state,
        match quantifier with
        | Forall -> Logic.( ==> ) matched holds
        | Exists -> Logic.( &&& ) matched holds ))

and read_statements (symbolic_state : State.symbolic_state) run
    (statements : Prover_tree.statement list) =
  List.fold_left
    (fun symbolic_state statement ->
      Option.bind symbolic_state (fun symbolic_state ->
          Option.map
            (fun symbolic_state -> bind_parts symbolic_state run)
            (read_statement symbolic_state run statement)))
    (Some symbolic_state) statements

and read_block (symbolic_state : State.symbolic_state) run (block : Prover_tree.block) =
  Option.map
    (fun after ->
      match block.value with
      | Some value -> read_value_operand after run value
      | None -> Facts.raise_bug "a block with no value, whose end control reaches")
    (read_statements symbolic_state run block.statements)

and read_value (symbolic_state : State.symbolic_state) run (block : Prover_tree.block) =
  match read_block symbolic_state run block with
  | Some read -> read
  | None -> Facts.raise_unsupported Whole_definition Nonreturning_specification_call

and read_choice (symbolic_state : State.symbolic_state) run (choice : Prover_tree.choice) =
  match choice with
  | Conditional { condition; then_; else_ } ->
      let* symbolic_state, test = read_block symbolic_state run condition in
      Kernel.branch symbolic_state test
        ~then_:(fun entered -> read_block entered run then_)
        ~else_:(fun entered -> read_block entered run else_)
        ~choose:Logic.ite
  | Cases cases ->
      let rec find_first_taken (current : State.symbolic_state) = function
        | [] -> None
        | (case : Prover_tree.case) :: later ->
            let bound, matches = read_value current run case.tests in
            let after_tests, is_taken =
              match case.guard with
              | Some guard ->
                  Option.value ~default:(bound, Logic.Boolean false)
                    (Kernel.branch bound matches
                       ~then_:(fun guarded -> Some (read_value guarded run guard))
                       ~else_:(fun unmatched -> Some (unmatched, Logic.Boolean false))
                       ~choose:(fun matched holds _ -> Logic.( &&& ) matched holds))
              | None -> (bound, matches)
            in
            if later = [] then
              let entered = State.restrict after_tests is_taken in
              if State.is_unreachable entered then None
              else
                Option.map
                  (fun (after, value) ->
                    (State.collapse_unchanged_condition ~outer:current ~entered after, value))
                  (read_block entered run case.value)
            else
              Kernel.branch after_tests is_taken
                ~then_:(fun entered -> read_block entered run case.value)
                ~else_:(fun not_taken -> find_first_taken not_taken later)
                ~choose:Logic.ite
      in
      find_first_taken symbolic_state cases
  | Connective { connective; left; right } ->
      let* symbolic_state, left = read_block symbolic_state run left in
      let reads_right = match connective with And | Implies -> left | Or -> Logic.not_ left in
      let combine right =
        match connective with
        | And -> Logic.( &&& ) left right
        | Or -> Logic.( ||| ) left right
        | Implies -> Logic.( ==> ) left right
      in
      Kernel.branch symbolic_state reads_right
        ~then_:(fun entered -> read_block entered run right)
        ~else_:(fun skipped -> Some (skipped, Logic.Boolean (connective <> And)))
        ~choose:(fun _ right _ -> combine right)

and read_providing run ~refresh read =
  let reached, exits = collect_exits run read in
  List.iter (fun exit -> leave run (map_exit refresh exit)) exits;
  reached

and read_statement (symbolic_state : State.symbolic_state) run (statement : Prover_tree.statement) =
  let location = Facts.locate symbolic_state statement.origin in
  Termination.reject_recursion_through_higher_order_argument symbolic_state location statement;
  match statement.kind with
  | Basic basic -> read_basic symbolic_state run statement basic
  | Assert_by_bit_vector { names; code; _ } ->
      read_bit_vector_assertion symbolic_state run statement names code
  | Provide { target; provided; body; _ } ->
      read_provide symbolic_state run statement.origin target provided body
  | Choose { target; choice } -> write_assignment run target (read_choice symbolic_state run choice)
  | Jump jump -> read_jump symbolic_state run statement jump
  | Fork { fork; branches } -> read_fork symbolic_state run statement.origin fork branches
  | Resume { winner; exits } -> read_resume symbolic_state run statement winner exits
  | While { loop; condition; body; failed; compared } ->
      read_while symbolic_state run statement loop condition body failed compared
  | For
      {
        loop = { quantified = Some { quantifier; decides }; _ };
        iteration;
        part;
        elements;
        bindings;
        body;
      } ->
      read_quantifier_loop symbolic_state run statement quantifier decides iteration part elements
        bindings body
  | For { loop; iteration; part; elements; bindings = loop_bindings; body } ->
      read_for symbolic_state run loop iteration part elements loop_bindings body

and read_bit_vector_assertion (symbolic_state : State.symbolic_state) run
    (statement : Prover_tree.statement) names code =
  let named =
    List.map
      (fun local ->
        match run.infos.(local) with
        | { kind = Source { local; _ }; type_; _ } -> (local, type_)
        | { kind = Temporary | Alias; _ } -> Facts.raise_bug "an assertion that names a temporary")
      names
  in
  let symbolic_state, term = read_value symbolic_state run code in
  Assertions.check_assertion symbolic_state ~origin:statement.origin
    ~bit_vector:(Some (named, fun isolated -> snd (read_value isolated run code)))
    term;
  Some symbolic_state

and read_provide (symbolic_state : State.symbolic_state) run origin target provided
    (body : Prover_tree.block) =
  let location = Facts.locate symbolic_state origin in
  List.iter
    (fun (implementation : Mir.provided) ->
      let origin = Option.value (find_operand_origin implementation.value) ~default:origin in
      let argument_location = Facts.locate symbolic_state origin in
      Validity.check_valid symbolic_state argument_location
        (Encoding.substitute_type symbolic_state implementation.type_)
        (read_operand symbolic_state run implementation.value)
        ~moment:(When_passed { at = location; callee = None }))
    provided;
  State.run_providing symbolic_state provided (fun ~pop inside_provide ->
      let refresh (inside : State.symbolic_state) =
        pop
          (List.fold_left
             (fun symbolic_state place ->
               let root = { (expand_place symbolic_state run place) with Mir.projections = [] } in
               refresh_place symbolic_state
                 (compute_place_type symbolic_state run root)
                 (make_passed_place run root))
             inside
             (Mir.list_mut_provided_places provided))
      in
      let read = read_providing run ~refresh (fun () -> read_block inside_provide run body) in
      write_assignment run target (Option.map (fun (after, term) -> (refresh after, term)) read))

and read_jump (symbolic_state : State.symbolic_state) run (statement : Prover_tree.statement)
    (jump : Prover_tree.jump) =
  let location = Facts.locate symbolic_state statement.origin in
  (match jump with
  | Return returned ->
      let symbolic_state, returned =
        match returned with
        | Some value ->
            let symbolic_state, term = read_value_operand symbolic_state run value in
            (symbolic_state, Some term)
        | None -> (symbolic_state, None)
      in
      leave run (Returns { symbolic_state; returned; return_origin = statement.origin })
  | Break -> leave run (Breaks symbolic_state)
  | Continue -> leave run (Continues symbolic_state)
  | Cancel { task; winner; number; returned } -> (
      let symbolic_state =
        State.bind symbolic_state
          (Locals.make_key run.infos winner)
          (Types.make_builtin UInt32)
          (Logic.Integer (Z.of_int number))
      in
      let symbolic_state =
        match returned with
        | Some (value, local) ->
            let symbolic_state, term = read_value_operand symbolic_state run value in
            State.bind symbolic_state (Locals.make_key run.infos local)
              (compute_operand_type symbolic_state value)
              term
        | None -> symbolic_state
      in
      match task with
      | Branch _ ->
          let exit_locals =
            Locals.make_key run.infos winner
            :: Option.to_list
                 (Option.map (fun (_, local) -> Locals.make_key run.infos local) returned)
          in
          leave run (Leaves_branch { task; exit = { exited = symbolic_state; exit_locals } })
      | Iteration { loop } -> leave run (Leaves_iteration { loop; symbolic_state }))
  | Unreachable -> ()
  | Written_unreachable -> oblige_unreachable symbolic_state location
  | Todo -> record_todo symbolic_state statement.origin);
  None

and read_fork (symbolic_state : State.symbolic_state) run origin fork
    (branches : Prover_tree.block list) =
  let list_branch_changes (branch : Prover_tree.block) at =
    compute_changes symbolic_state.environment run at [ branch ]
  in
  let read_branch index (branch : Prover_tree.block) ~passes_other_exits_on start =
    let ended, exits = collect_exits run (fun () -> read_statements start run branch.statements) in
    ( ended,
      List.filter_map
        (fun exit ->
          match exit with
          | Leaves_branch { task; exit } when task = Mir.Branch { fork; index } -> Some exit
          | Returns _ | Breaks _ | Continues _ | Leaves_iteration _ | Leaves_branch _ ->
              if passes_other_exits_on then leave run exit;
              None)
        exits )
  in
  Forks.read symbolic_state origin
    (List.mapi
       (fun index (branch : Prover_tree.block) : Forks.branch ->
         {
           read = read_branch index branch ~passes_other_exits_on:true;
           read_end =
             (fun start -> fst (read_branch index branch ~passes_other_exits_on:false start));
           list_changed_parts = list_branch_changes branch;
         })
       branches)

and read_resume (symbolic_state : State.symbolic_state) run (statement : Prover_tree.statement)
    winner exits =
  let won =
    read_operand symbolic_state run
      (Use
         {
           place = { root = Local winner; projections = [] };
           type_ = Types.make_builtin UInt32;
           origin = statement.origin;
         })
  in
  let others, resumed =
    List.fold_left
      (fun (symbolic_state, resumed) (number, (exit : Prover_tree.early_exit)) ->
        let has_won = Logic.equal won (Logic.Integer (Z.of_int number)) in
        ( State.restrict symbolic_state (Logic.not_ has_won),
          resumed
          @ Option.to_list
              (read_statements (State.restrict symbolic_state has_won) run exit.resumed.statements)
        ))
      (symbolic_state, [])
      (List.mapi (fun index exit -> (index + 1, exit)) exits)
  in
  Kernel.join_states (others :: resumed)

and read_while (symbolic_state : State.symbolic_state) run (statement : Prover_tree.statement)
    (loop : Prover_tree.loop) condition (body : Prover_tree.block) failed compared =
  Loops.run_while_loop symbolic_state
    {
      while_at = loop.origin;
      while_clauses =
        Loops.keep_holding_clauses symbolic_state.environment symbolic_state.query loop.clauses;
      changed =
        compute_changes symbolic_state.environment run symbolic_state
          (Prover_tree.list_nested_blocks statement);
      bind_parts = (fun symbolic_state -> bind_parts symbolic_state run);
      test = (fun head -> read_block head run condition);
      run_body =
        (fun entered ->
          read_iteration run ~loop:loop.node ~havoc_other_iterations:Fun.id (fun () ->
              read_statements entered run body.statements));
      on_failure = (fun symbolic_state -> read_statements symbolic_state run failed);
      measure_operands =
        Option.map
          (fun ({ statements; comparison; left; right } : Prover_tree.compared) ->
            ( comparison,
              fun at ->
                let after =
                  List.fold_left
                    (fun symbolic_state statement ->
                      Option.value
                        (read_statement symbolic_state run statement)
                        ~default:symbolic_state)
                    at statements
                in
                (read_operand after run left, read_operand after run right) ))
          compared;
    }

and read_quantifier_loop (symbolic_state : State.symbolic_state) run
    (statement : Prover_tree.statement) quantifier decides iteration part elements
    (bindings : Prover_tree.block) (body : Prover_tree.block) =
  let symbolic_state =
    match elements with
    | Some elements -> fst (read_value symbolic_state run elements.count)
    | None -> symbolic_state
  in
  let range : Models.quantified_range =
    match iteration with
    | Range { start; stop; inclusive } ->
        Range_of_integers
          {
            low = read_operand symbolic_state run start;
            high = read_operand symbolic_state run stop;
            inclusive;
            type_ = compute_operand_type symbolic_state start;
          }
    | Pull _ -> Facts.raise_bug "a quantifier loop that pulls from a cursor"
  in
  let decision : Mir.operand =
    Use
      {
        place = { root = Local decides; projections = [] };
        type_ = Types.bool;
        origin = statement.origin;
      }
  in
  let after, term =
    translate_quantifier_value symbolic_state run quantifier range ~parameter:part
      ~matches:
        { statements = []; value = Some (Immediate { value = Boolean true; type_ = Types.bool }) }
      ~body:{ statements = bindings.statements @ body.statements; value = Some decision }
  in
  Some (write_place after run { root = Local decides; projections = [] } term)

and read_for (symbolic_state : State.symbolic_state) run (loop : Prover_tree.loop) iteration part
    elements (loop_bindings : Prover_tree.block) (body : Prover_tree.block) =
  if loop.schedule = Concurrent then
    Obligations.check_ruled_out_uses symbolic_state loop.origin
      (Types.make_capability_set [ Capability (Well_known.make_path Tasks) ]);
  let symbolic_state =
    match elements with
    | Some elements -> fst (read_value symbolic_state run elements.count)
    | None -> symbolic_state
  in
  let find_element_mode (elements : Prover_tree.elements) =
    match elements.element with
    | Sequence_element { mode; _ } -> mode
    | From_call part -> (
        if Types.is_mut run.infos.(part).type_ then Language.Mode.Mut
        else
          match run.infos.(part).kind with
          | Temporary -> Read
          | Source _ | Alias -> Facts.raise_bug "a loop's element that no call gives")
  in
  let count_kept_by_iterations =
    Option.bind elements (fun (elements : Prover_tree.elements) ->
        match find_element_mode elements with
        | Mut -> Some (fun at -> snd (read_value (State.stop_counting at) run elements.count))
        | Read | Own -> None)
  in
  let run_body inside element =
    let inside =
      State.bind inside (Locals.make_key run.infos part)
        (Encoding.substitute_type inside run.infos.(part).type_)
        element
    in
    let havoc_other_iterations =
      match loop.schedule with
      | Concurrent ->
          let changed =
            lazy (compute_changes symbolic_state.environment run inside [ loop_bindings; body ])
          in
          fun exited ->
            let forgotten = Kernel.forget_changes exited (Lazy.force changed) in
            Option.iter
              (fun count_of ->
                Facts.assume forgotten (Logic.equal (count_of forgotten) (count_of exited)))
              count_kept_by_iterations;
            forgotten
      | Sequential -> Fun.id
    in
    read_iteration run ~loop:loop.node ~havoc_other_iterations (fun () ->
        read_statements inside run (loop_bindings.statements @ body.statements))
  in
  let bindings = loop_bindings.statements and after_bindings = body.statements in
  let bind_element symbolic_state element =
    let symbolic_state =
      State.bind symbolic_state (Locals.make_key run.infos part)
        (Encoding.substitute_type symbolic_state run.infos.(part).type_)
        element
    in
    List.fold_left
      (fun symbolic_state statement ->
        Option.value (read_statement symbolic_state run statement) ~default:symbolic_state)
      symbolic_state bindings
  in
  let translate_operand = read_operand symbolic_state run in
  let iterated = match iteration with Pull { cursor; _ } -> [ cursor ] | Range _ -> [] in
  let iterable =
    match iteration with
    | Range { start; stop; inclusive } ->
        Loops.Over_range { low = translate_operand start; high = translate_operand stop; inclusive }
    | Pull { cursor; next; next_origin } ->
        Over_cursor
          {
            cursor = make_passed_place run cursor;
            cursor_type = compute_place_type symbolic_state run cursor;
            next = resolve_callee symbolic_state next;
            next_origin;
          }
  in
  let for_loop =
    {
      Loops.for_at = loop.origin;
      for_clauses =
        Loops.keep_holding_clauses symbolic_state.environment symbolic_state.query loop.clauses;
      iterable;
      element_type = run.infos.(part).type_;
      borrowed_element =
        Option.map
          (fun (elements : Prover_tree.elements) ->
            match elements.element with
            | From_call part -> Types.strip_mut run.infos.(part).type_
            | Sequence_element { place; _ } -> compute_place_type symbolic_state run place)
          elements;
      invariant_count = count_kept_by_iterations;
      collection =
        Option.map
          (fun (elements : Prover_tree.elements) symbolic_state ->
            ( compute_place_type symbolic_state run elements.collection,
              read_place (State.without_obligations symbolic_state) run elements.collection ))
          elements;
      element_call =
        Option.bind elements (fun (elements : Prover_tree.elements) ->
            match (find_element_mode elements, elements.element) with
            | Mut, _ -> None
            | (Read | Own), Sequence_element { place; _ } ->
                Some
                  (fun at ->
                    read_place (State.without_obligations (State.stop_counting at)) run place)
            | (Read | Own), From_call borrowed ->
                Some
                  (fun at ->
                    let rec call symbolic_state = function
                      | [] -> Facts.raise_bug "a loop over elements that no statement gives"
                      | (statement : Prover_tree.statement) :: rest -> (
                          let symbolic_state =
                            Option.value
                              (read_statement symbolic_state run statement)
                              ~default:symbolic_state
                          in
                          match statement.kind with
                          | Basic
                              (Runtime
                                 (Call
                                    {
                                      destination = Some { root = Local part; projections = [] };
                                      _;
                                    }))
                            when part = borrowed ->
                              symbolic_state
                          | _ -> call symbolic_state rest)
                    in
                    read_place
                      (call (State.stop_counting at) after_bindings)
                      run
                      { root = Local borrowed; projections = [] }));
      bind_element;
      compute_changed_in =
        (fun symbolic_state ->
          compute_changes ~also:iterated symbolic_state.environment run symbolic_state
            [ loop_bindings; body ]);
      run_body;
      bind_parts = (fun symbolic_state -> bind_parts symbolic_state run);
    }
  in
  let ended = Loops.run_for_loop symbolic_state for_loop in
  if loop.schedule = Concurrent then Option.map Amounts.spend_wait_for_tasks ended else ended

and read_basic (symbolic_state : State.symbolic_state) run (statement : Prover_tree.statement)
    (basic : Prover_tree.basic) =
  match basic with
  | Runtime
      (Assign
         {
           target = { root = Local local; projections = [] };
           value = Operand (Borrow { place; mode = Mut; _ });
           _;
         })
    when not (Types.is_mut run.infos.(local).type_) ->
      let key = Locals.make_key run.infos local in
      Some
        (State.bind_alias symbolic_state key
           (Encoding.substitute_type symbolic_state run.infos.(local).type_)
           place)
  | Runtime (Assign { target; value = Lambda { is_argument = true; _ }; _ }) ->
      Some
        (write_place symbolic_state run target
           (Encoding.arrive symbolic_state "lambda" (compute_place_type symbolic_state run target)))
  | Runtime (Assign { target; value }) -> (
      let read (reading : State.symbolic_state) =
        read_rvalue reading run value
          ~site:{ origin = statement.origin; type_ = compute_target_type symbolic_state run target }
      in
      match (target, value) with
      | { root = Local held; projections = [] }, (Operand _ | Convert { conversion = Widen; _ })
        when match run.infos.(held).kind with Temporary | Alias -> true | Source _ -> false ->
          write_assignment run target (Some (State.run_reading_callback symbolic_state read))
      | _ -> write_assignment run target (Some (read symbolic_state)))
  | Assign_specification { target; value } ->
      let result =
        read_specification_value symbolic_state run value
          ~site:{ origin = statement.origin; type_ = compute_target_type symbolic_state run target }
      in
      write_assignment run target (Some result)
  | Runtime (Call { destination; call }) -> read_call_statement symbolic_state run ~destination call
  | Runtime (Live _ | Loan_start _ | Loan_end _ | Echo _) -> Some symbolic_state
  | Runtime (Dead locals) ->
      if symbolic_state.makes_obligations then
        List.iter
          (fun local ->
            let info = run.infos.(local) in
            let moment : Catalog.Prover.invariant_moment option =
              match info.kind with
              | Temporary -> Some Built_here
              | Source { is_var = true; local; _ } ->
                  Some
                    (At_scope_end
                       (match Mir.find_local_name local with
                       | Some name -> Named name
                       | None -> Compiler_local))
              | Source { is_var = false; _ } | Alias -> None
            in
            match
              (moment, Locals.find_opt (Locals.make_key run.infos local) symbolic_state.locals)
            with
            | Some moment, Some term when Hashtbl.mem run.changed_in_place local ->
                Validity.check_valid symbolic_state
                  (Facts.locate symbolic_state info.origin)
                  (Encoding.substitute_type symbolic_state info.type_)
                  term ~moment
            | _ -> ())
          locals;
      List.iter (resolve_dead_borrows symbolic_state run) (List.rev locals);
      Some (State.drop_locals symbolic_state (List.map (Locals.make_key run.infos) locals))
  | Runtime (Assert condition) ->
      Assertions.check_assertion symbolic_state ~origin:statement.origin ~bit_vector:None
        (read_operand symbolic_state run condition);
      Some symbolic_state
  | Ghost_assert { condition; by_bit_vector; reason } ->
      let symbolic_state, term = Validity.read_specification symbolic_state condition in
      let list_named () =
        List.map
          (fun parameter ->
            match condition.locals.(parameter) with
            | { kind = Source { local; _ }; type_; _ } -> (local, type_)
            | { kind = Temporary | Alias; _ } ->
                Facts.raise_bug "a bit-vector assertion's formula that takes no source local")
          condition.parameters
      in
      let origin, check =
        match reason with
        | Written -> (condition.origin, None)
        | Generated { origin; check } -> (origin, Some check)
      in
      Assertions.check_assertion ?check symbolic_state ~origin
        ~bit_vector:
          (if by_bit_vector then
             Some
               ( list_named (),
                 fun isolated ->
                   snd (symbolic_state.environment.read_formula isolated condition ~arguments:[]) )
           else None)
        term;
      Some symbolic_state
  | Ghost_assign { ghost; value } ->
      let symbolic_state, term = Validity.read_specification symbolic_state value in
      Some (bind_ghost symbolic_state ghost term)
  | Ghost_choose { ghost; condition; witness; reason } ->
      let symbolic_state, witnessed = Validity.read_specification symbolic_state witness in
      let _, holds_of_witness =
        Validity.read_specification (bind_ghost symbolic_state ghost witnessed) condition
      in
      Obligations.oblige_ghost_check symbolic_state reason ~moment:None
        ~written:
          ( condition.origin,
            Assertion_may_fail { clause = Facts.quote symbolic_state.source condition.origin } )
        holds_of_witness;
      let chosen =
        bind_ghost symbolic_state ghost
          (Encoding.arrive symbolic_state "chosen" (find_ghost_type symbolic_state ghost))
      in
      let after, holds = Validity.read_specification chosen condition in
      Facts.assume after holds;
      Some after
  | Proof code ->
      Some (State.restrict symbolic_state (Logic.not_ (Values.run_ghost_code symbolic_state code)))
  | Evaluated_assert code ->
      let definition = symbolic_state.source.key.path
      and condition = Source.locate_origin statement.origin in
      let symbol = Logic.Symbol.Evaluated_assertion { definition; condition } in
      Query.declare symbolic_state.query (Logic.Constant (symbol, Logic.Bool));
      Values.note_run symbolic_state (Assertion { definition; condition }) symbol;
      let _, holds =
        State.run_as_specification ~is_ghost:true symbolic_state (fun specification ->
            Lambdas.run_nested_tree specification code ~type_:Types.bool)
      in
      Facts.assume symbolic_state (Logic.equal (Logic.Symbol symbol) holds);
      let location = Facts.locate symbolic_state statement.origin in
      Obligations.oblige ~is_proven_by_evaluation:true symbolic_state location
        (match statement.origin with
        | Written _ ->
            Assertion_may_fail { clause = Facts.quote symbolic_state.source statement.origin }
        | Desugared _ ->
            Desugared_assertion_may_fail
              {
                call =
                  {
                    at = location;
                    callee =
                      List.find_map
                        (fun (asserted : Prover_tree.statement) ->
                          match asserted.kind with
                          | Basic (Runtime (Call { call; _ })) ->
                              (Call_edges.resolve_callee
                                 symbolic_state.environment.lookups.interface
                                 symbolic_state.substitution call.callee.target)
                                .target
                          | _ -> None)
                        (List.rev code.body.code.statements);
                  };
              })
        holds;
      Some symbolic_state

and read_call_statement (symbolic_state : State.symbolic_state) run ~destination (call : Mir.call) =
  let result_type =
    match destination with
    | Some destination -> compute_target_type symbolic_state run destination
    | None -> Types.unit
  in
  match read_call symbolic_state run call ~result_type with
  | Some (after, term) -> (
      match destination with
      | Some destination -> Some (write_place after run destination term)
      | None -> Some after)
  | None -> None

and write_assignment run (target : Mir.place) read =
  let* symbolic_state, term = read in
  Some (write_place symbolic_state run target term)

let make_run ~locals ~lambdas =
  { infos = locals; changed_in_place = Hashtbl.create 4; lambdas; newest_exits = [] }

let read_formula (symbolic_state : State.symbolic_state) (formula : Prover_tree.formula) ~arguments
    =
  let run = make_run ~locals:formula.locals ~lambdas:formula.lambdas in
  let inside = State.enter_body ~remove_temporaries:true ~is_ghost:true symbolic_state in
  let inside =
    if arguments = [] then inside
    else
      List.fold_left2
        (fun inside parameter argument ->
          State.bind inside
            (Locals.make_key run.infos parameter)
            (Encoding.substitute_type inside formula.locals.(parameter).type_)
            argument)
        inside formula.parameters arguments
  in
  Facts.run_in_source symbolic_state (fun () ->
      match read_block inside run formula.value with
      | Some (after, term) -> (State.copy_costs ~from:after symbolic_state, term)
      | None when Types.equal formula.type_ Types.bool -> (symbolic_state, Logic.Boolean true)
      | None -> (symbolic_state, Encoding.arrive symbolic_state "unfinished" formula.type_))

let read_body (start : State.symbolic_state) ~(lambdas : Prover_tree.body array)
    (body : Prover_tree.body) =
  let run = make_run ~locals:body.locals ~lambdas in
  let start = State.enter_body start in
  let rec list_returned_locals (block : Prover_tree.block) =
    List.concat_map
      (fun (statement : Prover_tree.statement) ->
        (match statement.kind with
          | Resume { exits; _ } ->
              List.filter_map (fun (exit : Prover_tree.early_exit) -> exit.returned) exits
          | _ -> [])
        @ List.concat_map list_returned_locals (Prover_tree.list_nested_blocks statement))
      block.statements
  in
  let start =
    List.fold_left
      (fun symbolic_state local ->
        let ty = Encoding.substitute_type symbolic_state body.locals.(local).type_ in
        State.bind symbolic_state (Locals.make_key run.infos local) ty
          (Encoding.arrive symbolic_state "returned" ty))
      start (list_returned_locals body.code)
  in
  match collect_exits run (fun () -> read_statements start run body.code.statements) with
  | Some _, _ -> Facts.raise_bug "a body whose end control reaches"
  | None, exits ->
      List.fold_left
        (fun (body_exits : State.body_exits) exit ->
          match exit with
          | Returns returned -> { State.returns = returned :: body_exits.returns }
          | Breaks _ | Continues _ | Leaves_iteration _ | Leaves_branch _ ->
              Facts.raise_bug "a jump that leaves a loop or a branch that is not around it")
        { State.returns = [] } exits
