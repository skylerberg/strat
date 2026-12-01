let ( let* ) = Option.bind

type exit =
  | Returns of State.function_exit
  | Breaks of State.symbolic_state
  | Continues of State.symbolic_state
  | Leaves_iteration of { loop : Mir.node; state : State.symbolic_state }
  | Leaves_branch of { task : Mir.task; exit : Forks.exit }
  | Lends of State.lent_part

type run = {
  infos : Mir.local_info array;
  changed_in_place : (Mir.local, unit) Hashtbl.t;
  lambdas : Mir.body array;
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
  | Returns exit_ -> Returns { exit_ with state = update exit_.state }
  | Breaks state -> Breaks (update state)
  | Continues state -> Continues (update state)
  | Leaves_iteration { loop; state } -> Leaves_iteration { loop; state = update state }
  | Leaves_branch { task; exit } ->
      Leaves_branch { task; exit = { exit with exited = update exit.exited } }
  | Lends lent -> Lends { lent with lent_state = update lent.lent_state }

let read_iteration run ~loop ~havoc_other_iterations read =
  let ended, exits = collect_exits run read in
  let ends, breaks =
    List.fold_left
      (fun (ends, breaks) exit ->
        match exit with
        | Continues state -> (state :: ends, breaks)
        | Breaks state -> (ends, havoc_other_iterations state :: breaks)
        | Leaves_iteration { loop = left; state } when left = loop ->
            (ends, havoc_other_iterations state :: breaks)
        | Lends lent ->
            leave run (Lends { lent with lent_state = havoc_other_iterations lent.lent_state });
            (ends, breaks)
        | Returns _ | Leaves_iteration _ | Leaves_branch _ ->
            leave run exit;
            (ends, breaks))
      ([], []) exits
  in
  (List.rev ends @ Option.to_list ended, List.rev breaks)

let resolve_callee (state : State.symbolic_state) (callee : Mir.callee) ~lends =
  Callee.resolve state callee.target ~lends ~uses:callee.uses

let rec compute_place_type (state : State.symbolic_state) run (place : Mir.place) =
  match place.Mir.projections with
  | [] -> (
      match place.Mir.root with
      | Local local -> Encoding.substitute_type state run.infos.(local).type_
      | Constant { path; substitution } ->
          Encoding.substitute_type state
            (Types.substitute substitution
               (Interface.Definition.read_constant_type state.environment.lookups.interface path))
      | Literal { type_; _ } -> Encoding.substitute_type state type_)
  | _ -> (
      let base =
        { place with Mir.projections = List.rev (List.tl (List.rev place.Mir.projections)) }
      in
      let base_type = compute_place_type state run base in
      let find_field_type variant field =
        match Encoding.find_field_type state.environment base_type variant field with
        | Some field_type -> Encoding.substitute_type state field_type
        | None -> Facts.raise_unsupported Whole_definition (Field field)
      in
      match List.nth place.Mir.projections (List.length place.Mir.projections - 1) with
      | Field field -> find_field_type None field
      | Variant_field { variant; field } -> find_field_type (Some variant) field
      | Element _ -> Intrinsics.find_sequence_element state base_type
      | Range _ ->
          if Types.is_well_known String base_type then base_type
          else
            Types.make_named (Well_known.make_path List)
              [ Intrinsics.find_sequence_element state base_type ])

let rec resolve_aliases (state : State.symbolic_state) run (place : Mir.place) :
    (Logic.term * Mir.place) list =
  match place.Mir.root with
  | Local local -> (
      match Locals.find_opt (Locals.make_key run.infos local) state.aliases with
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
                (resolve_aliases state run bound_place))
            bound
      | None -> [ (Logic.Boolean true, place) ])
  | Constant _ | Literal _ -> [ (Logic.Boolean true, place) ]

let expand_place state run (place : Mir.place) =
  match resolve_aliases state run place with
  | [ (_, place) ] -> place
  | _ -> Facts.raise_unsupported Whole_definition Alternatives_binding_mut

let describe_local : Mir.local_kind -> string = function
  | Source { local; _ } -> (
      match Mir.find_local_name local with
      | Some name -> Printf.sprintf "`%s`" name
      | None -> "a local that the compiler introduces")
  | Temporary -> "a temporary"
  | Lent _ -> "a lent part"

let read_root (state : State.symbolic_state) run (root : Mir.root) =
  match root with
  | Constant { path; substitution } -> Values.evaluate_constant state path substitution
  | Literal { value; type_ } ->
      Values.make_literal_value state (Encoding.substitute_type state type_) value
  | Local local -> (
      let key = Locals.make_key run.infos local in
      match Locals.find_opt key state.locals with
      | Some term ->
          Callbacks.check_read state term;
          term
      | None ->
          Facts.raise_bug "`%s` reads %s before the prover binds it"
            (Names.show_key state.source.key)
            (describe_local run.infos.(local).kind))

let rec read_resolved (state : State.symbolic_state) run (place : Mir.place) =
  let _, term =
    List.fold_left
      (fun (prefix, term) (projection : Mir.projection) ->
        let base = { place with Mir.projections = prefix } in
        let base_type = compute_place_type state run base in
        let projected = { place with Mir.projections = prefix @ [ projection ] } in
        let project_field variant field =
          if Encoding.find_constructors state.environment base_type = None then
            Facts.raise_unsupported Whole_definition (Hidden_field_of base_type);
          Values.project_field state base_type variant field
            (compute_place_type state run projected)
            term
        in
        ( prefix @ [ projection ],
          match projection with
          | Field field -> project_field None field
          | Variant_field { variant; field } -> project_field (Some variant) field
          | Element { node; index; origin; _ } ->
              Intrinsics.read_sequence_element state base_type term (read_index state run index)
                ~node ~origin
          | Range { node; start; stop; origin; _ } ->
              let _, viewed, _, _ =
                Intrinsics.apply_range state ~node
                  { origin; type_ = compute_place_type state run projected }
                  ~base_type ~collection:term ~low:(read_index state run start)
                  ~high:(Option.map (read_index state run) stop)
              in
              viewed ))
      ([], read_root state run place.Mir.root)
      place.Mir.projections
  in
  term

