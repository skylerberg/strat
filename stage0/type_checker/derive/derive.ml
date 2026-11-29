type kind = Equal | Hash | Ordered | Default | Serialize | Deserialize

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
    | Function_type { inputs; output; clauses = _ } ->
        Function_type
          {
            inputs =
              List.map
                (fun (input : Syntax.function_input) : Syntax.function_input ->
                  {
                    name = Option.map (clone_name writer) input.name;
                    mode = input.mode;
                    type_ = clone_type_expression writer input.type_;
                  })
                inputs;
            output = Option.map (clone_type_expression writer) output;
            clauses = [];
          }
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

let any_variant_pattern writer (variant : variant_info) : Syntax.pattern =
  pattern writer
    (Variant
       {
         name = upper_name writer variant.variant_name;
         fields = Option.map (fun _ -> [ node writer Syntax.Rest ]) variant.fields;
       })

let record_field_place writer base (field : field_info) = member writer base field.name

let bound_variant_places writer ~prefix (variant : variant_info) =
  List.mapi
    (fun index (field : field_info) -> (field, local writer (Printf.sprintf "%s%d" prefix index)))
    (Option.value variant.fields ~default:[])

let is_fieldless (variant : variant_info) =
  match variant.fields with None | Some [] -> true | Some _ -> false

let is_fieldless_sum (variants : variant_info list) = List.for_all is_fieldless variants

let build_tag_expression writer scrutinee (variants : variant_info list) =
  match_on writer scrutinee
    (List.mapi
       (fun index variant ->
         arm writer
           [ any_variant_pattern writer variant ]
           (expression writer (Integer (Z.of_int index))))
       variants)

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

let build_same_tag_match writer variants ~combine ~make_fieldless ~make_mismatch =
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

