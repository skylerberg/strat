let make_sequence_range (environment : State.environment) query element sequence ~start ~stop =
  let sequence_sort = Encoding.sort_of (Encoding.make_sequence_type element) in
  let symbol = Logic.Symbol.Sequence_range element in
  let range_of whole low high = Logic.Apply (symbol, [ whole; low; high ]) in
  Query.run_once query (Range_elements element) (fun () ->
      let variable label = Logic.Symbol.Variable { label; numbers = [] } in
      let whole = variable "range.whole"
      and low = variable "range.start"
      and high = variable "range.stop"
      and position = variable "range.position" in
      let bound = [ (whole, sequence_sort); (low, Logic.Int); (high, Logic.Int) ] in
      let whole_term = Logic.Symbol whole
      and low_term = Logic.Symbol low
      and high_term = Logic.Symbol high
      and position_term = Logic.Symbol position in
      let range = range_of whole_term low_term high_term in
      let length = Models.make_sequence_length element in
      let count = Logic.subtract high_term low_term in
      let is_within =
        Logic.(
          less_equal (int 0) low_term
          &&& less_equal low_term high_term
          &&& less_equal high_term (length whole_term))
      in
      Query.add_theorem query ~because:Lemma
        (Logic.forall ~trigger:[ range ] (bound, Logic.(is_within ==> equal (length range) count)));
      (match
         ( Models.index_sequence environment query element range position_term,
           Models.index_sequence environment query element whole_term
             (Logic.add low_term position_term) )
       with
      | Some inside, Some outside ->
          Query.add_theorem query ~because:Lemma
            (Logic.forall ~trigger:[ inside ]
               ( bound @ [ (position, Logic.Int) ],
                 Logic.(
                   is_within
                   &&& less_equal (int 0) position_term
                   &&& less position_term count ==> equal inside outside) ))
      | _ -> ());
      match
        ( Models.index_sequence environment query element whole_term position_term,
          Models.index_sequence environment query element range
            (Logic.subtract position_term low_term) )
      with
      | Some outside, Some inside ->
          Query.add_theorem query ~because:Lemma
            (Logic.forall ~trigger:[ range; outside ]
               ( bound @ [ (position, Logic.Int) ],
                 Logic.(
                   is_within &&& less_equal low_term position_term &&& less position_term high_term
                   ==> equal outside inside) ))
      | _ -> ());
  range_of sequence start stop

let apply_range (symbolic_state : State.symbolic_state) ~node (site : Invocation.site)
    ~(base_type : Types.ty) ~collection ~low ~high =
  let location = Facts.locate symbolic_state site.origin in
  let element =
    match base_type with
    | Types.Named { arguments = Types.Type element :: _; _ } -> element
    | _ when Types.is_well_known String base_type -> Types.make_builtin UInt8
    | _ -> Facts.raise_unsupported location (Range_of base_type)
  in
  let is_sequence =
    match base_type with
    | Types.Named { path; _ } -> Path.equal path Encoding.sequence_path
    | _ -> false
  in
  let model =
    if is_sequence then collection
    else
      match
        Models.find_model symbolic_state.environment symbolic_state.query base_type collection
          ~element
      with
      | Some model -> model
      | None -> Facts.raise_unsupported location (Range_of base_type)
  in
  let length = Models.make_sequence_length element model in
  let is_whole =
    match (low, high) with Logic.Integer start, None -> Z.equal start Z.zero | _ -> false
  in
  let high =
    match high with
    | Some high -> high
    | None ->
        Facts.assume symbolic_state (Logic.less_equal (Logic.int 0) length);
        length
  in
  if not is_whole then
    Obligations.oblige symbolic_state location
      (Out_of_bounds { at = Facts.quote symbolic_state.source site.origin })
      Logic.(less_equal (int 0) low &&& less_equal low high &&& less_equal high length);
  let range =
    if is_whole then model
    else
      make_sequence_range symbolic_state.environment symbolic_state.query element model ~start:low
        ~stop:high
  in
  if is_sequence then (symbolic_state, range, low, high)
  else begin
    Validity.note_place symbolic_state ~node ~origin:site.origin (Run (low, high));
    let range_type_of_site = Encoding.substitute_type symbolic_state site.type_ in
    let symbol = Logic.Symbol.Range_of base_type in
    Query.declare symbolic_state.query
      (Logic.Function
         ( symbol,
           [ Encoding.sort_of base_type; Logic.Int; Logic.Int ],
           Encoding.sort_of range_type_of_site ));
    let viewed = Logic.Apply (symbol, [ collection; low; high ]) in
    Facts.assume symbolic_state (Encoding.make_in_range range_type_of_site viewed);
    (match
       Models.find_model symbolic_state.environment symbolic_state.query range_type_of_site viewed
         ~element
     with
    | Some viewed_model -> Facts.assume symbolic_state (Logic.equal viewed_model range)
    | None -> ());
    (symbolic_state, viewed, low, high)
  end