and read_index (state : State.symbolic_state) run (index : Mir.operand) =
  match index with
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> (
      match (read_resolved state run place, state.bound) with
      | ((Logic.Symbol _ | Logic.Integer _) as term), _ | term, _ :: _ -> term
      | computed, [] ->
          let named = Facts.declare_fresh state "index" Logic.Int in
          Facts.assume state (Logic.equal named computed);
          named)
  | Immediate { value = Integer number; _ } -> Logic.Integer number
  | Immediate { value = Unit | Float _ | Boolean _; _ } ->
      Facts.raise_bug "an index that is not an integer"

let read_place (state : State.symbolic_state) run (place : Mir.place) =
  match resolve_aliases state run place with
  | [ (_, place) ] -> read_resolved state run place
  | alternatives -> (
      match List.rev alternatives with
      | (first_condition, first) :: later ->
          List.fold_left
            (fun otherwise (condition, place) ->
              Logic.ite condition
                (read_resolved (State.restrict state condition) run place)
                otherwise)
            (read_resolved (State.restrict state first_condition) run first)
            later
      | [] -> Facts.raise_bug "a place that is no place")

let write_resolved (state : State.symbolic_state) run (place : Mir.place) ~check_element new_value =
  let rec rebuild prefix whole = function
    | [] -> new_value
    | (projection : Mir.projection) :: rest -> (
        let base_type = compute_place_type state run { place with Mir.projections = prefix } in
        let projected = { place with Mir.projections = prefix @ [ projection ] } in
        let part_type = compute_place_type state run projected in
        let rebuilt part = rebuild (prefix @ [ projection ]) part rest in
        let replace_part variant field =
          let part = Values.project_field state base_type variant field part_type whole in
          Encoding.replace_field state.environment base_type variant field whole (rebuilt part)
        in
        match projection with
        | Field field -> replace_part None field
        | Variant_field { variant; field } -> replace_part (Some variant) field
        | Element { node; index; origin; _ } ->
            let index = read_index state run index in
            let replaced =
              Intrinsics.read_sequence_element state base_type whole index ~node ~origin
            in
            let element = rebuilt replaced in
            if rest <> [] then check_element state ~origin part_type element;
            let after = Intrinsics.write_sequence_element state base_type whole index element in
            Potentials.assume_element_potential_change state base_type ~before:whole ~after
              ~replaced ~written:element;
            after
        | Range { node; start; stop; origin; _ } ->
            let _, viewed, start, stop =
              Intrinsics.apply_range state ~node { origin; type_ = part_type } ~base_type
                ~collection:whole ~low:(read_index state run start)
                ~high:(Option.map (read_index state run) stop)
            in
            Intrinsics.write_sequence_range state base_type whole ~start ~stop ~range_type:part_type
              (rebuilt viewed))
  in
  match place.Mir.root with
  | Constant _ | Literal _ -> Facts.raise_unsupported Whole_definition Constant_assignment
  | Local local ->
      if place.Mir.projections <> [] then Hashtbl.replace run.changed_in_place local ();
      let whole =
        if place.Mir.projections = [] then new_value
        else rebuild [] (read_root state run place.Mir.root) place.Mir.projections
      in
      State.bind state (Locals.make_key run.infos local)
        (Encoding.substitute_type state run.infos.(local).type_)
        whole

let write_alternatives (state : State.symbolic_state) run alternatives ~check_element new_value =
  let write_resolved state place = write_resolved state run place ~check_element new_value in
  match alternatives with
  | [ (_, place) ] -> write_resolved state place
  | alternatives ->
      List.fold_left
        (fun state (condition, (place : Mir.place)) ->
          let written = write_resolved (State.restrict state condition) place in
          match place.Mir.root with
          | Constant _ | Literal _ -> state
          | Local local -> (
              let key = Locals.make_key run.infos local in
              match (Locals.find_opt key written.locals, Locals.find_opt key state.locals) with
              | Some after, Some before ->
                  State.bind state key
                    (Encoding.substitute_type state run.infos.(local).type_)
                    (Logic.ite condition after before)
              | _ -> state))
        state alternatives

let write_through (state : State.symbolic_state) run (place : Mir.place) ~check_element new_value =
  let alternatives = resolve_aliases state run place in
  Potentials.spend_enclosing_change ~before:state
    ~after:(write_alternatives state run alternatives ~check_element new_value)
    alternatives
    ~place_type:(fun at place -> compute_place_type at run place)
    ~read:(fun at place -> read_resolved at run place)

let check_changed_element (state : State.symbolic_state) ~origin element_type element =
  Validity.check_valid state (Facts.locate state origin) element_type element ~deep:true
    ~moment:Element_changed

let write_place (state : State.symbolic_state) run place new_value =
  write_through state run place ~check_element:check_changed_element new_value

let write_place_until_its_write_ends (state : State.symbolic_state) run place new_value =
  let changed_elements = ref [] in
  let written =
    write_through state run place new_value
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

let describe_root (state : State.symbolic_state) (info : Mir.local_info) : Catalog.Prover.value =
  match info.kind with
  | Source { local = Self; _ } -> Self_value
  | Source { local = Declared { name; _ } | Trait_parameter { name; _ }; _ } -> Named name
  | Source { local = Synthetic _; _ } -> Quoted (Facts.quote state.source info.origin)
  | Temporary | Lent _ -> Temporary

let compute_changes ?(also = []) (environment : State.environment) run
    (state : State.symbolic_state) (blocks : Mir.block list) =
  let list_parts (place : Mir.place) =
    List.filter_map
      (fun (_, (place : Mir.place)) ->
        match place.Mir.root with
        | Local local ->
            let root = Locals.make_key run.infos local in
            if Locals.mem root state.locals then
              Some
                {
                  State.root;
                  root_description = describe_root state run.infos.(local);
                  declared_root_type =
                    Encoding.substitute_declared_type state run.infos.(local).type_;
                  fields = Mir.list_leading_fields place.Mir.projections;
                }
            else None
        | Constant _ | Literal _ -> None)
      (resolve_aliases state run place)
  in
  let parts =
    List.sort_uniq compare
      (List.concat_map
         (fun (changed : Mir.changed) -> list_parts changed.place)
         (Mir.list_changed_places
            ~list_modified:
              (Call_edges.list_callee_modified_parts
                 ~read_signature:(Contracts.read_signature environment)
                 environment.lookups.interface state.substitution)
            blocks)
      @ List.concat_map list_parts also)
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