let with_tag_bindings writer variants ~body =
  let mine_tag = "__derived_mine_tag" and theirs_tag = "__derived_theirs_tag" in
  expression writer
    (Block
       (block writer
          [
            let_statement writer ~annotation:(builtin_type writer UInt32) mine_tag
              (build_tag_expression writer (expression writer Self_value) variants);
            let_statement writer ~annotation:(builtin_type writer UInt32) theirs_tag
              (build_tag_expression writer (local writer "other") variants);
            statement writer (Expression (body (local writer mine_tag) (local writer theirs_tag)));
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
      with_tag_bindings writer variants ~body:(fun mine_tag theirs_tag ->
          if is_fieldless_sum variants then binary writer (Comparison Equal) mine_tag theirs_tag
          else
            let same_tag =
              build_same_tag_match writer variants ~combine:compare_pairs
                ~make_fieldless:(fun () -> expression writer True)
                ~make_mismatch:(fun () -> expression writer False)
            in
            expression writer
              (If
                 {
                   condition = binary writer (Comparison Not_equal) mine_tag theirs_tag;
                   then_ = expression_block writer (expression writer False);
                   else_ = Some (Else (expression_block writer same_tag));
                 }))

let build_hash_body writer shape =
  let fold_fields start places =
    List.fold_left
      (fun state (_, place) ->
        call_trait_method writer Hash "hash" [ argument place; argument state ])
      start places
  in
  match shape with
  | No_body -> local writer "hasher"
  | Record { fields; _ } ->
      let places =
        List.map
          (fun field -> (field, record_field_place writer (expression writer Self_value) field))
          fields
      in
      fold_fields (local writer "hasher") places
  | Sum variants ->
      let tag_name = "__derived_mine_tag" and state_name = "__derived_hasher" in
      let write_tag =
        call writer
          (member writer (local writer "hasher") "write")
          [ argument (local writer tag_name) ]
      in
      let tag_statement =
        let_statement writer ~annotation:(builtin_type writer UInt64) tag_name
          (build_tag_expression writer (expression writer Self_value) variants)
      in
      if is_fieldless_sum variants then
        expression writer
          (Block (block writer [ tag_statement; statement writer (Expression write_tag) ]))
      else
        let payload_arms =
          List.filter_map
            (fun variant ->
              if is_fieldless variant then None
              else
                Some
                  (arm writer
                     [ variant_pattern writer ~prefix:"__derived_mine_" variant ]
                     (fold_fields (local writer state_name)
                        (bound_variant_places writer ~prefix:"__derived_mine_" variant))))
            variants
        in
        let wildcard =
          if List.exists is_fieldless variants then
            [ arm writer [ pattern writer Wildcard ] (local writer state_name) ]
          else []
        in
        let match_payload =
          match_on writer (expression writer Self_value) (payload_arms @ wildcard)
        in
        expression writer
          (Block
             (block writer
                [
                  tag_statement;
                  let_statement writer state_name write_tag;
                  statement writer (Expression match_payload);
                ]))

let build_compare_body ?(uses_then = false) writer shape =
  let ordering variant = well_known_variant writer variant in
  let rec compare_pairs = function
    | [] -> ordering Ordering_equal
    | [ (_, left, right) ] ->
        call_trait_method writer Ordered "compare" [ argument left; argument right ]
    | (_, left, right) :: rest ->
        let head = call_trait_method writer Ordered "compare" [ argument left; argument right ] in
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
      with_tag_bindings writer variants ~body:(fun mine_tag theirs_tag ->
          let same_tag =
            if is_fieldless_sum variants then ordering Ordering_equal
            else
              build_same_tag_match writer variants ~combine:compare_pairs
                ~make_fieldless:(fun () -> ordering Ordering_equal)
                ~make_mismatch:(fun () -> ordering Ordering_equal)
          in
          expression writer
            (If
               {
                 condition = binary writer (Comparison Less) mine_tag theirs_tag;
                 then_ = expression_block writer (ordering Ordering_less);
                 else_ =
                   Some
                     (Else_if
                        (expression writer
                           (If
                              {
                                condition =
                                  binary writer (Comparison Greater)
                                    (local writer "__derived_mine_tag")
                                    (local writer "__derived_theirs_tag");
                                then_ = expression_block writer (ordering Ordering_greater);
                                else_ = Some (Else (expression_block writer same_tag));
                              })));
               }))

let make_type_constructor writer ~type_path ~(generics : Syntax.generic_parameter list) ?variant ()
    =
  let type_arguments =
    List.filter_map
      (fun (parameter : Syntax.generic_parameter) ->
        match parameter.kind with
        | Type_parameter (name, _) ->
            Some
              (Syntax.Item_type
                 (node writer
                    (Syntax.Path_type
                       {
                         path = { modules = []; last = clone_name writer name; resolved = None };
                         arguments = [];
                         id = id writer;
                       })))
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

let build_deserialize_body writer ~type_path ~generics ~source_generic shape =
  let source_mut () = mut_expression writer (local writer "source") in
  let source_type () =
    node writer
      (Syntax.Path_type
         {
           path = { modules = []; last = upper_name writer source_generic; resolved = None };
           arguments = [];
           id = id writer;
         })
  in
  let try_expression inner = expression writer (Try inner) in
  let call_source method_ arguments =
    mut_expression writer (call writer (member writer (local writer "source") method_) arguments)
  in
  let try_call_source method_ arguments =
    mut_expression writer
      (try_expression (call writer (member writer (local writer "source") method_) arguments))
  in
  let read_field helper (field : field_info) =
    let callee =
      expression writer
        (Bracket
           ( resolved_function_expression writer (Well_known.make_path helper),
             [ Item_type (clone_type_expression writer field.type_); Item_type (source_type ()) ] ))
    in
    try_expression
      (call writer callee
         [
           argument (source_mut ());
           argument ~label:(lower_name writer "name") (string_literal writer field.name);
         ])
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
          let_statement writer (required_name index) (read_field Deserialize_required field))
        required
      @ List.map
          (fun (index, field) ->
            let_statement writer (optional_name index) (read_field Deserialize_optional field))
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

let pick_generic_name (generics : Syntax.generic_parameter list) preferred =
  let used =
    List.filter_map
      (fun (parameter : Syntax.generic_parameter) ->
        match parameter.kind with
        | Type_parameter (name, _) | Value_parameter (name, _) -> Some name.text
        | Generic_error -> None)
      generics
  in
  if List.mem preferred used then "Derived" ^ preferred else preferred

let make_method_item ~type_item ~entry_span ~type_path ~generics ~shape kind =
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
  let signature, body =
    match kind with
    | Equal ->
        let ensures_clause : Syntax.clause list =
          if shape = No_body then []
          else
            let specification =
              match shape with
              | Sum variants when is_fieldless_sum variants ->
                  call writer (local writer "identical")
                    [ argument (expression writer Self_value); argument (local writer "other") ]
              | _ -> build_equal_body writer shape
            in
            [
              {
                kind =
                  Ensures (binary writer (Comparison Equal) (local writer "result") specification);
                condition = [];
                id = id writer;
              };
            ]
        in
        let signature : Syntax.signature =
          {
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
    | Hash ->
        let signature : Syntax.signature =
          {
            name = Plain_name (lower_name writer "hash");
            generics = [];
            parameters =
              [ self_parameter (); named_parameter "hasher" (well_known_type writer Hasher) ];
            result = Some (Returns (well_known_type writer Hasher));
            clauses = make_ensures_identical (build_hash_body writer shape);
          }
        in
        let body =
          if shape = No_body then None
          else Some (expression_block writer (build_hash_body writer shape))
        in
        (signature, body)
    | Ordered ->
        let signature : Syntax.signature =
          {
            name = Plain_name (lower_name writer "compare");
            generics = [];
            parameters = [ self_parameter (); named_parameter "other" (self_type writer) ];
            result = Some (Returns (well_known_type writer Ordering));
            clauses = make_ensures_identical (build_compare_body ~uses_then:true writer shape);
          }
        in
        let body =
          if shape = No_body then None
          else Some (expression_block writer (build_compare_body writer shape))
        in
        (signature, body)
    | Default ->
        let signature : Syntax.signature =
          {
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
    | Serialize ->
        let sink_generic = pick_generic_name generics "Sink" in
        let sink_parameter =
          node writer
            (Syntax.Type_parameter
               ( upper_name writer sink_generic,
                 [ resolved_path_type writer (Well_known.make_path Serializer) ] ))
        in
        let sink_type =
          node writer
            (Syntax.Path_type
               {
                 path = { modules = []; last = upper_name writer sink_generic; resolved = None };
                 arguments = [];
                 id = id writer;
               })
        in
        let signature : Syntax.signature =
          {
            name = Plain_name (lower_name writer "serialize");
            generics = [ sink_parameter ];
            parameters = [ self_parameter (); named_parameter ~mode:Mut "sink" sink_type ];
            result = None;
            clauses = [];
          }
        in
        let body = if shape = No_body then None else Some (build_serialize_body writer shape) in
        (signature, body)
    | Deserialize ->
        let source_generic = pick_generic_name generics "Source" in
        let source_parameter =
          node writer
            (Syntax.Type_parameter
               ( upper_name writer source_generic,
                 [ resolved_path_type writer (Well_known.make_path Deserializer) ] ))
        in
        let source_type =
          node writer
            (Syntax.Path_type
               {
                 path = { modules = []; last = upper_name writer source_generic; resolved = None };
                 arguments = [];
                 id = id writer;
               })
        in
        let return_type =
          well_known_type writer Result
            ~arguments:
              [
                Type_argument (self_type writer);
                Type_argument (well_known_type writer Serialization_error);
              ]
        in
        let signature : Syntax.signature =
          {
            name = Plain_name (lower_name writer "deserialize");
            generics = [ source_parameter ];
            parameters = [ named_parameter ~mode:Mut "source" source_type ];
            result = Some (Returns return_type);
            clauses = [];
          }
        in
        let body =
          if shape = No_body then None
          else Some (build_deserialize_body writer ~type_path ~generics ~source_generic shape)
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

let make_impl_top_level ~type_item ~entry_span ~trait_path ~type_path ~generics ~shape kind :
    Syntax.top_level =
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
            uses = [];
            members = [];
          };
      id = id writer;
    }
  in
  let definition = finish_item type_item builder impl_definition in
  let method_item = make_method_item ~type_item ~entry_span ~type_path ~generics ~shape kind in
  { Syntax.definition; methods = [ method_item ] }

type file = { path : Path.file; written : Syntax.file; resolve_type : Syntax.path -> Path.t option }
type rejection = { type_base : int; diagnostic : Catalog.diagnostic }
type expansion = { expanded : Syntax.file; rejections : rejection list }
type decision = Generated of kind * Path.t | Declared | Rejected of Catalog.Derive.t

let cover_path (path : Syntax.path) : Source.origin Catalog.range =
  {
    covering =
      List.map
        (fun (name : Syntax.name) : Source.origin -> Written name.id)
        (path.modules @ [ path.last ]);
  }

let list_generic_names (generics : Syntax.generic_parameter list) =
  List.filter_map
    (fun (generic : Syntax.generic_parameter) ->
      match generic.kind with
      | Type_parameter (name, _) | Value_parameter (name, _) -> Some name.text
      | Generic_error -> None)
    generics

let list_entries ~resolve_type ~generic_names (clauses : Syntax.type_clause list) =
  List.concat_map
    (fun (clause : Syntax.type_clause) ->
      match clause.kind with
      | Derives traits ->
          List.filter_map
            (fun (written : Syntax.path_type) ->
              match written.path with
              | { modules = []; last; _ } when List.mem last.text generic_names ->
                  Some (written, None)
              | _ -> Option.map (fun trait -> (written, Some trait)) (resolve_type written.path))
            traits
      | Type_invariant _ | Potential _ -> [])
    clauses

let decide ~is_written ~is_sum ~has_invariants entries =
  let decide_entry seen ((written : Syntax.path_type), target) : decision =
    let at : Source.origin = Written written.id and shown = cover_path written.path in
    match target with
    | None -> Rejected (Not_derivable { at; written = shown })
    | Some trait when List.exists (Path.equal trait) seen ->
        Rejected (Repeated_derive { at; written = shown })
    | Some trait when Well_known.is Copyable trait || Well_known.is Plain trait -> Declared
    | Some trait -> (
        match find_kind trait with
        | None -> Rejected (Not_derivable { at; written = shown })
        | Some Default when is_sum -> Rejected (Default_of_sum { at })
        | Some Deserialize when has_invariants -> Rejected (Deserialize_with_invariant { at })
        | Some _ when is_written trait -> Rejected (Derived_and_written { at; written = shown })
        | Some kind -> Generated (kind, trait))
  in
  let _, reversed =
    List.fold_left
      (fun (seen, decisions) ((written, target) as entry) ->
        ( Option.fold ~none:seen ~some:(fun trait -> trait :: seen) target,
          (written, decide_entry seen entry) :: decisions ))
      ([], []) entries
  in
  let decisions = List.rev reversed in
  let is_equal_generated =
    List.exists (function _, Generated (Equal, _) -> true | _ -> false) decisions
  in
  List.map
    (fun ((written : Syntax.path_type), decision) ->
      match decision with
      | Generated ((Ordered | Hash), _) when not is_equal_generated ->
          ( written,
            Rejected
              (Derived_without_equal { at = Written written.id; written = cover_path written.path })
          )
      | _ -> (written, decision))
    decisions

let derive_type ~(file : file) ~written_impls (type_item : Syntax.definition Syntax.item) =
  match type_item.value.kind with
  | Type_definition { name; is_tuple; generics; body; clauses }
    when type_item.positions.syntax_errors = [] ->
      let type_path : Path.t = Top { module_ = file.path.module_; name = name.text } in
      let shape = extract_shape ~is_tuple body in
      let is_written trait =
        List.exists
          (fun (written_trait, for_type) ->
            Path.equal written_trait trait && Path.equal for_type type_path)
          written_impls
      in
      let has_invariants =
        List.exists
          (fun (clause : Syntax.type_clause) ->
            match clause.kind with Type_invariant _ -> true | Derives _ | Potential _ -> false)
          clauses
      in
      let decisions =
        decide ~is_written
          ~is_sum:(match body with Variants _ -> true | Fields _ | Type_todo -> false)
          ~has_invariants
          (list_entries ~resolve_type:file.resolve_type ~generic_names:(list_generic_names generics)
             clauses)
      in
      ( List.filter_map
          (fun ((written : Syntax.path_type), decision) ->
            match decision with
            | Generated (kind, trait_path) ->
                Some
                  (make_impl_top_level ~type_item
                     ~entry_span:type_item.positions.spans.(written.id)
                     ~trait_path ~type_path ~generics ~shape kind)
            | Declared | Rejected _ -> None)
          decisions,
        List.filter_map
          (fun (_, decision) ->
            match decision with
            | Rejected diagnostic ->
                Some { type_base = type_item.base; diagnostic = Catalog.Derive diagnostic }
            | Generated _ | Declared -> None)
          decisions )
  | _ -> ([], [])

let list_written_impls (file : file) =
  List.filter_map
    (fun (top_level : Syntax.top_level) ->
      match top_level.definition.value.kind with
      | Impl { trait_; type_; _ } -> (
          match (file.resolve_type trait_.path, file.resolve_type type_.path) with
          | Some trait, Some for_type -> Some (trait, for_type)
          | _ -> None)
      | _ -> None)
    file.written.definitions

let expand files =
  let written_impls = List.concat_map list_written_impls files in
  List.map
    (fun (file : file) ->
      let derived =
        List.map
          (fun (top_level : Syntax.top_level) ->
            (top_level, derive_type ~file ~written_impls top_level.definition))
          file.written.definitions
      in
      {
        expanded =
          {
            file.written with
            definitions =
              List.concat_map (fun (top_level, (impls, _)) -> top_level :: impls) derived;
          };
        rejections = List.concat_map (fun (_, (_, rejections)) -> rejections) derived;
      })
    files