let index_element (environment : State.environment) query element term index =
  match Models.index_sequence environment query element term index with
  | Some term -> term
  | None -> Facts.raise_unsupported Whole_definition Sequence_elements

let assume_unchanged_outside (symbolic_state : State.symbolic_state) element ~before ~after ~start
    ~stop =
  let length sequence = Models.make_sequence_length element sequence in
  let at = index_element symbolic_state.environment symbolic_state.query element in
  let limit = Query.make_fresh_name symbolic_state.query "index" in
  let index = Logic.Symbol limit in
  Facts.assume symbolic_state (Logic.equal (length after) (length before));
  Facts.assume symbolic_state
    (Logic.forall
       ( [ (limit, Logic.Int) ],
         Logic.(
           less_equal (int 0) index
           &&& less index (length before)
           ==> (less_equal start index &&& less index stop
               ||| equal (at after index) (at before index))) ))

let make_libc_number (number : Libc.number) = Logic.Symbol (Logic.Symbol.Libc_number number)

let make_buffer_capacity element term =
  Logic.Apply
    (Logic.Symbol.Capacity (Types.make_builtin Storage ~arguments:[ Type element ]), [ term ])

let make_buffer_model (builtin : Language.Builtin_type.t) element term =
  Logic.Apply (Logic.Symbol.Model (Types.make_builtin builtin ~arguments:[ Type element ]), [ term ])

let call_libc (symbolic_state : State.symbolic_state) ~(site : Invocation.site)
    (function_ : Libc.function_) operands ~changed known =
  let { Libc.parameters; at_most; _ } = Libc.make_signature function_ in
  let arguments =
    List.concat_map
      (fun (name, (passes : Libc.passes)) ->
        match passes with
        | Value _ | Elements _ | Room _ | Elements_to_change _ -> [ (name, Some passes) ]
        | Written (_, names) -> List.map (fun name -> (name, None)) names
        | Always _ | Fixed _ -> [])
      parameters
  in
  let find_value name =
    List.find_map
      (fun (position, (named, _)) -> if named = name then List.nth_opt operands position else None)
      (List.mapi (fun position argument -> (position, argument)) arguments)
  in
  let count (extent : Libc.extent) =
    match extent with
    | Counted { by; each } ->
        Option.map
          (fun value -> if each = 1 then value else Logic.multiply (Logic.int each) value)
          (find_value by)
    | Exactly elements -> Some (Logic.int elements)
    | Number number -> Some (make_libc_number number)
    | Through_zero -> None
  in
  let require requirement condition =
    Obligations.oblige symbolic_state
      (Facts.locate symbolic_state site.origin)
      (Intrinsic_requirement { at = Facts.quote symbolic_state.source site.origin; requirement })
      condition
  in
  let make_element_type scalar = Types.make_builtin (Intrinsic.convert_libc_scalar scalar) in
  let length element sequence = Models.make_sequence_length element sequence in
  List.iteri
    (fun position (_, passes) ->
      match (passes, List.nth_opt operands position, List.nth_opt changed position) with
      | ( Some ((Libc.Room (scalar, extent) | Elements_to_change (scalar, extent)) as passes),
          Some before,
          Some after ) -> (
          let element = make_element_type scalar in
          let model term = make_buffer_model Storage element term in
          let capacity term = make_buffer_capacity element term in
          Facts.assume symbolic_state
            Logic.(
              equal (length element (model after)) (length element (model before))
              &&& equal (capacity after) (capacity before));
          match (passes, count extent) with
          | Room _, counted ->
              Facts.assume symbolic_state (Logic.equal (model after) (model before));
              Option.iter
                (fun counted ->
                  require Room_written
                    (Logic.less_equal
                       (Logic.add (length element (model before)) counted)
                       (capacity before)))
                counted
          | _, Some counted ->
              require Elements_mutated (Logic.less_equal counted (length element (model before)))
          | _, None -> ())
      | Some (Libc.Elements (scalar, extent)), Some view, _ -> (
          let element = make_element_type scalar in
          let elements = make_buffer_model Storage element view in
          match count extent with
          | Some counted ->
              require Elements_read (Logic.less_equal counted (length element elements))
          | None ->
              let last = Logic.subtract (length element elements) (Logic.int 1) in
              require Ends_with_zero
                Logic.(
                  greater_equal (length element elements) (int 1)
                  &&&
                  match
                    Models.index_sequence symbolic_state.environment symbolic_state.query element
                      elements last
                  with
                  | Some last_element -> equal last_element (int 0)
                  | None -> Boolean false))
      | _ -> ())
    arguments;
  (match Option.bind at_most find_value with
  | Some bound ->
      Facts.assume symbolic_state Logic.(greater_equal known (int 0) ==> less_equal known bound)
  | None -> ());
  known