let read_operand (state : State.symbolic_state) run (operand : Mir.operand) =
  match operand with
  | Use { place; _ } | Borrow { place; _ } | Take { place; _ } -> read_place state run place
  | Immediate { value; type_ } -> (
      let ty = Encoding.substitute_type state type_ in
      match value with
      | Unit -> Logic.Apply (Logic.Symbol.Unit, [])
      | Integer number -> Logic.Integer number
      | Float number -> (
          match Encoding.find_float_format ty with
          | Some format -> Operations.make_float_literal format number
          | None -> Facts.raise_unsupported Whole_definition Float_literal_without_type)
      | Boolean truth -> Logic.Boolean truth)

let compute_operand_type (state : State.symbolic_state) operand =
  Encoding.substitute_type state (Mir.extract_operand_type operand)

let find_operand_origin : Mir.operand -> Source.origin option = function
  | Use { origin; _ } | Borrow { origin; _ } | Take { origin; _ } -> Some origin
  | Immediate _ -> None

let make_passed_place run place =
  {
    State.read = (fun state -> read_place (State.without_obligations state) run place);
    write = (fun state -> write_place_until_its_write_ends state run place);
  }

let find_argument_place run (mode : Language.Mode.t) (value : Mir.operand) =
  match (mode, value) with
  | Mut, Borrow { place; _ } -> Some (make_passed_place run place)
  | Mut, (Use _ | Take _ | Immediate _) | (Read | Own), _ -> None

let evaluate_call_values (state : State.symbolic_state) run ~at (callee : Callee.t)
    (arguments : Mir.argument list) =
  Lambdas.make_passed_values state ~at callee
    (List.mapi
       (fun position ({ mode; value; function_ } : Mir.argument) ->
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
                 type_ = compute_operand_type state value;
                 declared_type =
                   Encoding.substitute_declared_type state (Mir.extract_operand_type value);
                 term = State.reading_callback state (fun reading -> read_operand reading run value);
               })
       arguments)

let read_call (state : State.symbolic_state) run (call : Mir.call) ~result_type =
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
      let ty = compute_operand_type state tested in
      Some
        ( state,
          Values.make_text_match state.environment state.query (Facts.locate state call.origin) ty
            (read_operand state run tested) text )
  | _ ->
      let through =
        match call.callee.target with
        | Indirect callee ->
            Some
              ( compute_operand_type state callee,
                State.reading_callback state (fun reading -> read_operand reading run callee) )
        | _ -> None
      in
      let callee = resolve_callee state call.callee ~lends:None in
      let values = evaluate_call_values state run ~at:call.origin callee call.arguments in
      Calls.apply_call state { origin = call.origin; type_ = result_type } callee ~through values

let read_lend (state : State.symbolic_state) run part (call : Mir.call) =
  let mode = match run.infos.(part).kind with Lent mode -> mode | _ -> Language.Mode.Read in
  let callee = resolve_callee state call.callee ~lends:(Some mode) in
  let site : Invocation.site = { origin = call.origin; type_ = run.infos.(part).type_ } in
  let values = evaluate_call_values state run ~at:call.origin callee call.arguments in
  Option.map
    (fun ({ state = after; result; end_lend } : Calls.applied) ->
      let lent = write_place after run { root = Local part; projections = [] } result in
      match (end_lend, mode) with
      | Some end_lend, _ -> State.bind_lend lent (Locals.make_key run.infos part) end_lend
      | None, Language.Mode.Mut -> Facts.raise_bug "a `mut` lend that no call ends"
      | None, (Read | Own) -> lent)
    (Calls.apply_lend state site callee ~through:None values)

let compute_target_type (state : State.symbolic_state) run (target : Mir.place) =
  match target with
  | { root = Local local; projections = [] } -> run.infos.(local).type_
  | _ -> compute_place_type state run target

let lends_places (part : Mir.yielded) =
  match part with Built _ | Part (Borrow _) -> true | Part (Use _ | Take _ | Immediate _) -> false

let rec read_yielded_value (state : State.symbolic_state) run ~origin (part : Mir.yielded) =
  match part with
  | Part operand -> (state, read_operand state run operand)
  | Built { variant; fields; type_ } ->
      let state, values =
        List.fold_left
          (fun (state, values) (name, field) ->
            let state, term = read_yielded_value state run ~origin field in
            (state, values @ [ (name, term) ]))
          (state, []) fields
      in
      Values.apply_construct state { origin; type_ } variant values

let rec write_back_part (environment : State.environment) run ty (part : Mir.yielded) state after =
  match part with
  | Part (Borrow { place; _ }) -> write_place state run place after
  | Built { variant; fields; _ } -> (
      match Encoding.find_constructors environment ty with
      | Some shape ->
          let shaped = Option.value (List.assoc_opt variant shape) ~default:[] in
          List.fold_left
            (fun state (name, field) ->
              match List.assoc_opt name shaped with
              | Some field_type when lends_places field ->
                  let field_type = Encoding.substitute_type state field_type in
                  let selected = Values.project_field state ty variant name field_type after in
                  let value =
                    match variant with
                    | None -> selected
                    | Some _ ->
                        Logic.ite
                          (Logic.Is (Encoding.make_constructor_symbol ty variant, after))
                          selected
                          (Encoding.arrive state "lent" field_type)
                  in
                  write_back_part environment run field_type field state value
              | _ -> state)
            state fields
      | None -> Facts.raise_unsupported Whole_definition (Fields_of ty))
  | Part (Use _ | Take _ | Immediate _) -> state

