let make_held_potential ty term =
  let symbol = Logic.Symbol.Potential ty in
  Logic.Apply (symbol, [ term ])

type buffer = {
  kind : Language.Builtin_type.t;
  element : Types.ty;
  model_of : Logic.term -> Logic.term;
}

type stated_potential = Quantified | Needs_ground

type private_state = {
  holds_potential : bool Tables.Type_table.t;
  holds_elements_potential : bool Tables.Type_table.t;
  buffers : buffer option Tables.Type_table.t;
  stated : stated_potential Tables.Type_table.t;
}

let private_state =
  Private_state.make_key (fun () ->
      {
        holds_potential = Tables.Type_table.create 16;
        holds_elements_potential = Tables.Type_table.create 16;
        buffers = Tables.Type_table.create 16;
        stated = Tables.Type_table.create 16;
      })

let compute_buffer (environment : State.environment) (query : Query.t) (ty : Types.ty) =
  match Encoding.find_storage_element ty with
  | Some element ->
      Some
        {
          kind = Storage;
          element;
          model_of = (fun term -> Intrinsics.make_buffer_model Storage element term);
        }
  | None -> (
      match ty with
      | Types.Named { path; arguments = [ Types.Type element; Types.Value _ ] }
        when Well_known.find_builtin_type path = Some Array ->
          Option.map
            (fun model_of -> { kind = Array; element; model_of })
            (Models.find_model_function environment query ty
               ~model:(Encoding.make_sequence_type element))
      | _ ->
          Option.bind (Encoding.find_storage_wrapper ~visible_only:false environment ty)
            (fun (_, _, element) ->
              Option.map
                (fun model_of -> { kind = Storage; element; model_of })
                (Models.find_model_function environment query ty
                   ~model:(Encoding.make_sequence_type element))))

let find_buffer (environment : State.environment) (query : Query.t) (ty : Types.ty) =
  let buffers = (Query.read_private_state query private_state).buffers in
  match Tables.Type_table.find_opt buffers ty with
  | Some buffer -> buffer
  | None ->
      let buffer = compute_buffer environment query ty in
      Tables.Type_table.replace buffers ty buffer;
      buffer

let make_potential_measure (query : Query.t) element =
  let symbol = Logic.Symbol.Potential_measure element in
  let measure = Intrinsics.measure_type element in
  let term = Logic.Symbol symbol in
  Query.run_once query (Potential_of term) begin fun () ->
      let each = Logic.Symbol.Variable { label = "potential.element"; numbers = [] } in
      Query.add_theorem query ~because:(Defines term)
        (Logic.forall
           ( [ (each, Encoding.sort_of element) ],
             Logic.equal
               (Callbacks.apply_function measure term [ Logic.Symbol each ])
               (make_held_potential element (Logic.Symbol each)) ))
    end;
  term

let sum_element_potentials (query : Query.t) element sequence =
  Intrinsics.make_sequence_sum element sequence (make_potential_measure query element)

let choose_by_variant ty term shape compute_variant =
  match shape with
  | [ (None, fields) ] -> compute_variant (None, fields)
  | variants -> (
      match List.rev variants with
      | last :: earlier ->
          List.fold_left
            (fun otherwise ((variant, _) as one) ->
              Logic.ite
                (Logic.Is (Encoding.make_constructor_symbol ty variant, term))
                (compute_variant one) otherwise)
            (compute_variant last) earlier
      | [] -> Costs.zero)

let find_declared_element (declared : Types.ty) ~(erased : Types.ty) =
  match declared with
  | Types.Named { arguments = Types.Type element :: _; _ }
    when Types.equal (Types.erase_views element) erased ->
      element
  | _ -> erased

let find_potential_clause (environment : State.environment) (ty : Types.ty) =
  match Validity.find_type_clauses environment ty with
  | Some (source, { potential = Some potential; _ }) -> Some (source, potential)
  | _ -> None

let compute_declared_potential (symbolic_state : State.symbolic_state) (ty : Types.ty) term =
  match find_potential_clause symbolic_state.environment ty with
  | Some (source, written) ->
      snd
        (Validity.read_specification
           (Validity.make_type_state symbolic_state source ty term)
           written)
  | None -> Costs.zero

