type kind = Equal | Encode | Hash | Ordered | Default | Serialize | Deserialize

let find_kind (trait : Path.t) =
  if Well_known.is Equal trait then Some Equal
  else if Well_known.is Hash trait then Some Hash
  else if Well_known.is Ordered trait then Some Ordered
  else if Well_known.is Default trait then Some Default
  else if Well_known.is Serialize trait then Some Serialize
  else if Well_known.is Deserialize trait then Some Deserialize
  else None

type builder = { mutable spans : Source.Definition_span.t list; mutable count : int }

let make_builder () = { spans = []; count = 0 }

let allocate_id builder span =
  let id = builder.count in
  builder.count <- id + 1;
  builder.spans <- span :: builder.spans;
  id

let finish_item (type_item : Syntax.definition Syntax.item) builder value : _ Syntax.item =
  {
    base = type_item.base;
    stop = type_item.stop;
    value;
    positions = { spans = Array.of_list (List.rev builder.spans); syntax_errors = [] };
  }

type writer = { builder : builder; span : Source.Definition_span.t }

let id writer = allocate_id writer.builder writer.span
let node writer kind : _ Syntax.node = { kind; id = id writer }
let make_name writer ~case text : Syntax.name = { text; case; id = id writer }
let lower_name writer text = make_name writer ~case:Lower text
let upper_name writer text = make_name writer ~case:Upper text
let unwritable_sink_parameter = "Derived_Sink"
let unwritable_source_parameter = "Derived_Source"

let resolved_path writer (path : Path.t) : Syntax.path =
  { modules = []; last = upper_name writer (Path.show_name path); resolved = Some path }

let resolved_path_type writer ?(arguments = []) (path : Path.t) : Syntax.path_type =
  { path = resolved_path writer path; arguments; id = id writer }

let resolved_type writer ?(arguments = []) (path : Path.t) : Syntax.type_expression =
  node writer (Syntax.Path_type (resolved_path_type writer ~arguments path))

let well_known_type writer ?(arguments = []) known =
  resolved_type writer ~arguments (Well_known.make_path known)

let builtin_type writer builtin = resolved_type writer (Well_known.make_builtin_type_path builtin)
let self_type writer : Syntax.type_expression = node writer (Syntax.Self_type None)

let parameter_type writer (name : Syntax.name) : Syntax.type_expression =
  node writer
    (Syntax.Path_type
       { path = { modules = []; last = name; resolved = None }; arguments = []; id = id writer })

let rec clone_name writer (written : Syntax.name) : Syntax.name = { written with id = id writer }

and clone_path writer (path : Syntax.path) : Syntax.path =
  {
    modules = List.map (clone_name writer) path.modules;
    last = clone_name writer path.last;
    resolved = path.resolved;
  }

and clone_path_type writer (path_type : Syntax.path_type) : Syntax.path_type =
  {
    path = clone_path writer path_type.path;
    arguments = List.map (clone_type_argument writer) path_type.arguments;
    id = id writer;
  }

and clone_type_argument writer : Syntax.type_argument -> Syntax.type_argument = function
  | Type_argument type_ -> Type_argument (clone_type_expression writer type_)
  | Count (value, _) -> Count (value, id writer)
  | Count_name name -> Count_name (clone_name writer name)
  | Constraint (name, type_) ->
      Constraint (clone_name writer name, clone_type_expression writer type_)

and clone_type_expression writer (type_ : Syntax.type_expression) : Syntax.type_expression =
  node writer
    (match type_.kind with
    | Path_type path -> Syntax.Path_type (clone_path_type writer path)
    | Self_type name -> Self_type (Option.map (clone_name writer) name)
    | Associated (base, member) -> Associated (clone_name writer base, clone_name writer member)
    | Function_type { parameters; return_type; clauses = _; may_modify_captures = _ } ->
        Function_type
          {
            parameters =
              List.map
                (fun (parameter : Syntax.function_parameter) : Syntax.function_parameter ->
                  {
                    name = Option.map (clone_name writer) parameter.name;
                    mode = parameter.mode;
                    type_ = clone_type_expression writer parameter.type_;
                  })
                parameters;
            return_type = Option.map (clone_type_expression writer) return_type;
            clauses = [];
            may_modify_captures = false;
          }
    | Tuple_type elements -> Tuple_type (List.map (clone_type_expression writer) elements)
    | View_type inner -> View_type (clone_type_expression writer inner)
    | Type_error -> Type_error)

and clone_generic writer ~extra_bound (parameter : Syntax.generic_parameter) :
    Syntax.generic_parameter =
  node writer
    (match parameter.kind with
    | Type_parameter (name, bounds) ->
        let cloned_bounds = List.map (clone_path_type writer) bounds in
        let bounds =
          match extra_bound with
          | Some trait -> cloned_bounds @ [ resolved_path_type writer trait ]
          | None -> cloned_bounds
        in
        Syntax.Type_parameter (clone_name writer name, bounds)
    | Value_parameter (name, type_) ->
        Value_parameter (clone_name writer name, clone_type_expression writer type_)
    | Generic_error -> Generic_error)

let expression writer kind : Syntax.expression = node writer kind
let statement writer kind : Syntax.statement = node writer kind
let pattern writer kind : Syntax.pattern = node writer kind
let local writer text = expression writer (Name (lower_name writer text))
let member writer base text = expression writer (Member (base, lower_name writer text))
let own_expression writer inner = expression writer (Mode (Own, inner))
let mut_expression writer inner = expression writer (Mode (Mut, inner))
let argument ?label value : Syntax.argument = { label; value }
let call writer callee arguments = expression writer (Call (callee, arguments))

let resolved_expression writer ?variant (path : Path.t) =
  let name =
    match variant with
    | Some variant -> upper_name writer variant
    | None -> make_name writer ~case:Upper (Path.show_name path)
  in
  expression writer (Resolved { name; path; variant })

let resolved_function_expression writer (path : Path.t) =
  expression writer
    (Resolved { name = lower_name writer (Path.show_name path); path; variant = None })

let well_known_variant writer variant =
  resolved_expression writer ~variant:(Well_known.show_variant variant)
    (Well_known.make_variant_type_path variant)

let string_literal writer value : Syntax.expression =
  let literal : Syntax.string_literal =
    { tag = None; form = Ordinary; first = { value; id = id writer }; rest = []; id = id writer }
  in
  expression writer (String literal)

let block writer statements : Syntax.block = { statements; id = id writer }

let expression_block writer value : Syntax.block =
  block writer [ statement writer (Expression value) ]

let arm writer patterns value : Syntax.arm =
  { patterns; guard = None; body = statement writer (Expression value); id = id writer }

let block_arm writer patterns body : Syntax.arm =
  {
    patterns;
    guard = None;
    body = statement writer (Expression (expression writer (Block body)));
    id = id writer;
  }

let match_on writer scrutinee arms = expression writer (Match { scrutinees = [ scrutinee ]; arms })

let let_statement writer ?annotation name value =
  statement writer
    (Let
       {
         is_var = false;
         pattern = pattern writer (Binding (lower_name writer name));
         annotation;
         value;
         else_ = None;
       })