let bind_parts (state : State.symbolic_state) run =
  Locals.fold
    (fun key parts (state : State.symbolic_state) ->
      match (key, Locals.find_opt key state.types, List.rev parts) with
      | Locals.Mir_local _, _, _ -> state
      | _, Some ty, (first_condition, first) :: later -> (
          let read condition =
            read_place (State.without_obligations (State.restrict state condition)) run
          in
          try
            State.bind state key ty
              (List.fold_left
                 (fun otherwise (condition, part) ->
                   Logic.ite condition (read condition part) otherwise)
                 (read first_condition first) later)
          with Facts.Unsupported _ -> state)
      | _ -> state)
    state.aliases state

let refresh_place (state : State.symbolic_state) ty (place : State.passed_place) =
  let fresh_value = Encoding.arrive state "changed" ty in
  let state, end_write = place.write state fresh_value in
  end_write state;
  Validity.assume_valid state ty fresh_value;
  state

let record_todo (state : State.symbolic_state) origin =
  Query.add_hole state.query (state.source.key, Obligation.Node origin);
  if state.is_ghost then Values.note_unfinished state

let oblige_unreachable state location =
  Obligations.oblige state location Unreachable_reached (Logic.Boolean false)

let rec read_rvalue (state : State.symbolic_state) run (value : Mir.rvalue)
    ~(site : Invocation.site) =
  let location = Facts.locate state site.origin in
  let ty = Encoding.substitute_type state site.type_ in
  let translate_operand = read_operand state run in
  match value with
  | Operand value -> (state, translate_operand value)
  | Compare { comparison = compared; left; right } ->
      ( state,
        Operations.compare_terms (compute_operand_type state left) compared (translate_operand left)
          (translate_operand right) )
  | Not inner -> (state, Logic.not_ (translate_operand inner))
  | Is_variant { place; variant } ->
      let ty = compute_place_type state run place in
      if Encoding.find_constructors state.environment ty = None then
        Facts.raise_unsupported location (Hidden_variant_of ty);
      ( state,
        Logic.Is (Encoding.make_constructor_symbol ty (Some variant), read_place state run place) )
  | Copy copied_operand ->
      let declared =
        Encoding.substitute_declared_type state (Mir.extract_operand_type copied_operand)
      in
      let term = translate_operand copied_operand in
      let literal =
        match copied_operand with
        | Borrow { place = { root = Literal { value; _ }; projections = [] }; _ } -> Some value
        | _ -> None
      in
      (Amounts.spend_copy ?literal state ~declared term, term)
  | Convert { conversion = Widen; value; converts_function_expression } ->
      Operations.check_widened location ~is_written:converts_function_expression
        (compute_operand_type state value)
        ty;
      (state, translate_operand value)
  | Value_parameter parameter -> (state, Models.make_value_term state (Value_parameter parameter))
  | Convert { conversion = To_integer | To_view; value; _ } -> (state, translate_operand value)
  | Convert { conversion = From_integer; value; _ } ->
      (state, Operations.convert_from_integer state site (translate_operand value))
  | Function_value { path; instantiation; is_argument } ->
      (state, Callbacks.read_named_function state site path instantiation ~is_argument)
  | Operation { operation; operands; type_arguments } ->
      let types =
        List.filter_map
          (function Types.Type ty -> Some (Encoding.substitute_type state ty) | _ -> None)
          type_arguments
      in
      let types = match types with [] -> [ ty ] | types -> types in
      let terms = List.map translate_operand operands in
      ( state,
        Operations.translate_primitive_operation state ~site operation types terms
          ~arguments:(List.map find_operand_origin operands) ~fallback:(fun () ->
            Encoding.arrive state "result" ty) )
  | Construct { variant; fields; type_ } ->
      Values.apply_construct state { site with type_ } variant
        (List.map (fun (name, field) -> (name, translate_operand field)) fields)
  | Array elements -> Values.apply_list_literal state site (List.map translate_operand elements)
  | Lambda { body; _ } ->
      Lambdas.translate_lambda state ~site
        { code = run.lambdas.(body); lambdas = run.lambdas }
        ~stated:None
  | Specification Result -> (
      match state.result with
      | Some result -> (state, result)
      | None ->
          Facts.raise_bug "`%s` reads `result` outside an `ensures`"
            (Names.show_key state.source.key))
  | Specification (Entry local) -> (
      match Locals.find_opt (Locals.make_key run.infos local) state.old_locals with
      | Some term -> (state, term)
      | None ->
          Facts.raise_bug "`%s` reads the entry value of %s, which the prover did not bind"
            (Names.show_key state.source.key)
            (describe_local run.infos.(local).kind))
  | Specification Visited -> (
      match state.visited with
      | Some visited -> (state, visited)
      | None ->
          Facts.raise_bug "`%s` reads `visited` outside a loop's clause"
            (Names.show_key state.source.key))
  | Specification Final_result -> (state, Lending.read_final_result state)
  | Specification (Identical (first, second)) ->
      let first_value = translate_operand first and second_value = translate_operand second in
      Values.assume_extensional state (compute_operand_type state first) first_value second_value;
      (state, Logic.equal first_value second_value)
  | Specification (Applied { function_; arguments; unconverted }) ->
      let values =
        State.reading_callback state (fun reading -> List.map (read_operand reading run) arguments)
      in
      Values.apply_specification_function state ~location function_ values
        ~unconverted:(List.map (Encoding.substitute_type state) unconverted)
        ~types:(List.map (compute_operand_type state) arguments)
  | Specification (Method_cost { metric; method_ }) ->
      ( state,
        Amounts.compute_method_cost state metric
          (Callee.resolve state method_ ~lends:None ~uses:Types.no_capabilities) )
  | Specification (Map entries) ->
      Values.apply_map_literal state ~ty ~location
        (List.map
           (fun (key, entry) ->
             (find_operand_origin key, translate_operand key, translate_operand entry))
           entries)
  | Specification (Quantified { quantifier; range; parameter; matches; body }) ->
      let range =
        match range with
        | Over_type ty -> Models.Range_of_type (Encoding.substitute_type state ty)
        | Over_range { start; stop; inclusive } ->
            Range_of_integers
              {
                low = translate_operand start;
                high = translate_operand stop;
                inclusive;
                type_ = compute_operand_type state start;
              }
      in
      translate_quantifier_value state run quantifier range ~parameter ~matches ~body