let measure_type element : Types.function_type =
  {
    inputs = [ (Language.Mode.Read, element) ];
    output = Types.Integer;
    uses = Types.no_capabilities;
    costs = [];
    modifies = [];
    may_modify_captures = false;
  }

let make_sequence_sum element term measure =
  let symbol =
    Logic.Symbol.Function
      { callee = Well_known.make_method_path Sequence_sum; type_arguments = [ Types.Type element ] }
  in
  Logic.Apply (symbol, [ term; measure ])

let make_each_sum query element relation =
  let measure = Query.make_fresh_name query "measure" in
  Logic.forall
    ( [ (measure, Encoding.sort_of (Types.Function (measure_type element))) ],
      relation
        (fun sequence -> make_sequence_sum element sequence (Logic.Symbol measure))
        (fun value ->
          Callbacks.apply_function (measure_type element) (Logic.Symbol measure) [ value ]) )

let make_empty_sequence (symbolic_state : State.symbolic_state) element =
  let empty =
    Facts.declare_fresh symbolic_state "parts"
      (Encoding.sort_of (Encoding.make_sequence_type element))
  in
  Facts.assume symbolic_state
    (Logic.equal (Models.make_sequence_length element empty) (Logic.int 0));
  Facts.assume symbolic_state
    (make_each_sum symbolic_state.query element (fun sum _ -> Logic.equal (sum empty) (Logic.int 0)));
  empty

let append_element (symbolic_state : State.symbolic_state) element shorter appended =
  let longer =
    Facts.declare_fresh symbolic_state "parts"
      (Encoding.sort_of (Encoding.make_sequence_type element))
  in
  let length = Models.make_sequence_length element shorter in
  Facts.assume symbolic_state
    Logic.(
      greater_equal length (int 0)
      &&& equal (Models.make_sequence_length element longer) (add length (int 1)));
  (match
     ( Models.index_sequence symbolic_state.environment symbolic_state.query element longer length,
       symbolic_state.bound )
   with
  | Some last, _ -> Facts.assume symbolic_state (Logic.equal last appended)
  | None, _ -> ());
  let index = Query.make_fresh_name symbolic_state.query "index" in
  (match
     ( Models.index_sequence symbolic_state.environment symbolic_state.query element longer
         (Logic.Symbol index),
       Models.index_sequence symbolic_state.environment symbolic_state.query element shorter
         (Logic.Symbol index) )
   with
  | Some after, Some before ->
      Facts.assume symbolic_state
        (Logic.forall
           ( [ (index, Logic.Int) ],
             Logic.(
               less_equal (int 0) (Symbol index)
               &&& less (Symbol index) length ==> equal after before) ))
  | _ -> ());
  Facts.assume symbolic_state
    (make_each_sum symbolic_state.query element (fun sum apply ->
         Logic.equal (sum longer) (Logic.add (sum shorter) (apply appended))));
  longer