let var_statement writer ?annotation name value =
  statement writer
    (Let
       {
         is_var = true;
         pattern = pattern writer (Binding (lower_name writer name));
         annotation;
         value;
         else_ = None;
       })

let wildcard_statement writer value =
  statement writer
    (Let
       { is_var = false; pattern = pattern writer Wildcard; annotation = None; value; else_ = None })

let binary writer operator left right =
  expression writer (Binary { operator; operator_id = id writer; left; right })

let call_trait_method writer trait method_ arguments =
  call writer
    (member writer (resolved_expression writer (Well_known.make_path trait)) method_)
    arguments

type field_info = { name : string; type_ : Syntax.type_expression; has_default : bool }
type variant_info = { variant_name : string; fields : field_info list option }

type shape =
  | Record of { is_tuple : bool; fields : field_info list }
  | Sum of variant_info list
  | No_body

let extract_fields (fields : Syntax.field list) : field_info list option =
  let rec collect collected = function
    | [] -> Some (List.rev collected)
    | (field : Syntax.field) :: rest -> (
        match field.kind with
        | Field_declaration { name; type_; default } ->
            collect
              ({ name = name.text; type_; has_default = Option.is_some default } :: collected)
              rest
        | Field_error -> None)
  in
  collect [] fields

let extract_shape ~is_tuple (body : Syntax.type_body) =
  match body with
  | Type_todo -> No_body
  | Fields fields -> (
      match extract_fields fields with
      | Some fields -> Record { is_tuple; fields }
      | None -> No_body)
  | Variants variants -> (
      let rec collect collected = function
        | [] -> Some (List.rev collected)
        | (variant : Syntax.variant) :: rest -> (
            match variant.fields with
            | None ->
                collect ({ variant_name = variant.name.text; fields = None } :: collected) rest
            | Some fields -> (
                match extract_fields fields with
                | Some fields ->
                    collect
                      ({ variant_name = variant.name.text; fields = Some fields } :: collected)
                      rest
                | None -> None))
      in
      match collect [] variants with Some variants -> Sum variants | None -> No_body)

let variant_pattern writer ~prefix (variant : variant_info) : Syntax.pattern =
  pattern writer
    (Variant
       {
         name = upper_name writer variant.variant_name;
         fields =
           Option.map
             (List.mapi (fun index (field : field_info) ->
                  node writer
                    (Syntax.Named_field
                       ( lower_name writer field.name,
                         pattern writer
                           (Binding (lower_name writer (Printf.sprintf "%s%d" prefix index))) ))))
             variant.fields;
       })

let record_field_place writer base (field : field_info) = member writer base field.name

let bound_variant_places writer ~prefix (variant : variant_info) =
  List.mapi
    (fun index (field : field_info) -> (field, local writer (Printf.sprintf "%s%d" prefix index)))
    (Option.value variant.fields ~default:[])

let is_fieldless (variant : variant_info) =
  match variant.fields with None | Some [] -> true | Some _ -> false

let is_fieldless_sum (variants : variant_info list) = List.for_all is_fieldless variants

let build_discriminant writer value =
  call writer
    (resolved_function_expression writer (Intrinsic.make_operation_path (Scalar Discriminant)))
    [ argument value ]

let build_pair_variant_arm writer ~combine ~mismatch (variant : variant_info) =
  let mine = bound_variant_places writer ~prefix:"__derived_mine_" variant in
  let theirs = bound_variant_places writer ~prefix:"__derived_theirs_" variant in
  let pairs = List.map2 (fun (field, left) (_, right) -> (field, left, right)) mine theirs in
  arm writer
    [ variant_pattern writer ~prefix:"__derived_mine_" variant ]
    (match_on writer (local writer "other")
       (arm writer [ variant_pattern writer ~prefix:"__derived_theirs_" variant ] (combine pairs)
       ::
       (match mismatch with
       | Some make_fallback -> [ arm writer [ pattern writer Wildcard ] (make_fallback ()) ]
       | None -> [])))

let build_same_variant_match writer variants ~combine ~make_fieldless ~make_mismatch =
  let payload_arms =
    List.filter_map
      (fun variant ->
        if is_fieldless variant then None
        else Some (build_pair_variant_arm writer ~combine ~mismatch:(Some make_mismatch) variant))
      variants
  in
  let wildcard =
    if List.exists is_fieldless variants then
      [ arm writer [ pattern writer Wildcard ] (make_fieldless ()) ]
    else []
  in
  match_on writer (expression writer Self_value) (payload_arms @ wildcard)

let with_discriminant_bindings writer ~body =
  let mine = "__derived_mine_discriminant" and theirs = "__derived_theirs_discriminant" in
  let compare_discriminants comparison =
    binary writer (Comparison comparison) (local writer mine) (local writer theirs)
  in
  expression writer
    (Block
       (block writer
          [
            let_statement writer mine (build_discriminant writer (expression writer Self_value));
            let_statement writer theirs (build_discriminant writer (local writer "other"));
            statement writer (Expression (body compare_discriminants));
          ]))

let record_field_pairs writer fields =
  List.map
    (fun field ->
      ( field,
        record_field_place writer (expression writer Self_value) field,
        record_field_place writer (local writer "other") field ))
    fields

let build_equal_body writer shape =
  let compare_pairs pairs =
    match
      List.map
        (fun (_, left, right) ->
          call_trait_method writer Equal "equal" [ argument left; argument right ])
        pairs
    with
    | [] -> expression writer True
    | first :: rest -> List.fold_left (binary writer (Connective And)) first rest
  in
  match shape with
  | No_body -> expression writer True
  | Record { fields; _ } -> compare_pairs (record_field_pairs writer fields)
  | Sum [ variant ] ->
      match_on writer (expression writer Self_value)
        [ build_pair_variant_arm writer ~combine:compare_pairs ~mismatch:None variant ]
  | Sum variants ->
      with_discriminant_bindings writer ~body:(fun compare_discriminants ->
          if is_fieldless_sum variants then compare_discriminants Equal
          else
            let same_variant =
              build_same_variant_match writer variants ~combine:compare_pairs
                ~make_fieldless:(fun () -> expression writer True)
                ~make_mismatch:(fun () -> expression writer False)
            in
            expression writer
              (If
                 {
                   condition = compare_discriminants Not_equal;
                   then_ = expression_block writer (expression writer False);
                   else_ = Some (expression_block writer same_variant);
                 }))

type subject = Self_subject | Named_subject of string

let build_subject writer = function
  | Self_subject -> expression writer Self_value
  | Named_subject name -> local writer name

let encode writer value = call_trait_method writer Encode "encoding" [ argument value ]

let build_no_words writer =
  call writer
    (member writer
       (expression writer
          (Bracket
             ( resolved_expression writer (Well_known.make_path Sequence),
               [ Item_type (builtin_type writer UInt64) ] )))
       "empty")
    []

let build_concatenation writer = function
  | [] -> build_no_words writer
  | first :: rest ->
      List.fold_left
        (fun joined encoding ->
          call writer (member writer joined "concatenate") [ argument (encoding ()) ])
        (first ()) rest

let list_field_values writer subject fields =
  List.map (fun field () -> record_field_place writer (build_subject writer subject) field) fields