and translate_quantifier_value (state : State.symbolic_state) run quantifier range ~parameter
    ~(matches : Mir.block) ~(body : Mir.block) =
  Models.quantify_over state quantifier range
    ~bind:(fun inner value ty -> State.bind inner (Locals.make_key run.infos parameter) ty value)
    ~read:(fun body_state _ ->
      let after_matches, matched = read_value body_state run matches in
      let after, holds = read_value (State.restrict after_matches matched) run body in
      ( State.copy_costs ~from:after body_state,
        match quantifier with
        | Forall -> Logic.( ==> ) matched holds
        | Exists -> Logic.( &&& ) matched holds ))

and read_statements (state : State.symbolic_state) run (statements : Mir.statement list) =
  List.fold_left
    (fun state statement ->
      Option.bind state (fun state ->
          Option.map (fun state -> bind_parts state run) (read_statement state run statement)))
    (Some state) statements

and read_block (state : State.symbolic_state) run (block : Mir.block) =
  Option.map
    (fun after ->
      match block.value with
      | Some value -> (after, read_operand after run value)
      | None -> Facts.raise_bug "a block with no value, whose end control reaches")
    (read_statements state run block.statements)

and read_value (state : State.symbolic_state) run (block : Mir.block) =
  match read_block state run block with
  | Some read -> read
  | None -> Facts.raise_unsupported Whole_definition Nonreturning_specification_call

and read_choice (state : State.symbolic_state) run (choice : Mir.choice) =
  match choice with
  | Conditional { condition; then_; else_ } ->
      let* state, test = read_block state run condition in
      Kernel.branch state test
        ~then_:(fun entered -> read_block entered run then_)
        ~else_:(fun entered -> read_block entered run else_)
        ~choose:Logic.ite
  | Cases cases ->
      let rec find_first_taken (current : State.symbolic_state) = function
        | [] -> Facts.raise_bug "a `match` with no case"
        | (case : Mir.case) :: later ->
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
      find_first_taken state cases
  | Connective { connective; left; right } ->
      let* state, left = read_block state run left in
      let reads_right = match connective with And | Implies -> left | Or -> Logic.not_ left in
      let combine right =
        match connective with
        | And -> Logic.( &&& ) left right
        | Or -> Logic.( ||| ) left right
        | Implies -> Logic.( ==> ) left right
      in
      Kernel.branch state reads_right
        ~then_:(fun entered -> read_block entered run right)
        ~else_:(fun skipped -> Some (skipped, Logic.Boolean (connective <> And)))
        ~choose:(fun _ right _ -> combine right)

and read_providing run ~refresh read =
  let reached, exits = collect_exits run read in
  List.iter (fun exit -> leave run (map_exit refresh exit)) exits;
  reached

and read_statement (state : State.symbolic_state) run (statement : Mir.statement) =
  let location = Facts.locate state statement.origin in
  Termination.reject_recursion_through_higher_order_argument state location statement;
  match statement.kind with
  | Basic basic -> read_basic state run statement basic
  | Assert_by_bit_vector { names; code; _ } ->
      read_bit_vector_assertion state run statement names code
  | Provide { target; provided; body; _ } ->
      read_provide state run statement.origin target provided body
  | Choose { target; choice } -> write_assignment run target (read_choice state run choice)
  | Yield { mode; part } -> read_yield state run statement mode part
  | Jump jump -> read_jump state run statement jump
  | Fork { fork; concurrent; branches } ->
      read_fork state run statement.origin fork ~concurrent branches
  | Resume { winner; exits } -> read_resume state run statement winner exits
  | While { loop; condition; body; failed; compared } ->
      read_while state run statement loop condition body failed compared
  | For
      {
        loop = { quantified = Some { quantifier; decides }; _ };
        iteration;
        part;
        elements;
        bindings;
        body;
      } ->
      read_quantifier_loop state run statement quantifier decides iteration part elements bindings
        body
  | For { loop; iteration; part; elements; bindings = loop_bindings; body } ->
      read_for state run loop iteration part elements loop_bindings body

and read_bit_vector_assertion (state : State.symbolic_state) run (statement : Mir.statement) names
    code =
  let named =
    List.map
      (fun local ->
        match run.infos.(local) with
        | { kind = Source { local; _ }; type_; _ } -> (local, type_)
        | { kind = Temporary | Lent _; _ } -> Facts.raise_bug "an assertion that names a temporary")
      names
  in
  let state, term = read_value state run code in
  Assertions.check_assertion state ~origin:statement.origin
    ~bit_vector:(Some (named, fun isolated -> snd (read_value isolated run code)))
    term;
  Some state

and read_provide (state : State.symbolic_state) run origin target provided (body : Mir.block) =
  let location = Facts.locate state origin in
  List.iter
    (fun (implementation : Mir.provided) ->
      let origin = Option.value (find_operand_origin implementation.value) ~default:origin in
      let argument_location = Facts.locate state origin in
      Validity.check_valid state argument_location
        (Encoding.substitute_type state implementation.type_)
        (read_operand state run implementation.value)
        ~deep:true
        ~moment:(When_passed { at = location; callee = None }))
    provided;
  let provider_potential =
    lazy
      (List.fold_left
         (fun total (implementation : Mir.provided) ->
           Logic.add total
             (Potentials.compute_potential state
                (Encoding.substitute_type state implementation.type_)
                (read_operand (State.without_obligations state) run implementation.value)))
         Costs.zero provided)
  in
  State.run_providing state provided (fun ~pop inside_provide ->
      let refresh (inside : State.symbolic_state) =
        pop
          (Potentials.spend_provided
             (List.fold_left
                (fun state place ->
                  let root = { (expand_place state run place) with Mir.projections = [] } in
                  refresh_place state
                    (compute_place_type state run root)
                    (make_passed_place run root))
                inside
                (Mir.list_mut_provided_places provided))
             provider_potential)
      in
      let read = read_providing run ~refresh (fun () -> read_block inside_provide run body) in
      write_assignment run target (Option.map (fun (after, term) -> (refresh after, term)) read))