let rec has_potential_with_seen (environment : State.environment) (query : Query.t) ~seen
    (declared : Types.ty) =
  let holds_potential = (Query.read_private_state query private_state).holds_potential in
  match Tables.Type_table.find_opt holds_potential declared with
  | Some holds -> holds
  | None ->
      let holds = holds_potential_type environment query ~seen declared in
      if holds || seen = [] then Tables.Type_table.replace holds_potential declared holds;
      holds

and holds_potential_type (environment : State.environment) (query : Query.t) ~seen
    (declared : Types.ty) =
  let ty = Types.erase_views declared in
  if Types.is_view declared || List.exists (Types.equal declared) seen then false
  else
    match ty with
    | Parameter _ ->
        not
          (Interface.Impls.is_plain environment.lookups.interface ~list_bounds:environment.bounds ty)
    | Named _ when find_potential_clause environment ty <> None -> true
    | Named _ when Option.is_some (find_buffer environment query ty) -> (
        match find_buffer environment query ty with
        | Some { kind = Storage; _ } -> true
        | Some { element; _ } ->
            has_potential_with_seen environment query ~seen:(declared :: seen)
              (find_declared_element declared ~erased:element)
        | None -> false)
    | Types.Named _ when Types.find_builtin ty = None -> (
        match Encoding.find_declared_fields environment declared with
        | Some fields ->
            List.exists
              (fun (_, field_type) ->
                has_potential_with_seen environment query ~seen:(declared :: seen) field_type)
              fields
        | None -> false)
    | Types.Named { arguments; _ } ->
        if
          List.exists
            (function
              | Types.Type element ->
                  has_potential_with_seen environment query ~seen:(ty :: seen) element
              | _ -> false)
            arguments
        then Facts.raise_unsupported Whole_definition Potential_of_elements
        else false
    | _ -> false

let has_potential environment query declared =
  has_potential_with_seen environment query ~seen:[] declared

let sum_selected_parts (environment : State.environment) (query : Query.t) declared term
    declared_fields (variant, fields) =
  let ty = Types.erase_views declared in
  List.fold_left
    (fun total (field, erased_field_type) ->
      let field_type =
        Option.value ~default:erased_field_type (List.assoc_opt (variant, field) declared_fields)
      in
      if has_potential environment query field_type then
        let part = Encoding.select_field environment ty variant field term in
        Logic.add total (make_held_potential field_type part)
      else total)
    Costs.zero fields