let list_bound_values writer ~prefix count =
  List.init count (fun index () -> local writer (Printf.sprintf "%s%d" prefix index))

let list_encodings writer values = List.map (fun value () -> encode writer (value ())) values
let count_fields (variant : variant_info) = List.length (Option.value variant.fields ~default:[])

let build_discriminant_encoding writer subject =
  encode writer (build_discriminant writer (build_subject writer subject))

let build_payload_encoding writer subject ~prefix variants =
  let payload_arms =
    List.filter_map
      (fun variant ->
        if is_fieldless variant then None
        else
          Some
            (arm writer
               [ variant_pattern writer ~prefix variant ]
               (build_concatenation writer
                  (list_encodings writer (list_bound_values writer ~prefix (count_fields variant))))))
      variants
  in
  let wildcard =
    if List.exists is_fieldless variants then
      [ arm writer [ pattern writer Wildcard ] (build_no_words writer) ]
    else []
  in
  match_on writer (build_subject writer subject) (payload_arms @ wildcard)

let build_encoding_of writer subject ~prefix = function
  | No_body -> build_no_words writer
  | Record { fields; _ } ->
      build_concatenation writer (list_encodings writer (list_field_values writer subject fields))
  | Sum variants when is_fieldless_sum variants -> build_discriminant_encoding writer subject
  | Sum variants ->
      call writer
        (member writer (build_discriminant_encoding writer subject) "concatenate")
        [ argument (build_payload_encoding writer subject ~prefix variants) ]

let bound_prefix = "__derived_mine_"

let build_encoding_body writer shape =
  build_encoding_of writer Self_subject ~prefix:bound_prefix shape

let call_theorem writer known arguments =
  statement writer
    (Expression
       (call writer (resolved_function_expression writer (Well_known.make_path known)) arguments))

let with_proof writer hints value =
  match hints with
  | [] -> value
  | _ ->
      expression writer
        (Block
           (block writer
              [ statement writer (Proof (block writer hints)); statement writer (Expression value) ]))

let list_prefixes encodings =
  let rec list_from prefix = function
    | [] -> []
    | encoding :: rest -> (prefix, encoding) :: list_from (prefix @ [ encoding ]) rest
  in
  match encodings with [] -> [] | first :: rest -> list_from [ first ] rest

let list_concatenation_hints writer ~base encodings =
  match encodings with
  | [] -> [ call_theorem writer After_no_words [ argument (base ()) ] ]
  | _ ->
      List.map
        (fun (prefix, encoding) ->
          call_theorem writer After_concatenation
            [
              argument (base ());
              argument ~label:(lower_name writer "first") (build_concatenation writer prefix);
              argument ~label:(lower_name writer "second") (encoding ());
            ])
        (list_prefixes encodings)

let build_hashes writer ~base values =
  List.fold_left
    (fun state value ->
      call_trait_method writer Hash "hash" [ argument (value ()); argument state ])
    (base ()) values

let build_hash_of_values writer ~base values =
  with_proof writer
    (list_concatenation_hints writer ~base (list_encodings writer values))
    (build_hashes writer ~base values)

let build_hash_body writer shape =
  let hasher () = local writer "hasher" in
  let discriminant () = build_discriminant writer (expression writer Self_value) in
  match shape with
  | No_body -> hasher ()
  | Record { fields; _ } ->
      build_hash_of_values writer ~base:hasher (list_field_values writer Self_subject fields)
  | Sum variants when is_fieldless_sum variants -> build_hashes writer ~base:hasher [ discriminant ]
  | Sum variants ->
      let tagged_name = "__derived_tagged" in
      let tagged () = local writer tagged_name in
      let payload_arms =
        List.filter_map
          (fun variant ->
            if is_fieldless variant then None
            else
              Some
                (arm writer
                   [ variant_pattern writer ~prefix:bound_prefix variant ]
                   (build_hash_of_values writer ~base:tagged
                      (list_bound_values writer ~prefix:bound_prefix (count_fields variant)))))
          variants
      in
      let wildcard =
        if List.exists is_fieldless variants then
          [ arm writer [ pattern writer Wildcard ] (build_hash_of_values writer ~base:tagged []) ]
        else []
      in
      expression writer
        (Block
           (block writer
              [
                let_statement writer tagged_name (build_hashes writer ~base:hasher [ discriminant ]);
                statement writer
                  (Proof
                     (block writer
                        [
                          call_theorem writer After_concatenation
                            [
                              argument (hasher ());
                              argument ~label:(lower_name writer "first")
                                (build_discriminant_encoding writer Self_subject);
                              argument ~label:(lower_name writer "second")
                                (build_payload_encoding writer Self_subject ~prefix:bound_prefix
                                   variants);
                            ];
                        ]));
                statement writer
                  (Expression
                     (match_on writer (expression writer Self_value) (payload_arms @ wildcard)));
              ]))

let first_prefix = "__derived_first_"
let second_prefix = "__derived_second_"

let conjoin writer = function
  | [] -> expression writer True
  | first :: rest ->
      List.fold_left (fun all each -> binary writer (Connective And) all each) first rest

let build_equalities writer first_values second_values =
  List.map2
    (fun first_value second_value () ->
      binary writer (Comparison Equal) (first_value ()) (second_value ()))
    first_values second_values

type encoding_law = Agreement | Injective | Prefix_free

let call_concatenation_divergence writer ~first_head ~second_head ~first_tail ~second_tail =
  call_theorem writer Concatenation_preserves_divergence
    [
      argument first_head;
      argument ~label:(lower_name writer "second_head") second_head;
      argument ~label:(lower_name writer "first_tail") first_tail;
      argument ~label:(lower_name writer "second_tail") second_tail;
    ]

let call_join_encodings writer ~are_heads_equal ~are_tails_equal ~first_head ~second_head
    ~first_tail ~second_tail =
  call_theorem writer Join_encodings_preserves_laws
    [
      argument are_heads_equal;
      argument ~label:(lower_name writer "are_tails_equal") are_tails_equal;
      argument ~label:(lower_name writer "first_head") first_head;
      argument ~label:(lower_name writer "second_head") second_head;
      argument ~label:(lower_name writer "first_tail") first_tail;
      argument ~label:(lower_name writer "second_tail") second_tail;
    ]

let list_encoding_step_hints writer ~uses_equality ~first_values ~second_values =
  let first_encodings = list_encodings writer first_values
  and second_encodings = list_encodings writer second_values
  and equalities = build_equalities writer first_values second_values in
  let rec walk first_prefix second_prefix equality_prefix = function
    | first_encoding :: first_rest, second_encoding :: second_rest, equal :: equal_rest ->
        let first_head = build_concatenation writer first_prefix
        and second_head = build_concatenation writer second_prefix
        and first_tail = first_encoding ()
        and second_tail = second_encoding () in
        let step =
          if uses_equality then
            call_join_encodings writer
              ~are_heads_equal:(conjoin writer (List.map (fun build -> build ()) equality_prefix))
              ~are_tails_equal:(equal ()) ~first_head ~second_head ~first_tail ~second_tail
          else
            call_concatenation_divergence writer ~first_head ~second_head ~first_tail ~second_tail
        in
        step
        :: walk
             (first_prefix @ [ first_encoding ])
             (second_prefix @ [ second_encoding ])
             (equality_prefix @ [ equal ])
             (first_rest, second_rest, equal_rest)
    | _ -> []
  in
  match (first_encodings, second_encodings, equalities) with
  | first_encoding :: first_rest, second_encoding :: second_rest, equal :: equal_rest ->
      walk [ first_encoding ] [ second_encoding ] [ equal ] (first_rest, second_rest, equal_rest)
  | _ -> []