and read_yield (state : State.symbolic_state) run (statement : Mir.statement) mode part =
  let origin = statement.origin in
  let state, handed = read_yielded_value state run ~origin part in
  let part_type =
    match part with
    | Part operand -> compute_operand_type state operand
    | Built { type_; _ } -> Encoding.substitute_type state type_
  in
  let lent, after =
    Lending.lend_part state origin mode ~handed ~lends_places:(lends_places part)
      ~write_back:(fun state final ->
        write_back_part state.environment run part_type part state final)
  in
  leave run (Lends lent);
  Some after

and read_jump (state : State.symbolic_state) run (statement : Mir.statement) (jump : Mir.jump) =
  let location = Facts.locate state statement.origin in
  (match jump with
  | Return returned ->
      leave run
        (Returns
           {
             state;
             returned = Option.map (read_operand state run) returned;
             return_origin = statement.origin;
           })
  | Break -> leave run (Breaks state)
  | Continue -> leave run (Continues state)
  | Cancel { task; winner; number; returned } -> (
      let state =
        State.bind state
          (Locals.make_key run.infos winner)
          (Types.make_builtin UInt32)
          (Logic.Integer (Z.of_int number))
      in
      let state =
        match returned with
        | Some (value, local) ->
            State.bind state (Locals.make_key run.infos local)
              (compute_operand_type state value)
              (read_operand state run value)
        | None -> state
      in
      match task with
      | Branch _ ->
          let exit_locals =
            Locals.make_key run.infos winner
            :: Option.to_list
                 (Option.map (fun (_, local) -> Locals.make_key run.infos local) returned)
          in
          leave run (Leaves_branch { task; exit = { exited = state; exit_locals } })
      | Iteration { loop } -> leave run (Leaves_iteration { loop; state }))
  | Unreachable -> ()
  | Written_unreachable -> oblige_unreachable state location
  | Todo -> record_todo state statement.origin);
  None

and read_fork (state : State.symbolic_state) run origin fork ~concurrent (branches : Mir.block list)
    =
  let list_branch_changes (branch : Mir.block) at =
    compute_changes state.environment run at [ branch ]
  in
  let read_branch index (branch : Mir.block) ~passes_other_exits_on start =
    let other_changes =
      lazy
        (List.concat
           (List.mapi
              (fun other other_branch ->
                if other = index then [] else list_branch_changes other_branch start)
              branches))
    in
    let ended, exits = collect_exits run (fun () -> read_statements start run branch.statements) in
    ( ended,
      List.filter_map
        (fun exit ->
          match exit with
          | Leaves_branch { task; exit } when task = Mir.Branch { fork; index } -> Some exit
          | Lends lent ->
              if passes_other_exits_on then
                leave run
                  (Lends
                     {
                       lent with
                       lent_state = Kernel.forget_changes lent.lent_state (Lazy.force other_changes);
                     });
              None
          | Returns _ | Breaks _ | Continues _ | Leaves_iteration _ | Leaves_branch _ ->
              if passes_other_exits_on then leave run exit;
              None)
        exits )
  in
  Forks.read state origin ~concurrent
    (List.mapi
       (fun index (branch : Mir.block) : Forks.branch ->
         {
           read = read_branch index branch ~passes_other_exits_on:true;
           read_end =
             (fun start -> fst (read_branch index branch ~passes_other_exits_on:false start));
           list_changed_parts = list_branch_changes branch;
         })
       branches)

and read_resume (state : State.symbolic_state) run (statement : Mir.statement) winner exits =
  let won =
    read_operand state run
      (Use
         {
           place = { root = Local winner; projections = [] };
           type_ = Types.make_builtin UInt32;
           origin = statement.origin;
         })
  in
  let others, resumed =
    List.fold_left
      (fun (state, resumed) (number, (exit : Mir.early_exit)) ->
        let has_won = Logic.equal won (Logic.Integer (Z.of_int number)) in
        ( State.restrict state (Logic.not_ has_won),
          resumed
          @ Option.to_list
              (read_statements (State.restrict state has_won) run exit.resumed.statements) ))
      (state, [])
      (List.mapi (fun index exit -> (index + 1, exit)) exits)
  in
  Kernel.join_states (others :: resumed)

and read_while (state : State.symbolic_state) run (statement : Mir.statement) (loop : Mir.loop)
    condition (body : Mir.block) failed compared =
  Loops.run_while_loop state
    {
      while_at = loop.origin;
      while_clauses = Loops.keep_holding_clauses state.environment state.query loop.clauses;
      changed = compute_changes state.environment run state (Mir.list_nested_blocks statement);
      bind_parts = (fun state -> bind_parts state run);
      test = (fun head -> read_block head run condition);
      run_body =
        (fun entered ->
          read_iteration run ~loop:loop.node ~havoc_other_iterations:Fun.id (fun () ->
              read_statements entered run body.statements));
      on_failure = (fun state -> read_statements state run failed);
      measure_operands =
        Option.map
          (fun ({ statements; comparison; left; right } : Mir.compared) ->
            ( comparison,
              fun at ->
                let after =
                  List.fold_left
                    (fun state statement ->
                      Option.value (read_statement state run statement) ~default:state)
                    at statements
                in
                (read_operand after run left, read_operand after run right) ))
          compared;
    }