let rec state_potential_type (symbolic_state : State.symbolic_state) (declared : Types.ty) =
  let stated = (Query.read_private_state symbolic_state.query private_state).stated in
  match Tables.Type_table.find_opt stated declared with
  | Some status -> status
  | None ->
      Tables.Type_table.replace stated declared Quantified;
      let query = symbolic_state.query and environment = symbolic_state.environment in
      let ty = Types.erase_views declared in
      let symbol = Query.make_fresh_name query "potential" in
      let value = Logic.Symbol symbol in
      let sort = Encoding.sort_of ty in
      let held = make_held_potential declared value in
      let outside = State.enter_top_level ~bound:[ symbol ] symbolic_state in
      Query.add_theorem query
        ~because:(match ty with Named { path; _ } -> Proven_by path | _ -> Lemma)
        (Logic.forall ~trigger:[ held ]
           ( [ (symbol, sort) ],
             Logic.(
               Validity.make_validity outside ~assuming:true ty value ==> less_equal (int 0) held)
           ));
      let status =
        match (find_potential_clause environment ty, Encoding.find_constructors environment ty) with
        | None, None when Option.is_some (find_buffer environment query ty) -> (
            match find_buffer environment query ty with
            | Some { kind; element; model_of } ->
                let sequence = model_of value in
                let slack = Intrinsics.make_buffer_slack ty value in
                let length = Models.make_sequence_length element sequence in
                (match (ty, kind) with
                | Types.Named { path; _ }, _ when Well_known.find_builtin_type path = Some Storage
                  ->
                    let capacity = Intrinsics.make_buffer_capacity element value in
                    Query.add_theorem query ~because:Lemma
                      (Logic.forall ~trigger:[ capacity ]
                         ([ (symbol, sort) ], Logic.less_equal (Logic.int 0) capacity));
                    let saved = Logic.subtract (Logic.multiply (Logic.int 2) length) capacity in
                    Query.add_theorem query ~because:Lemma
                      (Logic.forall ~trigger:[ slack ]
                         ( [ (symbol, sort) ],
                           Logic.equal slack
                             (Logic.ite
                                (Logic.greater_equal saved (Logic.int 0))
                                saved (Logic.int 0)) ))
                | _, Array ->
                    Query.add_theorem query ~because:Lemma
                      (Logic.forall ~trigger:[ slack ]
                         ([ (symbol, sort) ], Logic.equal slack (Logic.int 0)))
                | _ ->
                    Query.add_theorem query ~because:Lemma
                      (Logic.forall ~trigger:[ slack ]
                         ( [ (symbol, sort) ],
                           Logic.(
                             less_equal (int 0) slack &&& less_equal slack (multiply (int 2) length))
                         )));
                let declared_element = find_declared_element declared ~erased:element in
                let elements =
                  if has_potential environment query declared_element then begin
                    ignore (state_potential_type symbolic_state declared_element);
                    sum_element_potentials query element sequence
                  end
                  else Costs.zero
                in
                Query.add_theorem query ~because:Lemma
                  (Logic.forall ~trigger:[ held ]
                     ([ (symbol, sort) ], Logic.equal held (Logic.add slack elements)));
                Quantified
            | None -> Quantified)
        | _, Some shape -> (
            let declared_fields =
              Option.value ~default:[] (Encoding.find_declared_fields environment declared)
            in
            List.iter
              (fun (variant, fields) ->
                List.iter
                  (fun (field, erased_field_type) ->
                    let field_type =
                      Option.value ~default:erased_field_type
                        (List.assoc_opt (variant, field) declared_fields)
                    in
                    if has_potential environment query field_type then
                      ignore (state_potential_type symbolic_state field_type))
                  fields)
              shape;
            let mark = Query.mark query in
            let declared_result, facts =
              Facts.run_in_axiom_scope symbolic_state [ symbol ] (fun scope ->
                  match compute_declared_potential scope ty value with
                  | amount when not (Query.mentions_fresh_since query mark amount) -> `Ok amount
                  | _ -> `Needs_ground
                  | exception Facts.Unsupported _ -> `Unsupported)
            in
            let facts =
              List.filter (fun fact -> not (Query.mentions_fresh_since query mark fact)) facts
            in
            let guard_facts conclusion =
              match facts with
              | [] -> conclusion
              | _ -> Logic.( ==> ) (Logic.conjunction facts) conclusion
            in
            match declared_result with
            | `Unsupported -> Quantified
            | `Needs_ground -> Needs_ground
            | `Ok declared_potential -> (
                match shape with
                | [ (None, fields) ] ->
                    let parts =
                      sum_selected_parts environment query declared value declared_fields
                        (None, fields)
                    in
                    Query.add_theorem query ~because:Lemma
                      (Logic.forall ~trigger:[ held ]
                         ( [ (symbol, sort) ],
                           guard_facts (Logic.equal held (Logic.add declared_potential parts)) ));
                    Quantified
                | variants ->
                    List.iter
                      (fun (variant, fields) ->
                        let parts =
                          sum_selected_parts environment query declared value declared_fields
                            (variant, fields)
                        in
                        let tester =
                          Logic.Is (Encoding.make_constructor_symbol ty variant, value)
                        in
                        Query.add_theorem query ~because:Lemma
                          (Logic.forall ~trigger:[ held; tester ]
                             ( [ (symbol, sort) ],
                               Logic.( ==> ) tester
                                 (guard_facts
                                    (Logic.equal held (Logic.add declared_potential parts))) ));
                        let parameters =
                          List.mapi
                            (fun index (_, field_type) ->
                              ( Logic.Symbol.Variable
                                  {
                                    label = "part";
                                    numbers = [ Query.take_fresh_number query; index ];
                                  },
                                Encoding.sort_of field_type ))
                            fields
                        in
                        let constructed =
                          Logic.Apply
                            ( Encoding.make_constructor_symbol ty variant,
                              List.map (fun (name, _) -> Logic.Symbol name) parameters )
                        in
                        let constructed_held = make_held_potential declared constructed in
                        let constructed_parts =
                          List.fold_left2
                            (fun total (field, erased_field_type) (name, _) ->
                              let field_type =
                                Option.value ~default:erased_field_type
                                  (List.assoc_opt (variant, field) declared_fields)
                              in
                              if has_potential environment query field_type then
                                Logic.add total (make_held_potential field_type (Logic.Symbol name))
                              else total)
                            Costs.zero fields parameters
                        in
                        let constructed_declared =
                          Logic.substitute [ (symbol, constructed) ] declared_potential
                        in
                        let constructed_facts =
                          List.map (Logic.substitute [ (symbol, constructed) ]) facts
                        in
                        let equation =
                          let base =
                            Logic.equal constructed_held
                              (Logic.add constructed_declared constructed_parts)
                          in
                          match constructed_facts with
                          | [] -> base
                          | _ -> Logic.( ==> ) (Logic.conjunction constructed_facts) base
                        in
                        Query.add_theorem query ~because:Lemma
                          (match parameters with
                          | [] -> equation
                          | _ -> Logic.forall ~trigger:[ constructed_held ] (parameters, equation)))
                      variants;
                    Quantified))
        | _ -> Quantified
      in
      Tables.Type_table.replace stated declared status;
      status

let state_ground_buffer_potential (top_level : State.symbolic_state) declared ty term held =
  Facts.add_theorem top_level
    ~because:(match ty with Types.Named { path; _ } -> Proven_by path | _ -> Lemma)
    Logic.(Validity.make_validity top_level ~assuming:true ty term ==> less_equal (int 0) held);
  match
    ( find_potential_clause top_level.environment ty,
      find_buffer top_level.environment top_level.query ty )
  with
  | None, Some { kind; element; model_of } ->
      let sequence = model_of term in
      let slack = Intrinsics.make_buffer_slack ty term in
      let length = Models.make_sequence_length element sequence in
      (match (ty, kind) with
      | Types.Named { path; _ }, _ when Well_known.find_builtin_type path = Some Storage ->
          let capacity = Intrinsics.make_buffer_capacity element term in
          Facts.add_theorem top_level ~because:(Specifies capacity)
            (Logic.less_equal (Logic.int 0) capacity);
          let saved = Logic.subtract (Logic.multiply (Logic.int 2) length) capacity in
          Facts.define top_level slack
            (Logic.ite (Logic.greater_equal saved (Logic.int 0)) saved (Logic.int 0))
      | _, Array -> Facts.define top_level slack (Logic.int 0)
      | _ ->
          Facts.add_theorem top_level ~because:(Specifies slack)
            Logic.(less_equal (int 0) slack &&& less_equal slack (multiply (int 2) length)));
      let declared_element = find_declared_element declared ~erased:element in
      let elements =
        if has_potential top_level.environment top_level.query declared_element then begin
          ignore (state_potential_type top_level declared_element);
          sum_element_potentials top_level.query element sequence
        end
        else Costs.zero
      in
      Facts.define top_level held (Logic.add slack elements)
  | _ -> ()

let compute_potential (symbolic_state : State.symbolic_state) (declared : Types.ty) term =
  if not (has_potential symbolic_state.environment symbolic_state.query declared) then Costs.zero
  else begin
    let ty = Types.erase_views declared in
    let held = make_held_potential declared term in
    match Encoding.find_constructors symbolic_state.environment ty with
    | None ->
        if not (Logic.mentions symbolic_state.bound term) then
          Facts.run_once_at_top_level symbolic_state (Potential_of held) (fun top_level ->
              state_ground_buffer_potential top_level declared ty term held)
        else ignore (state_potential_type symbolic_state declared);
        held
    | Some _ ->
        let status = state_potential_type symbolic_state declared in
        if status = Needs_ground && not (Logic.mentions symbolic_state.bound term) then
          Facts.run_once_at_top_level symbolic_state (Potential_of held) begin fun top_level ->
              match Encoding.find_constructors top_level.environment ty with
              | Some shape -> (
                  try
                    let declared_potential = compute_declared_potential top_level ty term in
                    let declared_fields =
                      Option.value ~default:[]
                        (Encoding.find_declared_fields top_level.environment declared)
                    in
                    let parts =
                      choose_by_variant ty term shape
                        (sum_selected_parts top_level.environment top_level.query declared term
                           declared_fields)
                    in
                    Facts.define top_level held (Logic.add declared_potential parts)
                  with Facts.Unsupported _ -> ())
              | None -> ()
            end;
        held
  end

let rec has_elements_potential (environment : State.environment) (query : Query.t) ~seen
    (declared : Types.ty) =
  let cache = (Query.read_private_state query private_state).holds_elements_potential in
  match Tables.Type_table.find_opt cache declared with
  | Some holds -> holds
  | None ->
      let holds =
        if
          (not (has_potential environment query declared))
          || List.exists (Types.equal declared) seen
        then false
        else
          let ty = Types.erase_views declared in
          match Encoding.find_constructors environment ty with
          | Some [ (None, fields) ] ->
              let declared_fields =
                Option.value ~default:[] (Encoding.find_declared_fields environment declared)
              in
              List.exists
                (fun (field, erased_field_type) ->
                  let field_type =
                    Option.value ~default:erased_field_type
                      (List.assoc_opt (None, field) declared_fields)
                  in
                  has_elements_potential environment query ~seen:(declared :: seen) field_type)
                fields
          | Some _ -> false
          | None -> (
              match (find_potential_clause environment ty, find_buffer environment query ty) with
              | None, Some { element; _ } ->
                  has_potential environment query (find_declared_element declared ~erased:element)
              | _ -> false)
      in
      if holds || seen = [] then Tables.Type_table.replace cache declared holds;
      holds

let compute_elements_potential (environment : State.environment) (query : Query.t)
    (declared : Types.ty) term =
  if not (has_elements_potential environment query ~seen:[] declared) then Costs.zero
  else
    let remaining_nodes = ref 32 in
    let rec sum_elements ~enclosing (declared : Types.ty) term =
      if !remaining_nodes <= 0 || not (has_elements_potential environment query ~seen:[] declared)
      then Costs.zero
      else begin
        decr remaining_nodes;
        let ty = Types.erase_views declared in
        match Encoding.find_constructors environment ty with
        | Some [ (None, fields) ] -> (
            let declared_fields =
              Option.value ~default:[] (Encoding.find_declared_fields environment declared)
            in
            try
              List.fold_left
                (fun total (field, erased_field_type) ->
                  let field_type =
                    Option.value ~default:erased_field_type
                      (List.assoc_opt (None, field) declared_fields)
                  in
                  if List.exists (Types.equal field_type) (declared :: enclosing) then total
                  else
                    Logic.add total
                      (sum_elements ~enclosing:(declared :: enclosing) field_type
                         (Encoding.select_field environment ty None field term)))
                Costs.zero fields
            with Facts.Unsupported _ -> Costs.zero)
        | Some _ -> Costs.zero
        | None -> (
            match (find_potential_clause environment ty, find_buffer environment query ty) with
            | None, Some { element; model_of; _ }
              when has_potential environment query (find_declared_element declared ~erased:element)
              ->
                sum_element_potentials query element (model_of term)
            | _ -> Costs.zero)
      end
    in
    let result = sum_elements ~enclosing:[] declared term in
    if !remaining_nodes <= 0 then Costs.zero else result

let has_declared_potential (environment : State.environment) ty =
  Option.is_some (find_potential_clause environment ty)

let compute_arguments_potential_change ~(before : State.symbolic_state)
    ~(after : State.symbolic_state) (values : State.passed list) ~changed =
  List.fold_left
    (fun total (passed : State.passed) ->
      match passed.mode with
      | Language.Mode.Mut -> (
          match List.assoc_opt passed.position changed with
          | Some later ->
              Logic.add total
                (Logic.subtract
                   (compute_potential after passed.declared_type later)
                   (compute_potential before passed.declared_type passed.term))
          | None -> total)
      | Own -> Logic.subtract total (compute_potential before passed.declared_type passed.term)
      | Read -> total)
    Costs.zero values

let compute_call_potential_change ~before ~after values ~changed ~result_type ~result =
  Logic.add
    (compute_arguments_potential_change ~before ~after values ~changed)
    (compute_potential after result_type result)

let assume_element_potential_change (symbolic_state : State.symbolic_state) (sequence : Types.ty)
    ~before ~after ~replaced ~written =
  if symbolic_state.spent <> [] then
    match find_buffer symbolic_state.environment symbolic_state.query sequence with
    | Some { element; model_of; _ } -> (
        try
          if has_potential symbolic_state.environment symbolic_state.query element then
            let sum term = sum_element_potentials symbolic_state.query element (model_of term) in
            Facts.assume symbolic_state
              (Logic.equal (sum after)
                 (Logic.add
                    (Logic.subtract (sum before)
                       (compute_potential symbolic_state element replaced))
                    (compute_potential symbolic_state element written)))
        with Facts.Unsupported _ -> ())
    | None -> ()

let spend_declared_potential (symbolic_state : State.symbolic_state) ty term =
  Counters.spend symbolic_state (fun (counter : Costs.counter) ->
      if counter.amortized then
        Counters.count_declared_potential symbolic_state.environment symbolic_state.query ~of_:ty
          (compute_declared_potential symbolic_state ty term)
      else Costs.zero)

let compute_enclosing_change ~(before : State.symbolic_state) ~(after : State.symbolic_state)
    (place : Mir.place) ~place_type ~read =
  let measure_declared (at : State.symbolic_state) prefix =
    let ty = place_type at prefix in
    if has_declared_potential before.environment ty then
      compute_declared_potential at ty (read (State.without_obligations at) prefix)
    else Costs.zero
  in
  snd
    (List.fold_left
       (fun (prefix, total) (projection : Mir.projection) ->
         let base = { place with Mir.projections = prefix } in
         ( prefix @ [ projection ],
           match projection with
           | Field _ | Tuple_element _ | Variant_field _ ->
               Logic.add total
                 (Counters.count_declared_potential before.environment before.query
                    ~of_:(place_type after base)
                    (Logic.subtract (measure_declared after base) (measure_declared before base)))
           | Element _ | Range _ -> total ))
       ([], Costs.zero) place.Mir.projections)

let spend_enclosing_change ~before ~(after : State.symbolic_state) alternatives ~place_type ~read =
  let parts =
    List.filter
      (fun (_, (place : Mir.place)) ->
        place.projections <> [] && match place.root with Local _ -> true | _ -> false)
      alternatives
  in
  if
    parts = []
    || not (List.exists (fun ((counter : Costs.counter), _) -> counter.amortized) after.spent)
  then after
  else
    let change =
      lazy
        (List.fold_left
           (fun total (condition, place) ->
             Logic.add total
               (Costs.make_conditional_amount condition
                  (compute_enclosing_change ~before:(State.restrict before condition)
                     ~after:(State.restrict after condition) place ~place_type ~read)))
           Costs.zero parts)
    in
    Counters.spend after (fun (counter : Costs.counter) ->
        if counter.amortized then Lazy.force change else Costs.zero)

let spend_forgotten roots ~(before : State.symbolic_state) ~(after : State.symbolic_state) =
  let measure (at : State.symbolic_state) =
    List.fold_left
      (fun total (root, ty) ->
        match Locals.find_opt root at.locals with
        | Some term -> Logic.add total (compute_potential at ty term)
        | None -> total)
      Costs.zero roots
  in
  Counters.spend after (fun (counter : Costs.counter) ->
      if counter.amortized then
        Counters.count_whole_potential before.environment before.query
          (Logic.subtract (Logic.at_least_zero (measure after)) (measure before))
      else Costs.zero)

let spend_provided (symbolic_state : State.symbolic_state) potential =
  Counters.spend symbolic_state (fun (counter : Costs.counter) ->
      if counter.amortized || counter.counting <> Units then Costs.zero else Lazy.force potential)