let build_encoding_law_proof writer law shape =
  let first = Named_subject "first" and second = Named_subject "second" in
  let uses_equality = law <> Prefix_free in
  match shape with
  | No_body -> []
  | Sum variants when is_fieldless_sum variants -> []
  | Record _ when law = Agreement -> []
  | Record { fields; _ } ->
      let first_values = list_field_values writer first fields
      and second_values = list_field_values writer second fields in
      list_encoding_step_hints writer ~uses_equality ~first_values ~second_values
  | Sum variants ->
      let empty_arm () = block_arm writer [ pattern writer Wildcard ] (block writer []) in
      let list_other_variant_arms () = if List.length variants > 1 then [ empty_arm () ] else [] in
      let same_variant_arm variant =
        let count = count_fields variant in
        let first_values = list_bound_values writer ~prefix:first_prefix count
        and second_values = list_bound_values writer ~prefix:second_prefix count in
        let first_encodings = list_encodings writer first_values
        and second_encodings = list_encodings writer second_values
        and equalities = build_equalities writer first_values second_values in
        let first_head = build_discriminant_encoding writer first
        and second_head = build_discriminant_encoding writer second
        and first_tail = build_concatenation writer first_encodings
        and second_tail = build_concatenation writer second_encodings in
        let final_step =
          if uses_equality then
            call_join_encodings writer
              ~are_heads_equal:
                (binary writer (Comparison Equal)
                   (build_discriminant writer (local writer "first"))
                   (build_discriminant writer (local writer "second")))
              ~are_tails_equal:(conjoin writer (List.map (fun build -> build ()) equalities))
              ~first_head ~second_head ~first_tail ~second_tail
          else
            call_concatenation_divergence writer ~first_head ~second_head ~first_tail ~second_tail
        in
        let hints =
          list_encoding_step_hints writer ~uses_equality ~first_values ~second_values
          @ [ final_step ]
        in
        arm writer
          [ variant_pattern writer ~prefix:first_prefix variant ]
          (match_on writer (local writer "second")
             (block_arm writer
                [ variant_pattern writer ~prefix:second_prefix variant ]
                (block writer hints)
             :: list_other_variant_arms ()))
      in
      let fieldless_arm =
        if List.exists is_fieldless variants then
          [
            block_arm writer
              [ pattern writer Wildcard ]
              (block writer
                 (if law = Agreement then []
                  else
                    [
                      call_concatenation_divergence writer
                        ~first_head:(build_discriminant_encoding writer first)
                        ~second_head:(build_discriminant_encoding writer second)
                        ~first_tail:(build_no_words writer) ~second_tail:(build_no_words writer);
                    ]));
          ]
        else []
      in
      let same_discriminant =
        match_on writer (local writer "first")
          (List.map same_variant_arm
             (List.filter (fun variant -> not (is_fieldless variant)) variants)
          @ fieldless_arm)
      in
      let different_discriminants =
        if law = Agreement then []
        else
          [
            call_concatenation_divergence writer
              ~first_head:(build_discriminant_encoding writer first)
              ~second_head:(build_discriminant_encoding writer second)
              ~first_tail:(build_payload_encoding writer first ~prefix:first_prefix variants)
              ~second_tail:(build_payload_encoding writer second ~prefix:second_prefix variants);
          ]
      in
      [
        statement writer
          (Expression
             (expression writer
                (If
                   {
                     condition =
                       binary writer (Comparison Equal)
                         (build_discriminant writer (local writer "first"))
                         (build_discriminant writer (local writer "second"));
                     then_ = block writer [ statement writer (Expression same_discriminant) ];
                     else_ =
                       (match different_discriminants with
                       | [] -> None
                       | statements -> Some (block writer statements));
                   })));
      ]

let build_compare_body ?(uses_then = false) writer ~(trait : Well_known.t) ~method_ shape =
  let ordering variant = well_known_variant writer variant in
  let rec compare_pairs = function
    | [] -> ordering Ordering_equal
    | [ (_, left, right) ] ->
        call_trait_method writer trait method_ [ argument left; argument right ]
    | (_, left, right) :: rest ->
        let head = call_trait_method writer trait method_ [ argument left; argument right ] in
        if uses_then then call writer (member writer head "then") [ argument (compare_pairs rest) ]
        else
          match_on writer head
            [
              arm writer
                [ pattern writer (Variant { name = upper_name writer "Equal"; fields = None }) ]
                (compare_pairs rest);
              arm writer
                [ pattern writer (Binding (lower_name writer "__derived_order")) ]
                (local writer "__derived_order");
            ]
  in
  match shape with
  | No_body -> ordering Ordering_equal
  | Record { fields; _ } -> compare_pairs (record_field_pairs writer fields)
  | Sum [ variant ] ->
      match_on writer (expression writer Self_value)
        [ build_pair_variant_arm writer ~combine:compare_pairs ~mismatch:None variant ]
  | Sum variants ->
      with_discriminant_bindings writer ~body:(fun compare_discriminants ->
          let same_variant =
            if is_fieldless_sum variants then ordering Ordering_equal
            else
              build_same_variant_match writer variants ~combine:compare_pairs
                ~make_fieldless:(fun () -> ordering Ordering_equal)
                ~make_mismatch:(fun () -> ordering Ordering_equal)
          in
          expression writer
            (If
               {
                 condition = compare_discriminants Less;
                 then_ = expression_block writer (ordering Ordering_less);
                 else_ =
                   Some
                     (expression_block writer
                        (expression writer
                           (If
                              {
                                condition = compare_discriminants Greater;
                                then_ = expression_block writer (ordering Ordering_greater);
                                else_ = Some (expression_block writer same_variant);
                              })));
               }))

let make_type_constructor writer ~type_path ~(generics : Syntax.generic_parameter list) ?variant ()
    =
  let type_arguments =
    List.filter_map
      (fun (parameter : Syntax.generic_parameter) ->
        match parameter.kind with
        | Type_parameter (name, _) ->
            Some (Syntax.Item_type (parameter_type writer (clone_name writer name)))
        | Value_parameter (name, _) -> Some (Syntax.Item (local writer name.text))
        | Generic_error -> None)
      generics
  in
  match (variant, type_arguments) with
  | None, [] -> resolved_expression writer type_path
  | None, items -> expression writer (Bracket (resolved_expression writer type_path, items))
  | Some variant_name, [] -> resolved_expression writer ~variant:variant_name type_path
  | Some variant_name, items ->
      expression writer
        (Member
           ( expression writer (Bracket (resolved_expression writer type_path, items)),
             upper_name writer variant_name ))