let make_byte_order left right = Logic.Apply (Logic.Symbol.Compare_bytes_order, [ left; right ])

let find_scalar_bytes element : int option =
  match Types.find_builtin element with
  | Some (Int8 | UInt8 | Bool) -> Some 1
  | Some (Int16 | UInt16) -> Some 2
  | Some (Int32 | UInt32 | Float32 | Character) -> Some 4
  | Some (Int64 | UInt64 | Float64) -> Some 8
  | _ -> None

let make_length_in_range value =
  Logic.(less_equal (int 0) value &&& Encoding.make_in_range (Types.make_builtin Int64) value)

let model_buffer (symbolic_state : State.symbolic_state) (builtin : Language.Builtin_type.t) element
    term =
  let sequence = make_buffer_model builtin element term in
  Facts.assume symbolic_state (make_length_in_range (Models.make_sequence_length element sequence));
  sequence

let model_storage (symbolic_state : State.symbolic_state) element term =
  let sequence = model_buffer symbolic_state Storage element term in
  let capacity = make_buffer_capacity element term in
  Facts.assume symbolic_state
    Logic.(
      less_equal (Models.make_sequence_length element sequence) capacity
      &&& make_length_in_range capacity);
  sequence

let require_precondition (symbolic_state : State.symbolic_state) (site : Invocation.site)
    requirement condition =
  if symbolic_state.makes_obligations then
    Obligations.oblige symbolic_state
      (Facts.locate symbolic_state site.origin)
      (Intrinsic_requirement { at = Facts.quote symbolic_state.source site.origin; requirement })
      condition;
  State.restrict_unless_proven symbolic_state condition

let translate_buffer_operation (symbolic_state : State.symbolic_state) ~(site : Invocation.site)
    (operation : Intrinsic.buffer) element (values : State.passed list) result_type known =
  let read_passed position =
    match List.nth_opt values position with
    | Some passed -> passed
    | None ->
        Facts.raise_bug "`%s` without operand %d"
          (Intrinsic.show_operation (Buffer operation))
          position
  in
  let read_operand position = (read_passed position).term in
  let length sequence = Models.make_sequence_length element sequence in
  let capacity term = make_buffer_capacity element term in
  let storage = model_storage symbolic_state element in
  match operation with
  | Storage_model -> storage (read_operand 0)
  | Array_model ->
      let array = read_passed 0 in
      Models.make_array_model symbolic_state array.type_ array.term
  | Storage_length -> length (storage (read_operand 0))
  | Storage_capacity ->
      let buffer = read_operand 0 in
      ignore (storage buffer);
      capacity buffer
  | Compare_bytes -> make_byte_order (storage (read_operand 0)) (storage (read_operand 1))
  | Storage_as ->
      let built =
        Logic.Apply (Encoding.make_constructor_symbol result_type None, [ read_operand 0 ])
      in
      Validity.check_valid symbolic_state
        (Facts.locate symbolic_state site.origin)
        result_type built ~deep:false ~moment:Built_here;
      built
  | Storage_address -> (
      match find_scalar_bytes element with
      | Some bytes ->
          let length =
            Models.make_sequence_length element (make_buffer_model Storage element (read_operand 0))
          in
          Facts.assume symbolic_state
            Logic.(
              less_equal (add known (multiply (int bytes) length)) (Integer (Z.shift_left Z.one 64))
              &&& (greater length (int 0) ==> greater_equal known (int 1)));
          known
      | None -> known)
  | Storage_empty | Storage_with_capacity | Storage_set_capacity | Storage_lengthen
  | Storage_shorten | Storage_push | Storage_pop | Storage_insert | Storage_remove | Storage_swap
  | Storage_range | Storage_from_array | Array_from_storage | Find_byte ->
      Facts.raise_bug "`%s`, whose semantics is its contract, read as a term"
        (Intrinsic.show_operation (Buffer operation))

