type kind = Equal | Hash | Ordered | Default | Serialize | Deserialize

let find_kind (trait : Path.t) =
  if Well_known.is Equal trait then Some Equal
  else if Well_known.is Hash trait then Some Hash
  else if Well_known.is Ordered trait then Some Ordered
  else if Well_known.is Default trait then Some Default
  else if Well_known.is Serialize trait then Some Serialize
  else if Well_known.is Deserialize trait then Some Deserialize
  else None

let collapse_spaces text =
  let is_space = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false in
  let buffer = Buffer.create (String.length text) in
  String.iteri
    (fun index character ->
      if not (is_space character) then Buffer.add_char buffer character
      else if index = 0 || not (is_space text.[index - 1]) then Buffer.add_char buffer ' ')
    text;
  Buffer.contents buffer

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

let all_fields_of_shape = function
  | Record { fields; _ } -> fields
  | Sum variants ->
      List.concat_map (fun variant -> Option.value variant.fields ~default:[]) variants
  | No_body -> []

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

let make_cost_clauses writer (method_ : Well_known.method_) fields : Syntax.clause list =
  let { Well_known.owner; name; receiver } = Well_known.locate_method method_ in
  let trait = Well_known.make_path owner in
  let field_cost metric (field : field_info) =
    expression writer
      (Method_cost_of
         {
           metric;
           trait;
           method_ = name;
           receiver;
           self_type = clone_type_expression writer field.type_;
         })
  in
  let sum_costs metric ~start =
    List.fold_left
      (fun total field ->
        binary writer (Operation (Arithmetic Add)) total (field_cost metric field))
      (expression writer (Integer start))
      fields
  in
  let make_clause metric bound : Syntax.clause =
    {
      kind = Cost { amortized = false; resource = Metric metric; bound };
      condition = None;
      id = id writer;
    }
  in
  [
    make_clause Time (Big_o (sum_costs Time ~start:Z.one));
    make_clause Allocations (At_most (sum_costs Allocations ~start:Z.zero));
    make_clause Allocated_bytes (At_most (sum_costs Allocated_bytes ~start:Z.zero));
  ]

let build_equal_body writer shape =
  let other () = local writer "other" in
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
  | Record { fields; _ } ->
      let pairs =
        List.map
          (fun field ->
            ( field,
              record_field_place writer (expression writer Self_value) field,
              record_field_place writer (other ()) field ))
          fields
      in
      compare_pairs pairs
  | Sum variants ->
      let alone = List.length variants = 1 in
      match_on writer (expression writer Self_value)
        (List.map
           (fun (variant : variant_info) ->
             arm writer
               [ variant_pattern writer ~prefix:"__derived_mine_" variant ]
               (match variant.fields with
               | None | Some [] ->
                   expression writer
                     (Is
                        {
                          value = other ();
                          operator_id = id writer;
                          pattern = any_variant_pattern writer variant;
                        })
               | Some _ ->
                   let mine = bound_variant_places writer ~prefix:"__derived_mine_" variant in
                   let theirs = bound_variant_places writer ~prefix:"__derived_theirs_" variant in
                   let pairs =
                     List.map2 (fun (field, left) (_, right) -> (field, left, right)) mine theirs
                   in
                   match_on writer (other ())
                     (arm writer
                        [ variant_pattern writer ~prefix:"__derived_theirs_" variant ]
                        (compare_pairs pairs)
                     ::
                     (if alone then []
                      else [ arm writer [ pattern writer Wildcard ] (expression writer False) ]))))
           variants)

let build_hash_body writer shape =
  let write_index state index =
    call writer (member writer state "write")
      [ argument (expression writer (Integer (Z.of_int index))) ]
  in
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
      match_on writer (expression writer Self_value)
        (List.mapi
           (fun index variant ->
             arm writer
               [ variant_pattern writer ~prefix:"__derived_mine_" variant ]
               (fold_fields
                  (write_index (local writer "hasher") index)
                  (bound_variant_places writer ~prefix:"__derived_mine_" variant)))
           variants)