let build_default_body writer ~type_path ~generics shape =
  match shape with
  | Record { is_tuple; fields } ->
      let constructor = make_type_constructor writer ~type_path ~generics () in
      let arguments =
        if is_tuple then
          List.map (fun _ -> argument (call_trait_method writer Default "default" [])) fields
        else
          List.filter_map
            (fun (field : field_info) ->
              if field.has_default then None
              else
                Some
                  (argument ~label:(lower_name writer field.name)
                     (call_trait_method writer Default "default" [])))
            fields
      in
      call writer constructor arguments
  | Sum _ | No_body -> expression writer Todo

let build_serialize_body writer shape =
  let sink_mut () = mut_expression writer (local writer "sink") in
  let call_sink method_ arguments =
    statement writer
      (Expression
         (mut_expression writer
            (call writer (member writer (local writer "sink") method_) arguments)))
  in
  let serialize_field ((field : field_info), place) =
    [
      call_sink "field" [ argument (string_literal writer field.name) ];
      statement writer
        (Expression
           (call_trait_method writer Serialize "serialize"
              [ argument place; argument (sink_mut ()) ]));
    ]
  in
  let count_argument count = argument (expression writer (Integer (Z.of_int count))) in
  match shape with
  | No_body -> block writer []
  | Record { fields; _ } ->
      let places =
        List.map
          (fun field -> (field, record_field_place writer (expression writer Self_value) field))
          fields
      in
      block writer
        (call_sink "begin_record" [ count_argument (List.length places) ]
         :: List.concat_map serialize_field places
        @ [ call_sink "end_record" [] ])
  | Sum variants ->
      block writer
        [
          statement writer
            (Expression
               (match_on writer (expression writer Self_value)
                  (List.map
                     (fun (variant : variant_info) ->
                       let places = bound_variant_places writer ~prefix:"__derived_mine_" variant in
                       let body =
                         block writer
                           (call_sink "begin_variant"
                              [
                                argument (string_literal writer variant.variant_name);
                                argument ~label:(lower_name writer "length")
                                  (expression writer (Integer (Z.of_int (List.length places))));
                              ]
                            :: List.concat_map serialize_field places
                           @ [ call_sink "end_variant" [] ])
                       in
                       block_arm writer
                         [ variant_pattern writer ~prefix:"__derived_mine_" variant ]
                         body)
                     variants)));
        ]