let translate_lend (symbolic_state : State.symbolic_state) ~(site : Invocation.site)
    (lend : Intrinsic.lend) types (values : State.passed list) =
  match (types, values) with
  | element :: _, [ container; index ] ->
      let sequence =
        match lend with Storage_at -> model_storage symbolic_state element container.term
      in
      let (_ : State.symbolic_state) =
        require_precondition symbolic_state site Element_at_index
          Logic.(
            less_equal (int 0) index.term
            &&& less index.term (Models.make_sequence_length element sequence))
      in
      index_element symbolic_state.environment symbolic_state.query element sequence index.term
  | _ ->
      Facts.raise_bug "`%s` without an element type, a container, and an index"
        (Intrinsic.show_operation (Lend lend))

let translate_runtime (symbolic_state : State.symbolic_state) ~(site : Invocation.site)
    (runtime : Intrinsic.runtime) (values : State.passed list) ~changed result_type known =
  let operands = List.map (fun (passed : State.passed) -> passed.term) values in
  match runtime with
  | Shared_update ->
      Validity.assume_valid symbolic_state result_type (Lazy.force known);
      Lazy.force known
  | Libc function_ -> call_libc symbolic_state ~site function_ operands ~changed (Lazy.force known)
  | Libc_number number -> make_libc_number number
  | System_is_os _ | System_is_architecture _ -> Logic.Symbol (Logic.Symbol.System runtime)
  | Environment_entry ->
      let byte = Types.make_builtin UInt8 in
      let model = make_buffer_model Storage byte (Lazy.force known) in
      let length = Models.make_sequence_length byte model in
      (match
         Models.index_sequence symbolic_state.environment symbolic_state.query byte model
           (Logic.Symbol (Query.make_variable "entry.index"))
       with
      | Some at ->
          Facts.assume symbolic_state
            (Logic.forall
               ( [ (Query.make_variable "entry.index", Logic.Int) ],
                 Logic.(
                   less_equal (int 0) (Symbol (Query.make_variable "entry.index"))
                   &&& less (Symbol (Query.make_variable "entry.index")) length
                   ==> not_ (equal at (int 0))) ))
      | None -> ());
      Lazy.force known
  | Handle_from | Handle_descriptor ->
      Facts.raise_bug "`%s`, whose semantics is its contract, read as a term"
        (Intrinsic.show_operation (Runtime runtime))
  | Crash | Handle_release | Run_test | Report_tests_to | Live_blocks | Coroutine_start
  | Coroutine_resume | Coroutine_suspend | Tasks_spawn | Shared_new | Shared_key ->
      Lazy.force known

let translate_intrinsic (symbolic_state : State.symbolic_state) ~(site : Invocation.site)
    (operation : Intrinsic.operation) types (values : State.passed list) ~changed result_type =
  let known = lazy (Encoding.arrive symbolic_state "result" result_type) in
  match operation with
  | Scalar scalar ->
      Operations.translate_primitive_operation symbolic_state ~site scalar types
        (List.map (fun (passed : State.passed) -> passed.term) values)
        ~arguments:(List.map (fun (passed : State.passed) -> passed.origin) values)
        ~fallback:(fun () -> Lazy.force known)
  | Buffer buffer ->
      let element =
        match (buffer, types) with
        | (Compare_bytes | Find_byte), _ -> Types.make_builtin UInt8
        | _, element :: _ -> element
        | _, [] -> Facts.raise_bug "`%s` has no element type" (Intrinsic.show_operation operation)
      in
      translate_buffer_operation symbolic_state ~site buffer element values result_type
        (Lazy.force known)
  | Lend lend -> translate_lend symbolic_state ~site lend types values
  | Runtime runtime ->
      translate_runtime symbolic_state ~site runtime values ~changed result_type known