let build_compare_body writer shape =
  let other () = local writer "other" in
  let ordering variant = well_known_variant writer variant in
  let rec compare_pairs = function
    | [] -> ordering Ordering_equal
    | [ (_, left, right) ] ->
        call_trait_method writer Ordered "compare" [ argument left; argument right ]
    | (_, left, right) :: rest ->
        match_on writer
          (call_trait_method writer Ordered "compare" [ argument left; argument right ])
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
  | Record { fields; _ } ->
      let pairs =
        List.map
          (fun field ->
            ( field,
              record_field_place writer (expression writer Self_value) field,
              record_field_place writer (other ()) field ))
          fields
      in
      compare_pairs pairs
  | Sum [ variant ] ->
      let mine = bound_variant_places writer ~prefix:"__derived_mine_" variant in
      let theirs = bound_variant_places writer ~prefix:"__derived_theirs_" variant in
      let pairs = List.map2 (fun (field, left) (_, right) -> (field, left, right)) mine theirs in
      match_on writer (expression writer Self_value)
        [
          arm writer
            [ variant_pattern writer ~prefix:"__derived_mine_" variant ]
            (match_on writer (other ())
               [
                 arm writer
                   [ variant_pattern writer ~prefix:"__derived_theirs_" variant ]
                   (compare_pairs pairs);
               ]);
        ]
  | Sum variants ->
      let tag_name = "__derived_theirs_tag" in
      let tag_expression =
        match_on writer (other ())
          (List.mapi
             (fun index variant ->
               arm writer
                 [ any_variant_pattern writer variant ]
                 (expression writer (Integer (Z.of_int index))))
             variants)
      in
      let compare_by_tag index =
        expression writer
          (If
             {
               condition =
                 binary writer (Comparison Less)
                   (expression writer (Integer (Z.of_int index)))
                   (local writer tag_name);
               then_ = expression_block writer (ordering Ordering_less);
               else_ = Some (Else (expression_block writer (ordering Ordering_greater)));
             })
      in
      let match_self =
        match_on writer (expression writer Self_value)
          (List.mapi
             (fun index variant ->
               let mine = bound_variant_places writer ~prefix:"__derived_mine_" variant in
               let theirs = bound_variant_places writer ~prefix:"__derived_theirs_" variant in
               let pairs =
                 List.map2 (fun (field, left) (_, right) -> (field, left, right)) mine theirs
               in
               arm writer
                 [ variant_pattern writer ~prefix:"__derived_mine_" variant ]
                 (match_on writer (other ())
                    [
                      arm writer
                        [ variant_pattern writer ~prefix:"__derived_theirs_" variant ]
                        (compare_pairs pairs);
                      arm writer [ pattern writer Wildcard ] (compare_by_tag index);
                    ]))
             variants)
      in
      expression writer
        (Block
           (block writer
              [
                let_statement writer ~annotation:(builtin_type writer UInt32) tag_name
                  tag_expression;
                statement writer (Expression match_self);
              ]))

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

let build_deserialize_body writer ~type_path ~generics ~source_generic ~invariants shape =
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
  let invariant_checks built_name =
    List.mapi
      (fun index quoted ->
        let holds =
          expression writer
            (Holds_invariant
               { value = local writer built_name; self_type = self_type writer; index })
        in
        let error_call =
          call writer
            (member writer (local writer "source") "error")
            [ argument (string_literal writer ("breaks the invariant `" ^ quoted ^ "`")) ]
        in
        let return_error =
          statement writer
            (Expression
               (expression writer
                  (Return
                     (Some
                        (call writer (well_known_variant writer Result_err) [ argument error_call ])))))
        in
        statement writer
          (Expression
             (expression writer
                (If
                   {
                     condition = expression writer (Prefix (Not, holds));
                     then_ = block writer [ return_error ];
                     else_ = None;
                   }))))
      invariants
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
      @ [ built_statement; end_statement ]
      @ invariant_checks built_name
      @ [ statement writer (Expression ok_expression) ])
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
                    ([ built_statement; end_statement ]
                    @ invariant_checks built_name
                    @ [ statement writer (Expression ok_expression) ])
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