let build_deserialize_body writer ~resolve_type ~type_parameters ~type_path ~generics shape =
  let source_mut () = mut_expression writer (local writer "source") in
  let source_type () = parameter_type writer (upper_name writer unwritable_source_parameter) in
  let try_expression inner = expression writer (Try inner) in
  let call_source method_ arguments =
    mut_expression writer (call writer (member writer (local writer "source") method_) arguments)
  in
  let try_call_source method_ arguments =
    mut_expression writer
      (try_expression (call writer (member writer (local writer "source") method_) arguments))
  in
  let source_remaining () = call writer (member writer (local writer "source") "remaining") [] in
  let old_source_remaining () =
    call writer (local writer "old") [ argument (source_remaining ()) ]
  in
  let variant_name_pattern name =
    pattern writer (Variant { name = upper_name writer name; fields = None })
  in
  let step_counter = ref 0 in
  let next_step () =
    let step = !step_counter in
    step_counter := step + 1;
    step
  in
  let find_container_argument ~target (type_ : Syntax.type_expression) =
    match type_.kind with
    | Path_type { path; arguments = [ Type_argument inner ]; _ }
      when not (path.modules = [] && List.mem path.last.text type_parameters) -> (
        match resolve_type path with
        | Some resolved when Well_known.is target resolved -> Some inner
        | Some _ | None -> None)
    | _ -> None
  in
  let rec read_value ~in_loop (type_ : Syntax.type_expression) =
    match find_container_argument ~target:Option type_ with
    | Some inner ->
        let step = next_step () in
        let result_name = Printf.sprintf "__derived_option_%d" step in
        let inner_name = Printf.sprintf "__derived_inner_%d" step in
        let missing_pattern =
          pattern writer
            (Alternatives [ variant_name_pattern "Absent"; variant_name_pattern "Null" ])
        in
        let missing_arm =
          block_arm writer [ missing_pattern ]
            (block writer
               [
                 statement writer (Expression (call_source "skip" []));
                 statement writer (Expression (well_known_variant writer Option_none));
               ])
        in
        let present_arm =
          block_arm writer
            [ pattern writer Wildcard ]
            (block writer
               [
                 let_statement writer inner_name (read_value ~in_loop inner);
                 statement writer
                   (Expression
                      (call writer
                         (well_known_variant writer Option_some)
                         [ argument (own_expression writer (local writer inner_name)) ]));
               ])
        in
        let matched =
          match_on writer
            (call writer (member writer (local writer "source") "kind") [])
            [ missing_arm; present_arm ]
        in
        expression writer
          (Block
             (block writer
                [
                  let_statement writer
                    ~annotation:(clone_type_expression writer type_)
                    result_name matched;
                  statement writer (Expression (own_expression writer (local writer result_name)));
                ]))
    | None -> (
        match if in_loop then None else find_container_argument ~target:List type_ with
        | Some element ->
            let step = next_step () in
            let items_name = Printf.sprintf "__derived_items_%d" step in
            let element_name = Printf.sprintf "__derived_elem_%d" step in
            let invariant_clause : Syntax.loop_clause =
              {
                kind =
                  Invariant
                    (binary writer (Comparison Less) (source_remaining ()) (old_source_remaining ()));
                condition = [];
                id = id writer;
              }
            in
            let decreases_clause : Syntax.loop_clause =
              { kind = Loop_decreases [ source_remaining () ]; condition = []; id = id writer }
            in
            let push_call =
              mut_expression writer
                (call writer
                   (member writer (local writer items_name) "push")
                   [ argument (own_expression writer (local writer element_name)) ])
            in
            let loop_statement =
              statement writer
                (While
                   {
                     condition = call_source "next_element" [];
                     clauses = [ invariant_clause; decreases_clause ];
                     body =
                       block writer
                         [
                           let_statement writer element_name (read_value ~in_loop:true element);
                           statement writer (Expression push_call);
                         ];
                   })
            in
            expression writer
              (Block
                 (block writer
                    [
                      statement writer (Expression (try_call_source "begin_list" []));
                      var_statement writer
                        ~annotation:(clone_type_expression writer type_)
                        items_name (expression writer (List []));
                      loop_statement;
                      statement writer (Expression (call_source "end_list" []));
                      statement writer
                        (Expression (own_expression writer (local writer items_name)));
                    ]))
        | None ->
            let step = next_step () in
            let outcome_name = Printf.sprintf "__derived_res_%d" step in
            let outcome_type =
              well_known_type writer Result
                ~arguments:
                  [
                    Type_argument (clone_type_expression writer type_);
                    Type_argument (well_known_type writer Serialization_error);
                  ]
            in
            let call_deserialize =
              call_trait_method writer Deserialize "deserialize" [ argument (source_mut ()) ]
            in
            expression writer
              (Block
                 (block writer
                    [
                      let_statement writer ~annotation:outcome_type outcome_name call_deserialize;
                      statement writer
                        (Expression
                           (try_expression (own_expression writer (local writer outcome_name))));
                    ])))
  in
  let read_required_field (field : field_info) =
    expression writer
      (Block
         (block writer
            [
              wildcard_statement writer
                (call_source "field" [ argument (string_literal writer field.name) ]);
              statement writer (Expression (read_value ~in_loop:false field.type_));
            ]))
  in
  let read_optional_field (field : field_info) =
    let step = next_step () in
    let value_name = Printf.sprintf "__derived_val_%d" step in
    expression writer
      (If
         {
           condition = call_source "field" [ argument (string_literal writer field.name) ];
           then_ =
             block writer
               [
                 let_statement writer value_name (read_value ~in_loop:false field.type_);
                 statement writer
                   (Expression
                      (call writer
                         (well_known_variant writer Option_some)
                         [ argument (own_expression writer (local writer value_name)) ]));
               ];
           else_ =
             Some
               (block writer
                  [ statement writer (Expression (well_known_variant writer Option_none)) ]);
         })
  in
  let build_fields_then_return ~is_tuple ?variant ?(needs_wildcard = false) ~end_method
      (fields : field_info list) =
    let indexed = List.mapi (fun index field -> (index, field)) fields in
    let required, defaulted = List.partition (fun (_, field) -> not field.has_default) indexed in
    let required_name index = Printf.sprintf "__derived_req_%d" index in
    let optional_name index = Printf.sprintf "__derived_opt_%d" index in
    let bound_name index = Printf.sprintf "__derived_bound_%d" index in
    let present_name index = Printf.sprintf "__derived_present_%d" index in
    let read_statements =
      List.map
        (fun (index, field) ->
          let_statement writer (required_name index) (read_required_field field))
        required
      @ List.map
          (fun (index, field) ->
            let option_type =
              well_known_type writer Option
                ~arguments:[ Type_argument (clone_type_expression writer field.type_) ]
            in
            let_statement writer ~annotation:option_type (optional_name index)
              (read_optional_field field))
          defaulted
    in
    let make_construct pairs =
      match (variant, is_tuple, fields) with
      | Some variant_name, _, [] when pairs = [] ->
          make_type_constructor writer ~type_path ~generics ~variant:variant_name ()
      | _ ->
          let constructor = make_type_constructor writer ~type_path ~generics ?variant () in
          let arguments =
            if is_tuple then List.map (fun (_, value) -> argument value) pairs
            else
              List.map
                (fun ((field : field_info), value) ->
                  argument ~label:(lower_name writer field.name) value)
                pairs
          in
          call writer constructor arguments
    in
    let built_expression =
      match defaulted with
      | [] ->
          make_construct
            (List.map
               (fun (index, field) ->
                 (field, own_expression writer (local writer (required_name index))))
               required)
      | _ ->
          let with_defaults =
            make_construct
              (List.map
                 (fun (index, field) ->
                   (field, own_expression writer (local writer (required_name index))))
                 required)
          in
          let destructure =
            match (variant, is_tuple) with
            | Some variant_name, _ ->
                pattern writer
                  (Variant
                     {
                       name = upper_name writer variant_name;
                       fields =
                         Some
                           (List.map
                              (fun (index, (field : field_info)) ->
                                node writer
                                  (Syntax.Named_field
                                     ( lower_name writer field.name,
                                       pattern writer
                                         (Binding (lower_name writer (bound_name index))) )))
                              indexed);
                     })
            | None, true ->
                pattern writer
                  (Tuple
                     (List.map
                        (fun (index, _) ->
                          pattern writer (Binding (lower_name writer (bound_name index))))
                        indexed))
            | None, false ->
                pattern writer
                  (Record
                     (List.map
                        (fun (index, (field : field_info)) ->
                          node writer
                            (Syntax.Named_field
                               ( lower_name writer field.name,
                                 pattern writer (Binding (lower_name writer (bound_name index))) )))
                        indexed))
          in
          let rebuilt =
            make_construct
              (List.map
                 (fun (index, (field : field_info)) ->
                   let value =
                     if not field.has_default then
                       own_expression writer (local writer (bound_name index))
                     else
                       match_on writer
                         (own_expression writer (local writer (optional_name index)))
                         [
                           arm writer
                             [
                               pattern writer
                                 (Variant
                                    {
                                      name = upper_name writer "Some";
                                      fields =
                                        Some
                                          [
                                            node writer
                                              (Syntax.Field
                                                 (pattern writer
                                                    (Binding
                                                       (lower_name writer (present_name index)))));
                                          ];
                                    });
                             ]
                             (own_expression writer (local writer (present_name index)));
                           arm writer
                             [ pattern writer Wildcard ]
                             (own_expression writer (local writer (bound_name index)));
                         ]
                   in
                   (field, value))
                 indexed)
          in
          let arms =
            arm writer [ destructure ] rebuilt
            ::
            (if needs_wildcard then
               [ arm writer [ pattern writer Wildcard ] (expression writer Unreachable) ]
             else [])
          in
          match_on writer with_defaults arms
    in
    let built_name = "__derived_built" in
    let built_statement =
      let_statement writer ~annotation:(self_type writer) built_name built_expression
    in
    let end_statement = statement writer (Expression (call_source end_method [])) in
    let ok_expression =
      call writer
        (well_known_variant writer Result_ok)
        [ argument (own_expression writer (local writer built_name)) ]
    in
    block writer
      (read_statements
      @ [ built_statement; end_statement; statement writer (Expression ok_expression) ])
  in
  match shape with
  | No_body -> block writer []
  | Record { is_tuple; fields } ->
      let begin_statement = statement writer (Expression (try_call_source "begin_record" [])) in
      let rest = build_fields_then_return ~is_tuple ~end_method:"end_record" fields in
      block writer (begin_statement :: rest.statements)
  | Sum variants ->
      let variant_binding = "__derived_variant" in
      let read_variant = let_statement writer variant_binding (try_call_source "variant" []) in
      let unknown_call =
        call writer
          (expression writer
             (Bracket
                ( resolved_function_expression writer (Well_known.make_path Unknown_variant),
                  [ Item_type (source_type ()) ] )))
          [
            argument (local writer "source");
            argument ~label:(lower_name writer "name") (local writer variant_binding);
          ]
      in
      let unknown_arm =
        arm writer
          [ pattern writer Wildcard ]
          (call writer (well_known_variant writer Result_err) [ argument unknown_call ])
      in
      let arms =
        List.map
          (fun (variant : variant_info) ->
            let string_pattern =
              pattern writer
                (Literal
                   (Literal_string
                      {
                        tag = None;
                        form = Ordinary;
                        first = { value = variant.variant_name; id = id writer };
                        rest = [];
                        id = id writer;
                      }))
            in
            let body =
              match variant.fields with
              | None ->
                  let built_name = "__derived_built" in
                  let built_statement =
                    let_statement writer ~annotation:(self_type writer) built_name
                      (make_type_constructor writer ~type_path ~generics
                         ~variant:variant.variant_name ())
                  in
                  let end_statement =
                    statement writer (Expression (call_source "end_variant" []))
                  in
                  let ok_expression =
                    call writer
                      (well_known_variant writer Result_ok)
                      [ argument (own_expression writer (local writer built_name)) ]
                  in
                  block writer
                    [ built_statement; end_statement; statement writer (Expression ok_expression) ]
              | Some fields ->
                  build_fields_then_return ~is_tuple:false ~variant:variant.variant_name
                    ~needs_wildcard:(List.length variants > 1)
                    ~end_method:"end_variant" fields
            in
            block_arm writer [ string_pattern ] body)
          variants
        @ [ unknown_arm ]
      in
      block writer
        [
          read_variant;
          statement writer (Expression (match_on writer (local writer variant_binding) arms));
        ]