let replace_element (symbolic_state : State.symbolic_state) element ~before ~after index part =
  let length sequence = Models.make_sequence_length element sequence in
  let at = index_element symbolic_state.environment symbolic_state.query element in
  let limit = Query.make_fresh_name symbolic_state.query "index" in
  Facts.assume symbolic_state
    (Logic.conjunction
       [ Logic.equal (length after) (length before); Logic.equal (at after index) part ]);
  Facts.assume symbolic_state
    (Logic.forall
       ( [ (limit, Logic.Int) ],
         Logic.(
           less_equal (int 0) (Symbol limit)
           &&& less (Symbol limit) (length before)
           &&& not_ (equal (Symbol limit) index)
           ==> equal (at after (Symbol limit)) (at before (Symbol limit))) ))

let keeps_potential : Intrinsic.operation -> bool = function
  | Scalar _ | Lend _
  | Buffer
      ( Storage_swap | Compare_bytes | Find_byte | Storage_length | Storage_capacity | Storage_range
      | Storage_as | Storage_model | Array_model | Storage_address )
  | Runtime
      ( Crash | Handle_from | Handle_descriptor | Run_test | Report_tests_to | Live_blocks
      | Environment_entry | Coroutine_resume | Coroutine_suspend | Shared_key | System_is_os _
      | System_is_architecture _ | Libc_number _ ) ->
      true
  | Buffer
      ( Storage_empty | Storage_with_capacity | Storage_set_capacity | Storage_lengthen
      | Storage_shorten | Storage_push | Storage_pop | Storage_insert | Storage_remove
      | Storage_from_array | Array_from_storage )
  | Runtime (Handle_release | Coroutine_start | Tasks_spawn | Shared_new | Shared_update | Libc _)
    ->
      false

let make_buffer_slack (ty : Types.ty) term = Logic.Apply (Logic.Symbol.Slack ty, [ term ])

let find_sequence_element (symbolic_state : State.symbolic_state) (sequence : Types.ty) =
  match Types.strip_view sequence with
  | Types.Named { arguments = Types.Type element :: _; _ } ->
      Encoding.substitute_type symbolic_state element
  | text when Types.is_well_known String text -> Types.make_builtin UInt8
  | _ -> Facts.raise_bug "an element of `%s`, which is no sequence" (Types.show sequence)

let find_sequence_model (symbolic_state : State.symbolic_state) (sequence : Types.ty) term =
  match sequence with
  | Types.Named { path; _ } when Well_known.find_builtin_type path = Some Array ->
      Models.make_array_model symbolic_state sequence term
  | _ -> (
      match
        Models.find_model symbolic_state.environment symbolic_state.query sequence term
          ~element:(find_sequence_element symbolic_state sequence)
      with
      | Some model -> model
      | None -> Facts.raise_unsupported Whole_definition (Elements_of sequence))

let oblige_in_bounds (symbolic_state : State.symbolic_state) ~origin condition =
  Obligations.oblige symbolic_state
    (Facts.locate symbolic_state origin)
    (Out_of_bounds { at = Facts.quote symbolic_state.source origin })
    condition

let read_sequence_element (symbolic_state : State.symbolic_state) (sequence : Types.ty) term index
    ~node ~origin =
  let element = find_sequence_element symbolic_state sequence in
  let model = find_sequence_model symbolic_state sequence term in
  let is_in_bounds =
    Logic.(less_equal (int 0) index &&& less index (Models.make_sequence_length element model))
  in
  oblige_in_bounds symbolic_state ~origin is_in_bounds;
  Validity.note_place symbolic_state ~node ~origin (One index);
  let read = index_element symbolic_state.environment symbolic_state.query element model index in
  let defined = State.restrict_unless_proven symbolic_state is_in_bounds in
  Facts.assume defined (Encoding.make_in_range element read);
  Validity.assume_valid defined element read;
  read