and read_quantifier_loop (state : State.symbolic_state) run (statement : Mir.statement) quantifier
    decides iteration part elements (bindings : Mir.block) (body : Mir.block) =
  let state =
    match elements with Some elements -> fst (read_value state run elements.count) | None -> state
  in
  let range : Models.quantified_range =
    match iteration with
    | Range { start; stop; inclusive } ->
        Range_of_integers
          {
            low = read_operand state run start;
            high = read_operand state run stop;
            inclusive;
            type_ = compute_operand_type state start;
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
    translate_quantifier_value state run quantifier range ~parameter:part
      ~matches:
        { statements = []; value = Some (Immediate { value = Boolean true; type_ = Types.bool }) }
      ~body:{ statements = bindings.statements @ body.statements; value = Some decision }
  in
  Some (write_place after run { root = Local decides; projections = [] } term)

and read_for (state : State.symbolic_state) run (loop : Mir.loop) iteration part elements
    (loop_bindings : Mir.block) (body : Mir.block) =
  if loop.schedule = Concurrent then
    Obligations.check_ruled_out_uses state loop.origin
      (Types.make_capability_set [ Capability (Well_known.make_path Tasks) ]);
  let state =
    match elements with Some elements -> fst (read_value state run elements.count) | None -> state
  in
  let find_lent_mode (elements : Mir.elements) =
    match elements.element with
    | Sequence_element { mode; _ } -> mode
    | Lent_by_call part -> (
        match run.infos.(part).kind with
        | Lent mode -> mode
        | Source _ | Temporary -> Facts.raise_bug "a loop's element that no call lends")
  in
  let count_kept_by_iterations =
    Option.bind elements (fun (elements : Mir.elements) ->
        match find_lent_mode elements with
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
            lazy (compute_changes state.environment run inside [ loop_bindings; body ])
          in
          fun exited ->
            let forgotten = Kernel.forget_changes exited (Lazy.force changed) in
            Option.iter
              (fun count_of ->
                Facts.assume forgotten (Logic.equal (count_of forgotten) (count_of exited)))
              count_kept_by_iterations;
            forgotten
      | Sequential | Parallel -> Fun.id
    in
    read_iteration run ~loop:loop.node ~havoc_other_iterations (fun () ->
        read_statements inside run (loop_bindings.statements @ body.statements))
  in
  let bindings = loop_bindings.statements and after_bindings = body.statements in
  let bind_element state element =
    let state =
      State.bind state (Locals.make_key run.infos part)
        (Encoding.substitute_type state run.infos.(part).type_)
        element
    in
    List.fold_left
      (fun state statement -> Option.value (read_statement state run statement) ~default:state)
      state bindings
  in
  let translate_operand = read_operand state run in
  let iterated = match iteration with Pull { cursor; _ } -> [ cursor ] | Range _ -> [] in
  let iterable =
    match iteration with
    | Range { start; stop; inclusive } ->
        Loops.Over_range { low = translate_operand start; high = translate_operand stop; inclusive }
    | Pull { cursor; next; next_origin } ->
        Over_cursor
          {
            cursor = make_passed_place run cursor;
            cursor_type = compute_place_type state run cursor;
            next = resolve_callee state next ~lends:None;
            next_origin;
          }
  in
  let for_loop =
    {
      Loops.for_at = loop.origin;
      for_clauses = Loops.keep_holding_clauses state.environment state.query loop.clauses;
      iterable;
      element_type = run.infos.(part).type_;
      lent_element =
        Option.map
          (fun (elements : Mir.elements) ->
            match elements.element with
            | Lent_by_call part -> run.infos.(part).type_
            | Sequence_element { place; _ } -> compute_place_type state run place)
          elements;
      invariant_count = count_kept_by_iterations;
      collection =
        Option.map
          (fun (elements : Mir.elements) state ->
            ( compute_place_type state run elements.collection,
              read_place (State.without_obligations state) run elements.collection ))
          elements;
      element_call =
        Option.bind elements (fun (elements : Mir.elements) ->
            match (find_lent_mode elements, elements.element) with
            | Mut, _ -> None
            | (Read | Own), Sequence_element { place; _ } ->
                Some
                  (fun at ->
                    read_place (State.without_obligations (State.stop_counting at)) run place)
            | (Read | Own), Lent_by_call lent ->
                Some
                  (fun at ->
                    let rec lend state = function
                      | [] -> Facts.raise_bug "a loop over elements that no statement lends"
                      | (statement : Mir.statement) :: rest -> (
                          let state =
                            Option.value (read_statement state run statement) ~default:state
                          in
                          match statement.kind with
                          | Basic (Lend { part; _ }) when part = lent -> state
                          | _ -> lend state rest)
                    in
                    read_place
                      (lend (State.stop_counting at) after_bindings)
                      run
                      { root = Local lent; projections = [] }));
      bind_element;
      compute_changed_in =
        (fun state ->
          compute_changes ~also:iterated state.environment run state [ loop_bindings; body ]);
      compute_changed_by_body =
        (fun state -> compute_changes state.environment run state [ loop_bindings; body ]);
      run_body;
      bind_parts = (fun state -> bind_parts state run);
    }
  in
  let ended = Loops.run_for_loop state for_loop in
  if loop.schedule = Concurrent then Option.map Amounts.spend_wait_for_tasks ended else ended

and read_basic (state : State.symbolic_state) run (statement : Mir.statement) (basic : Mir.basic) =
  match basic with
  | Assign
      {
        target = { root = Local local; projections = [] };
        value = Operand (Borrow { place; mode = Mut; _ });
        _;
      } ->
      let key = Locals.make_key run.infos local in
      Some
        (State.bind_alias state key (Encoding.substitute_type state run.infos.(local).type_) place)
  | Assign { target; value = Lambda { is_argument = true; _ }; _ } ->
      Some
        (write_place state run target
           (Encoding.arrive state "lambda" (compute_place_type state run target)))
  | Assign { target; value } -> (
      let read (reading : State.symbolic_state) =
        read_rvalue reading run value
          ~site:{ origin = statement.origin; type_ = compute_target_type state run target }
      in
      match (target, value) with
      | { root = Local held; projections = [] }, (Operand _ | Convert { conversion = Widen; _ })
        when match run.infos.(held).kind with Temporary | Lent _ -> true | Source _ -> false ->
          write_assignment run target (Some (State.run_reading_callback state read))
      | _ -> write_assignment run target (Some (read state)))
  | Call { destination; call } -> read_call_statement state run ~destination call
  | Live _ | Loan_start _ | Loan_end _ | Echo _ -> Some state
  | Dead locals ->
      if state.makes_obligations then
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
              | Source { is_var = false; _ } | Lent _ -> None
            in
            match (moment, Locals.find_opt (Locals.make_key run.infos local) state.locals) with
            | Some moment, Some term when Hashtbl.mem run.changed_in_place local ->
                Validity.check_valid state (Facts.locate state info.origin)
                  (Encoding.substitute_type state info.type_)
                  term ~deep:true ~moment
            | _ -> ())
          locals;
      let state =
        List.fold_left
          (fun (state : State.symbolic_state) local ->
            match Locals.find_opt (Locals.make_key run.infos local) state.lends with
            | Some lent ->
                let final =
                  read_place (State.without_obligations state) run
                    { root = Local local; projections = [] }
                in
                List.fold_left
                  (fun state (lent_on, write_back) ->
                    Kernel.when_ state lent_on (fun lent -> write_back lent final))
                  state lent
            | None -> state)
          state (List.rev locals)
      in
      Some (State.drop_locals state (List.map (Locals.make_key run.infos) locals))
  | Lend { part; call } -> read_lend state run part call
  | Assert condition ->
      Assertions.check_assertion state ~origin:statement.origin ~bit_vector:None
        (read_operand state run condition);
      Some state
  | Ghost_assert { condition; by_bit_vector } ->
      let state, term = Validity.read_specification state condition in
      let list_named () =
        List.map
          (fun parameter ->
            match condition.locals.(parameter) with
            | { kind = Source { local; _ }; type_; _ } -> (local, type_)
            | { kind = Temporary | Lent _; _ } ->
                Facts.raise_bug "an assertion's formula that takes no local")
          condition.parameters
      in
      Assertions.check_assertion state ~origin:condition.origin
        ~bit_vector:
          (if by_bit_vector then
             Some
               ( list_named (),
                 fun isolated ->
                   snd (state.environment.read_formula isolated condition ~arguments:[]) )
           else None)
        term;
      Some state
  | Proof code -> Some (State.restrict state (Logic.not_ (Values.run_ghost_code state code)))
  | Evaluated_assert code ->
      let symbol =
        Logic.Symbol.Evaluated
          (Assertion
             {
               definition = state.source.key.path;
               condition = Source.locate_origin statement.origin;
             })
      in
      Query.declare state.query (Logic.Constant (symbol, Logic.Bool));
      let _, holds =
        State.run_as_specification ~is_ghost:true state (fun specification ->
            Lambdas.run_code specification code ~type_:Types.bool)
      in
      Facts.assume state (Logic.equal (Logic.Symbol symbol) holds);
      let location = Facts.locate state statement.origin in
      Obligations.oblige ~is_proven_by_evaluation:true state location
        (match statement.origin with
        | Written _ -> Assertion_may_fail { clause = Facts.quote state.source statement.origin }
        | Desugared _ ->
            Desugared_assertion_may_fail
              {
                call =
                  {
                    at = location;
                    callee =
                      List.find_map
                        (fun (asserted : Mir.statement) ->
                          match asserted.kind with
                          | Basic (Call { call; _ }) ->
                              (Call_edges.resolve_callee state.environment.lookups.interface
                                 state.substitution call.callee.target)
                                .target
                          | _ -> None)
                        (List.rev code.body.code.statements);
                  };
              })
        holds;
      Some state

and read_call_statement (state : State.symbolic_state) run ~destination (call : Mir.call) =
  let result_type =
    match destination with
    | Some destination -> compute_target_type state run destination
    | None -> Types.unit
  in
  match read_call state run call ~result_type with
  | Some (after, term) -> (
      match destination with
      | Some destination -> Some (write_place after run destination term)
      | None -> Some after)
  | None -> None

and write_assignment run (target : Mir.place) read =
  let* state, term = read in
  Some (write_place state run target term)

let make_run ~locals ~lambdas =
  { infos = locals; changed_in_place = Hashtbl.create 4; lambdas; newest_exits = [] }

let read_formula (state : State.symbolic_state) (formula : Mir.formula) ~arguments =
  let run = make_run ~locals:formula.locals ~lambdas:formula.lambdas in
  let inside = State.enter_body ~remove_temporaries:true ~is_ghost:true state in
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
  Facts.run_in_source state (fun () ->
      match read_block inside run formula.value with
      | Some (after, term) -> (State.copy_costs ~from:after state, term)
      | None when Types.equal formula.type_ Types.bool -> (state, Logic.Boolean true)
      | None -> (state, Encoding.arrive state "unfinished" formula.type_))

let read_body (start : State.symbolic_state) ~(lambdas : Mir.body array) (body : Mir.body) =
  let run = make_run ~locals:body.locals ~lambdas in
  let start = State.enter_body start in
  let rec list_returned_locals (block : Mir.block) =
    List.concat_map
      (fun (statement : Mir.statement) ->
        (match statement.kind with
          | Resume { exits; _ } ->
              List.filter_map (fun (exit : Mir.early_exit) -> exit.returned) exits
          | _ -> [])
        @ List.concat_map list_returned_locals (Mir.list_nested_blocks statement))
      block.statements
  in
  let start =
    List.fold_left
      (fun state local ->
        let ty = Encoding.substitute_type state body.locals.(local).type_ in
        State.bind state (Locals.make_key run.infos local) ty (Encoding.arrive state "returned" ty))
      start (list_returned_locals body.code)
  in
  match collect_exits run (fun () -> read_statements start run body.code.statements) with
  | Some _, _ -> Facts.raise_bug "a body whose end control reaches"
  | None, exits ->
      List.fold_left
        (fun (body_exits : State.body_exits) exit ->
          match exit with
          | Returns returned -> { body_exits with returns = returned :: body_exits.returns }
          | Lends lent -> { body_exits with lends = lent :: body_exits.lends }
          | Breaks _ | Continues _ | Leaves_iteration _ | Leaves_branch _ ->
              Facts.raise_bug "a jump that leaves a loop or a branch that is not around it")
        { returns = []; lends = [] } exits