type derived_method =
  | Equal_equal
  | Encode_encoding
  | Hash_hash
  | Hash_tiebreak of { delegates_to_ordered : bool }
  | Ordered_compare
  | Default_default
  | Serialize_serialize
  | Deserialize_deserialize

let list_derived_methods ~delegates_tiebreak = function
  | Equal -> [ Equal_equal ]
  | Encode -> [ Encode_encoding ]
  | Hash -> [ Hash_hash; Hash_tiebreak { delegates_to_ordered = delegates_tiebreak } ]
  | Ordered -> [ Ordered_compare ]
  | Default -> [ Default_default ]
  | Serialize -> [ Serialize_serialize ]
  | Deserialize -> [ Deserialize_deserialize ]

let has_type_parameters (generics : Syntax.generic_parameter list) =
  List.exists
    (fun (parameter : Syntax.generic_parameter) ->
      match parameter.kind with
      | Syntax.Type_parameter _ -> true
      | Value_parameter _ | Generic_error -> false)
    generics

let make_method_item ~resolve_type ~type_parameters ~type_item ~entry_span ~type_path ~generics
    ~shape derived_method =
  let builder = make_builder () in
  let writer = { builder; span = entry_span } in
  let self_parameter ?mode () : Syntax.parameter = node writer (Syntax.Self_parameter mode) in
  let named_parameter ?mode name type_ : Syntax.parameter =
    node writer
      (Syntax.Named_parameter { name = lower_name writer name; mode; type_; default = None })
  in
  let make_ensures_identical body_expression : Syntax.clause list =
    if shape = No_body then []
    else
      [
        {
          kind =
            Ensures
              (call writer (local writer "identical")
                 [ argument (local writer "result"); argument body_expression ]);
          condition = [];
          id = id writer;
        };
      ]
  in
  let make_order_method ~name ~build_specification ~build_body =
    let signature : Syntax.signature =
      {
        is_proof_fn = false;
        is_transparent = false;
        name = Plain_name (lower_name writer name);
        generics = [];
        parameters = [ self_parameter (); named_parameter "other" (self_type writer) ];
        result = Some (Returns (well_known_type writer Ordering));
        clauses = make_ensures_identical (build_specification ());
      }
    in
    let body = if shape = No_body then None else Some (expression_block writer (build_body ())) in
    (signature, body)
  in
  let signature, body =
    match derived_method with
    | Equal_equal ->
        let ensures_clause : Syntax.clause list =
          if shape = No_body then []
          else
            [
              {
                kind =
                  Ensures
                    (binary writer (Comparison Equal) (local writer "result")
                       (build_equal_body writer shape));
                condition = [];
                id = id writer;
              };
            ]
        in
        let signature : Syntax.signature =
          {
            is_proof_fn = false;
            is_transparent = false;
            name = Plain_name (lower_name writer "equal");
            generics = [];
            parameters = [ self_parameter (); named_parameter "other" (self_type writer) ];
            result = Some (Returns (builtin_type writer Bool));
            clauses = ensures_clause;
          }
        in
        let body =
          if shape = No_body then None
          else Some (expression_block writer (build_equal_body writer shape))
        in
        (signature, body)
    | Encode_encoding ->
        let signature : Syntax.signature =
          {
            is_proof_fn = true;
            is_transparent = false;
            name = Plain_name (lower_name writer "encoding");
            generics = [];
            parameters = [ self_parameter () ];
            result =
              Some
                (Returns
                   (well_known_type writer Sequence
                      ~arguments:[ Type_argument (builtin_type writer UInt64) ]));
            clauses = make_ensures_identical (build_encoding_body writer shape);
          }
        in
        let body =
          if shape = No_body then None
          else Some (expression_block writer (build_encoding_body writer shape))
        in
        (signature, body)
    | Hash_hash ->
        let signature : Syntax.signature =
          {
            is_proof_fn = false;
            is_transparent = false;
            name = Plain_name (lower_name writer "hash");
            generics = [];
            parameters =
              [ self_parameter (); named_parameter "hasher" (well_known_type writer Hasher) ];
            result = Some (Returns (well_known_type writer Hasher));
            clauses = [];
          }
        in
        let body =
          if shape = No_body then None
          else Some (expression_block writer (build_hash_body writer shape))
        in
        (signature, body)
    | Hash_tiebreak { delegates_to_ordered = true } ->
        let delegate_compare () =
          call_trait_method writer Ordered "compare"
            [ argument (expression writer Self_value); argument (local writer "other") ]
        in
        make_order_method ~name:"tiebreak" ~build_specification:delegate_compare
          ~build_body:delegate_compare
    | Hash_tiebreak { delegates_to_ordered = false } ->
        make_order_method ~name:"tiebreak"
          ~build_specification:(fun () ->
            build_compare_body ~uses_then:true writer ~trait:Hash ~method_:"tiebreak" shape)
          ~build_body:(fun () -> build_compare_body writer ~trait:Hash ~method_:"tiebreak" shape)
    | Ordered_compare ->
        make_order_method ~name:"compare"
          ~build_specification:(fun () ->
            build_compare_body ~uses_then:true writer ~trait:Ordered ~method_:"compare" shape)
          ~build_body:(fun () -> build_compare_body writer ~trait:Ordered ~method_:"compare" shape)
    | Default_default ->
        let signature : Syntax.signature =
          {
            is_proof_fn = false;
            is_transparent = false;
            name = Plain_name (lower_name writer "default");
            generics = [];
            parameters = [];
            result = Some (Returns (self_type writer));
            clauses = [];
          }
        in
        let body =
          if shape = No_body then None
          else Some (expression_block writer (build_default_body writer ~type_path ~generics shape))
        in
        (signature, body)
    | Serialize_serialize ->
        let sink_parameter =
          node writer
            (Syntax.Type_parameter
               ( upper_name writer unwritable_sink_parameter,
                 [ resolved_path_type writer (Well_known.make_path Serializer) ] ))
        in
        let sink_type = parameter_type writer (upper_name writer unwritable_sink_parameter) in
        let signature : Syntax.signature =
          {
            is_proof_fn = false;
            is_transparent = false;
            name = Plain_name (lower_name writer "serialize");
            generics = [ sink_parameter ];
            parameters = [ self_parameter (); named_parameter ~mode:Mut "sink" sink_type ];
            result = None;
            clauses = [];
          }
        in
        let body = if shape = No_body then None else Some (build_serialize_body writer shape) in
        (signature, body)
    | Deserialize_deserialize ->
        let source_parameter =
          node writer
            (Syntax.Type_parameter
               ( upper_name writer unwritable_source_parameter,
                 [ resolved_path_type writer (Well_known.make_path Deserializer) ] ))
        in
        let source_type = parameter_type writer (upper_name writer unwritable_source_parameter) in
        let return_type =
          well_known_type writer Result
            ~arguments:
              [
                Type_argument (self_type writer);
                Type_argument (well_known_type writer Serialization_error);
              ]
        in
        let decreases_clause : Syntax.clause list =
          if shape = No_body then []
          else
            [
              {
                kind =
                  Decreases [ call writer (member writer (local writer "source") "remaining") [] ];
                condition = [];
                id = id writer;
              };
            ]
        in
        let signature : Syntax.signature =
          {
            is_proof_fn = false;
            is_transparent = false;
            name = Plain_name (lower_name writer "deserialize");
            generics = [ source_parameter ];
            parameters = [ named_parameter ~mode:Mut "source" source_type ];
            result = Some (Returns return_type);
            clauses = decreases_clause;
          }
        in
        let body =
          if shape = No_body then None
          else
            Some
              (build_deserialize_body writer ~resolve_type ~type_parameters ~type_path ~generics
                 shape)
        in
        (signature, body)
  in
  let definition : Syntax.definition =
    {
      visibility = None;
      kind =
        (match body with
        | Some body -> Function { signature; body }
        | None -> Method_declaration signature);
      id = id writer;
    }
  in
  finish_item type_item builder definition