let write_sequence (symbolic_state : State.symbolic_state) (sequence : Types.ty) before ~write_model
    =
  let element = find_sequence_element symbolic_state sequence in
  let after =
    match (sequence, Encoding.find_constructors symbolic_state.environment sequence) with
    | Types.Named { path; _ }, _ when Well_known.find_builtin_type path = Some Array ->
        let after = Encoding.arrive symbolic_state "changed" sequence in
        write_model
          ~before:(Models.make_array_model symbolic_state sequence before)
          ~after:(Models.make_array_model symbolic_state sequence after);
        after
    | _, Some [ (None, [ (field, buffer_type) ]) ] ->
        let buffer = Encoding.select_field symbolic_state.environment sequence None field before in
        let written = Encoding.arrive symbolic_state "changed" buffer_type in
        if Option.is_none (Encoding.find_storage_element buffer_type) then
          Facts.raise_bug "the field of `%s` is no buffer" (Types.show sequence);
        write_model
          ~before:(make_buffer_model Storage element buffer)
          ~after:(make_buffer_model Storage element written);
        Facts.assume symbolic_state
          (Logic.equal (make_buffer_capacity element written) (make_buffer_capacity element buffer));
        let after = Logic.Apply (Encoding.make_constructor_symbol sequence None, [ written ]) in
        write_model
          ~before:(find_sequence_model symbolic_state sequence before)
          ~after:(find_sequence_model symbolic_state sequence after);
        after
    | _, None ->
        let after = Encoding.arrive symbolic_state "changed" sequence in
        write_model
          ~before:(find_sequence_model symbolic_state sequence before)
          ~after:(find_sequence_model symbolic_state sequence after);
        Facts.assume symbolic_state
          (Logic.equal (make_buffer_slack sequence after) (make_buffer_slack sequence before));
        after
    | _, Some _ -> Facts.raise_bug "a sequence `%s` with more than one field" (Types.show sequence)
  in
  Validity.assume_valid symbolic_state sequence after;
  after

let write_sequence_element (symbolic_state : State.symbolic_state) (sequence : Types.ty) before
    index part =
  let element = find_sequence_element symbolic_state sequence in
  write_sequence symbolic_state sequence before ~write_model:(fun ~before ~after ->
      replace_element symbolic_state element ~before ~after index part)

let write_sequence_range (symbolic_state : State.symbolic_state) (sequence : Types.ty) before ~start
    ~stop ~(range_type : Types.ty) range =
  let element = find_sequence_element symbolic_state sequence in
  let range_model = find_sequence_model symbolic_state range_type range in
  write_sequence symbolic_state sequence before ~write_model:(fun ~before ~after ->
      assume_unchanged_outside symbolic_state element ~before ~after ~start ~stop;
      Facts.assume symbolic_state
        (Logic.equal
           (make_sequence_range symbolic_state.environment symbolic_state.query element after ~start
              ~stop)
           range_model);
      let replaced =
        make_sequence_range symbolic_state.environment symbolic_state.query element before ~start
          ~stop
      in
      Facts.assume symbolic_state
        (make_each_sum symbolic_state.query element (fun sum _ ->
             Logic.equal
               (Logic.add (sum after) (sum replaced))
               (Logic.add (sum before) (sum range_model)))))

let replace_elements (symbolic_state : State.symbolic_state) (sequence : Types.ty) before =
  let element = find_sequence_element symbolic_state sequence in
  let keep_length ~before ~after =
    Facts.assume symbolic_state
      (Logic.equal
         (Models.make_sequence_length element after)
         (Models.make_sequence_length element before))
  in
  if Types.is_builtin Storage sequence then begin
    let after = Encoding.arrive symbolic_state "changed" sequence in
    keep_length
      ~before:(make_buffer_model Storage element before)
      ~after:(make_buffer_model Storage element after);
    Facts.assume symbolic_state
      (Logic.equal (make_buffer_capacity element after) (make_buffer_capacity element before));
    after
  end
  else write_sequence symbolic_state sequence before ~write_model:keep_length

let havoc_modified_parts (symbolic_state : State.symbolic_state) type_ before parts =
  List.fold_left
    (fun whole (part : Types.modified) ->
      Option.bind whole (fun whole ->
          Encoding.replace_part symbolic_state.environment type_ whole part.field_path
            (fun part_type before ->
              if part.is_elements then replace_elements symbolic_state part_type before
              else Encoding.arrive symbolic_state "changed" part_type)))
    (Some before) parts