let make_method_item ~type_item ~entry_span ~type_path ~generics ~invariants ~shape kind =
  let builder = make_builder () in
  let writer = { builder; span = entry_span } in
  let self_parameter ?mode () : Syntax.parameter = node writer (Syntax.Self_parameter mode) in
  let named_parameter ?mode name type_ : Syntax.parameter =
    node writer
      (Syntax.Named_parameter { name = lower_name writer name; mode; type_; default = None })
  in
  let fields = all_fields_of_shape shape in
  let signature, body =
    match kind with
    | Equal ->
        let signature : Syntax.signature =
          {
            name = Plain_name (lower_name writer "equal");
            generics = [];
            parameters = [ self_parameter (); named_parameter "other" (self_type writer) ];
            result = Some (Returns (builtin_type writer Bool));
            clauses = make_cost_clauses writer Equal_equal fields;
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
            clauses = make_cost_clauses writer Hash_hash fields;
          }
        in
        let body =
          if shape = No_body then None
          else Some (expression_block writer (build_hash_body writer shape))
        in
        (signature, body)
    | Ordered ->
        let ensures_clause : Syntax.clause list =
          if shape = No_body then []
          else
            [
              {
                kind =
                  Ensures
                    (call writer (local writer "identical")
                       [
                         argument (local writer "result");
                         argument (build_compare_body writer shape);
                       ]);
                condition = None;
                id = id writer;
              };
            ]
        in
        let signature : Syntax.signature =
          {
            name = Plain_name (lower_name writer "compare");
            generics = [];
            parameters = [ self_parameter (); named_parameter "other" (self_type writer) ];
            result = Some (Returns (well_known_type writer Ordering));
            clauses = ensures_clause @ make_cost_clauses writer Ordered_compare fields;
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
          else
            Some
              (build_deserialize_body writer ~type_path ~generics ~source_generic ~invariants shape)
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

let make_impl_top_level ~type_item ~entry_span ~trait_path ~type_path ~generics ~invariants ~shape
    kind : Syntax.top_level =
  let builder = make_builder () in
  let writer = { builder; span = entry_span } in
  let impl_generics = List.map (clone_generic writer ~extra_bound:(Some trait_path)) generics in
  let impl_definition : Syntax.definition =
    {
      visibility = None;
      kind =
        Impl
          {
            is_derived = true;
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
  let method_item =
    make_method_item ~type_item ~entry_span ~type_path ~generics ~invariants ~shape kind
  in
  { Syntax.definition; methods = [ method_item ] }

let expand ~resolve_trait ~type_path ~text (type_item : Syntax.definition Syntax.item) =
  match type_item.value.kind with
  | Type_definition { is_tuple; generics; body; clauses; _ } ->
      let shape = extract_shape ~is_tuple body in
      let invariants =
        List.filter_map
          (fun (clause : Syntax.type_clause) ->
            match clause.kind with
            | Type_invariant expr ->
                let span = type_item.positions.spans.(expr.id) in
                let raw = String.sub text (type_item.base + span.start) (span.stop - span.start) in
                Some (collapse_spaces raw)
            | Derives _ | Potential _ -> None)
          clauses
      in
      let seen = ref [] in
      List.concat_map
        (fun (clause : Syntax.type_clause) ->
          match clause.kind with
          | Derives traits ->
              List.filter_map
                (fun (written : Syntax.path_type) ->
                  match resolve_trait written.path with
                  | Some trait_path -> (
                      match find_kind trait_path with
                      | Some kind
                        when (not (List.exists (Path.equal trait_path) !seen))
                             && not
                                  (kind = Default
                                  && match body with Variants _ -> true | _ -> false) ->
                          seen := trait_path :: !seen;
                          let entry_span = type_item.positions.spans.(written.id) in
                          Some
                            (make_impl_top_level ~type_item ~entry_span ~trait_path ~type_path
                               ~generics ~invariants ~shape kind)
                      | _ -> None)
                  | None -> None)
                traits
          | Type_invariant _ | Potential _ -> [])
        clauses
  | _ -> []