let make_law_proof writer ~law statements : Syntax.definition =
  {
    visibility = None;
    kind = Law_proof { law = lower_name writer law; body = block writer statements };
    id = id writer;
  }

let list_law_proofs ~shape = function
  | Encode ->
      [
        ("encoding_agrees_with_equal", fun writer -> build_encoding_law_proof writer Agreement shape);
        ("encoding_is_injective", fun writer -> build_encoding_law_proof writer Injective shape);
        ("encoding_is_prefix_free", fun writer -> build_encoding_law_proof writer Prefix_free shape);
      ]
  | Equal | Hash | Ordered | Default | Serialize | Deserialize -> []

let make_impl_top_level ~resolve_type ~type_parameters ~type_item ~entry_span ~trait_path ~type_path
    ~generics ~shape ~delegates_tiebreak kind : Syntax.top_level =
  let builder = make_builder () in
  let writer = { builder; span = entry_span } in
  let impl_generics = List.map (clone_generic writer ~extra_bound:(Some trait_path)) generics in
  let impl_definition : Syntax.definition =
    {
      visibility = None;
      kind =
        Impl
          {
            trait_ = resolved_path_type writer trait_path;
            type_ =
              { path = resolved_path writer type_path; generics = impl_generics; id = id writer };
            members = [];
          };
      id = id writer;
    }
  in
  let definition = finish_item type_item builder impl_definition in
  let methods =
    List.map
      (make_method_item ~resolve_type ~type_parameters ~type_item ~entry_span ~type_path ~generics
         ~shape)
      (list_derived_methods ~delegates_tiebreak kind)
  in
  let law_proofs =
    List.filter_map
      (fun (law, build) ->
        let builder = make_builder () in
        let writer = { builder; span = entry_span } in
        match build writer with
        | [] -> None
        | statements -> Some (finish_item type_item builder (make_law_proof writer ~law statements)))
      (list_law_proofs ~shape kind)
  in
  { Syntax.definition; methods = methods @ law_proofs }

type expansion = { impls : Syntax.top_level list; rejections : Catalog.diagnostic list }

let list_entries ~resolve_type ~parameters (clauses : Syntax.type_clause list) =
  List.concat_map
    (fun (clause : Syntax.type_clause) ->
      match clause.kind with
      | Derives traits ->
          List.filter_map
            (fun (written : Syntax.path_type) ->
              match written.path with
              | { modules = []; last; _ } when List.mem last.text parameters -> Some (written, None)
              | _ -> Option.map (fun trait -> (written, Some trait)) (resolve_type written.path))
            traits
      | Type_invariant _ | Potential _ -> [])
    clauses

let expand ~resolve_type ~written_impl_heads (key : Names.key)
    (item : Syntax.definition Syntax.item) =
  match item.value.kind with
  | Type_definition { is_tuple; generics; body; clauses; _ } when item.positions.syntax_errors = []
    ->
      let type_path = key.path in
      let is_written trait =
        List.exists
          (fun (written_trait, for_type) ->
            Path.equal written_trait trait && Path.equal for_type type_path)
          written_impl_heads
      in
      let type_parameters = Names.list_parameter_names generics in
      let entries = list_entries ~resolve_type ~parameters:type_parameters clauses in
      let is_derived_trait wanted =
        List.exists
          (function
            | _, Some trait -> Well_known.is wanted trait && not (is_written trait)
            | _, None -> false)
          entries
      in
      let is_equal_derived = is_derived_trait Equal in
      let delegates_tiebreak =
        is_equal_derived && is_derived_trait Ordered && not (has_type_parameters generics)
      in
      let is_sum = match body with Variants _ -> true | Fields _ | Type_todo -> false in
      let has_invariants =
        List.exists
          (fun (clause : Syntax.type_clause) ->
            match clause.kind with Type_invariant _ -> true | Derives _ | Potential _ -> false)
          clauses
      in
      let shape = extract_shape ~is_tuple body in
      let _, impls, rejections =
        List.fold_left
          (fun (seen, impls, rejections) ((written : Syntax.path_type), target) ->
            let at : Source.origin = Written written.id and shown = Names.cover_path written.path in
            let reject (diagnostic : Catalog.Derive.t) =
              (impls, Catalog.Derive diagnostic :: rejections)
            in
            let impls, rejections =
              match target with
              | None -> reject (Not_derivable { at; written = shown })
              | Some trait when List.exists (Path.equal trait) seen ->
                  reject (Repeated_derive { at; written = shown })
              | Some trait
                when Well_known.is Copyable trait || Well_known.is Plain trait
                     || Well_known.is View_by_value trait ->
                  (impls, rejections)
              | Some trait -> (
                  match find_kind trait with
                  | None -> reject (Not_derivable { at; written = shown })
                  | Some Default when is_sum -> reject (Default_of_sum { at })
                  | Some Deserialize when has_invariants ->
                      reject (Deserialize_with_invariant { at })
                  | Some _ when is_written trait ->
                      reject (Derived_and_written { at; written = shown })
                  | Some (Ordered | Hash) when not is_equal_derived ->
                      reject (Derived_without_equal { at; written = shown })
                  | Some _ when key.ordinal > 0 -> (impls, rejections)
                  | Some kind ->
                      let make (trait_path, kind) =
                        make_impl_top_level ~resolve_type ~type_parameters ~type_item:item
                          ~entry_span:item.positions.spans.(written.id) ~trait_path ~type_path
                          ~generics ~shape ~delegates_tiebreak kind
                      in
                      let derived =
                        match kind with
                        | Hash -> [ (Well_known.make_path Encode, Encode); (trait, Hash) ]
                        | _ -> [ (trait, kind) ]
                      in
                      (List.rev_append (List.map make derived) impls, rejections))
            in
            (Option.fold ~none:seen ~some:(fun trait -> trait :: seen) target, impls, rejections))
          ([], [], []) entries
      in
      { impls = List.rev impls; rejections = List.rev rejections }
  | _ -> { impls = []; rejections = [] }
