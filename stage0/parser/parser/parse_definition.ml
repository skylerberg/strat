let make_definition_node cursor start visibility kind : Syntax.definition =
  { visibility; kind; id = Cursor.allocate_id_from cursor start }

type written_visibility = {
  visibility : Syntax.visibility option;
  tokens : Token.t list;
  opaque : Token.t option;
}

let begins_after_internal = function
  | Token.Keyword (Fn | Let | Proof) | Lower ("const" | "static") -> true
  | kind -> (
      match Contextual_keyword.of_token kind with
      | Some (Type | Tuple | Transparent | Trait | Impl | Capability | Test | Theorem) -> true
      | _ -> false)

let parse_visibility cursor =
  match Cursor.peek_kind cursor with
  | Keyword Public ->
      let public = Cursor.take cursor in
      if Contextual_keyword.is cursor Opaque then
        let opaque = Cursor.take cursor in
        { visibility = Some Public_opaque; tokens = [ public; opaque ]; opaque = Some opaque }
      else { visibility = Some Public; tokens = [ public ]; opaque = None }
  | word
    when Contextual_keyword.of_token word = Some Internal
         && begins_after_internal (Cursor.peek_ahead cursor 1) ->
      { visibility = Some Internal; tokens = [ Cursor.take cursor ]; opaque = None }
  | _ -> { visibility = None; tokens = []; opaque = None }

let report_misplaced_visibility cursor (tokens : Token.t list) owner =
  match tokens with
  | [] -> ()
  | first :: _ ->
      let last = List.nth tokens (List.length tokens - 1) in
      let span = Source.make_span first.span.start last.span.stop in
      Cursor.report cursor span (Misplaced_visibility { owner })

let parse_type_head cursor : Syntax.type_head =
  let start = Cursor.index cursor in
  let path = Atoms.parse_upper_path cursor Type_name in
  let generics = Parse_expression.parse_generics cursor in
  { path; generics; id = Cursor.allocate_id_from cursor start }

let parse_definition_name cursor =
  match Cursor.peek_kind cursor with
  | Upper _ ->
      let head = parse_type_head cursor in
      Cursor.expect_punctuation cursor Dot;
      Syntax.Member_name (head, Atoms.lower_name cursor Method_name_after_dot)
  | _ -> Plain_name (Atoms.lower_name cursor Name)

let parse_parameter cursor : Syntax.parameter =
  let start = Cursor.index cursor in
  let kind =
    match (Cursor.peek_kind cursor, Cursor.peek_ahead cursor 1) with
    | Keyword Self_value, _ | Keyword (Mut | Own), Keyword Self_value ->
        let mode = Atoms.parse_mode cursor in
        Cursor.advance cursor;
        Syntax.Self_parameter mode
    | _ ->
        let name = Atoms.lower_name cursor Parameter_name in
        Cursor.expect_punctuation cursor Colon;
        let mode = Atoms.parse_mode cursor in
        let type_ = Parse_expression.parse_type_expression cursor in
        let default =
          if Cursor.accept_punctuation cursor Equal then
            Some (Parse_expression.parse_expression cursor)
          else None
        in
        Named_parameter { name; mode; type_; default }
  in
  { kind; id = Cursor.allocate_id_from cursor start }

let parse_parameters cursor ~method_ =
  if not (Cursor.is_punctuation cursor (Open Paren)) then Cursor.fail cursor Parameters_start;
  let parameters =
    Cursor.parse_bracketed cursor ~parse_item:parse_parameter ~recover:(fun span ->
        { kind = Parameter_error; id = Cursor.allocate_id cursor span })
  in
  List.iteri
    (fun index (parameter : Syntax.parameter) ->
      match parameter.kind with
      | Self_parameter _ when not method_ ->
          Cursor.report cursor (Cursor.read_file_span cursor parameter.id) Self_outside_method
      | Self_parameter _ when index > 0 ->
          Cursor.report cursor (Cursor.read_file_span cursor parameter.id) Self_not_first
      | _ -> ())
    parameters;
  parameters

let parse_result cursor =
  if Cursor.accept_punctuation cursor Arrow then
    Some (Syntax.Returns (Parse_expression.parse_type_expression cursor))
  else if Contextual_keyword.accept_after_optional_newline cursor Lends then begin
    let keyword = Cursor.peek cursor in
    let mode = Atoms.parse_mode cursor in
    if mode <> Some Mut then Cursor.report cursor keyword.span Lends_without_mut;
    Some (Lends (Parse_expression.parse_type_expression cursor))
  end
  else None

let parse_clauses cursor = Parse_expression.parse_signature_clauses cursor

let parse_optional_body cursor =
  if Parse_expression.opens_body cursor then Some (Parse_expression.parse_body cursor) else None

let parse_body cursor =
  match parse_optional_body cursor with
  | Some body -> body
  | None ->
      let stop = Cursor.compute_previous_stop cursor in
      let ends_member =
        match Cursor.peek_kind cursor with
        | Punctuation (Close Curly) | Newline | End_of_file -> true
        | _ -> false
      in
      if ends_member && not (Cursor.is_after_inserted_closer cursor) then begin
        Cursor.report cursor (Source.make_zero_width stop) Missing_body;
        let at = Cursor.make_definition_span cursor (Source.make_zero_width stop) in
        {
          statements = [ { kind = Statement_error; id = Cursor.allocate_id cursor at } ];
          id = Cursor.allocate_id cursor at;
        }
      end
      else Cursor.fail cursor Body_start

let parse_signature cursor ~is_proof_fn ~is_transparent ~name ~method_ : Syntax.signature =
  let generics = Parse_expression.parse_generics cursor in
  let parameters = parse_parameters cursor ~method_ in
  let result = parse_result cursor in
  let clauses = parse_clauses cursor in
  { is_proof_fn; is_transparent; name; generics; parameters; result; clauses }

let parse_function_signature cursor ~is_proof_fn ~is_transparent ~name =
  let method_ = match name with Syntax.Member_name _ -> true | Plain_name _ -> false in
  parse_signature cursor ~is_proof_fn ~is_transparent ~name ~method_

let is_transparent_proof_fn_start cursor =
  Contextual_keyword.of_token (Cursor.peek_kind cursor) = Some Transparent
  && Cursor.peek_ahead cursor 1 = Keyword Proof
  && Cursor.peek_ahead cursor 2 = Keyword Fn

let is_transparent_fn_start cursor =
  Contextual_keyword.of_token (Cursor.peek_kind cursor) = Some Transparent
  && Cursor.peek_ahead cursor 1 = Keyword Fn

let parse_members cursor ~allow_proof_fn ~allow_law_proof ~parse_member ~error =
  Parse_expression.expect_body_opening cursor;
  List.partition_map Fun.id
    (Cursor.parse_lines cursor
       ~parse_item:(fun cursor ->
         let start = Cursor.index cursor in
         let is_member_piece =
           Cursor.is_keyword cursor Fn || is_transparent_fn_start cursor
           || (allow_proof_fn && is_transparent_proof_fn_start cursor)
           || Cursor.is_keyword cursor Proof
              && (allow_law_proof || (allow_proof_fn && Cursor.peek_ahead cursor 1 = Keyword Fn))
         in
         if is_member_piece then Either.Right (Cursor.skip_piece cursor)
         else
           let kind = parse_member cursor in
           Either.Left { Syntax.kind; id = Cursor.allocate_id_from cursor start })
       ~recover:(fun span -> Either.Left { kind = error; id = Cursor.allocate_id cursor span }))

let parse_trait_member cursor =
  match Contextual_keyword.of_token (Cursor.peek_kind cursor) with
  | Some Type ->
      Cursor.advance cursor;
      let name = Atoms.parse_upper_name cursor Associated_type_name in
      Syntax.Associated_type
        ( name,
          if Cursor.accept_punctuation cursor Colon then Parse_expression.parse_bounds cursor
          else [] )
  | Some Capability ->
      Cursor.advance cursor;
      Associated_capability (Atoms.parse_upper_name cursor Associated_capability_set_name)
  | Some Law ->
      Cursor.advance cursor;
      let name = Atoms.lower_name cursor Law_name in
      let parameters = parse_parameters cursor ~method_:false in
      let rec list_premises list =
        if Contextual_keyword.accept_after_optional_newline cursor Requires then
          list_premises (Parse_expression.parse_expression cursor :: list)
        else List.rev list
      in
      let requires = list_premises [] in
      Law { name; parameters; requires; body = Parse_expression.parse_body cursor }
  | _ -> Cursor.fail cursor Trait_member

let parse_impl_member cursor =
  match Contextual_keyword.of_token (Cursor.peek_kind cursor) with
  | Some Type ->
      Cursor.advance cursor;
      let name = Atoms.parse_upper_name cursor Associated_type_name in
      Cursor.expect_punctuation cursor Equal;
      Syntax.Associated_definition (name, Parse_expression.parse_type_expression cursor)
  | Some Capability ->
      Cursor.advance cursor;
      let name = Atoms.parse_upper_name cursor Associated_capability_set_name in
      Cursor.expect_punctuation cursor Equal;
      Capability_definition (name, Parse_expression.parse_capability_uses cursor)
  | _ -> Cursor.fail cursor Impl_member

let parse_capability_member cursor : Syntax.capability_member = Cursor.fail cursor Capability_member

type container = In_trait | In_impl | In_capability

let parse_method_kind cursor ~(container : container) ~is_proof_fn ~transparent ~name =
  let signature =
    parse_signature cursor ~is_proof_fn ~is_transparent:(Option.is_some transparent) ~name
      ~method_:true
  in
  let kind =
    match container with
    | In_trait -> (
        match parse_optional_body cursor with
        | Some body -> Syntax.Function { signature; body }
        | None ->
            Option.iter (fun word -> Cursor.report cursor word Transparent_without_body) transparent;
            Method_declaration { signature with is_transparent = false })
    | In_impl -> Function { signature; body = parse_body cursor }
    | In_capability ->
        List.iter
          (fun (parameter : Syntax.parameter) ->
            match parameter.kind with
            | Self_parameter _ ->
                Cursor.report cursor (Cursor.read_file_span cursor parameter.id) Self_in_capability
            | _ -> ())
          signature.parameters;
        Method_declaration { signature with is_transparent = false }
  in
  if not (Cursor.is_at_end cursor) then Cursor.fail cursor Line_break_after_method;
  kind

let parse_method cursor ~container : Syntax.definition =
  let start = Cursor.index cursor in
  if
    container = In_impl && Cursor.is_keyword cursor Proof
    && Cursor.peek_ahead cursor 1 <> Keyword Fn
  then begin
    Cursor.advance cursor;
    let kind =
      match Atoms.lower_name cursor Law_name with
      | exception Cursor.Failed -> Syntax.Definition_error { intended = None; name = None }
      | law -> (
          match
            let body = parse_body cursor in
            if not (Cursor.is_at_end cursor) then Cursor.fail cursor Line_break_after_method;
            Syntax.Law_proof { law; body }
          with
          | kind -> kind
          | exception Cursor.Failed -> Syntax.Definition_error { intended = None; name = None })
    in
    make_definition_node cursor start None kind
  end
  else begin
    let transparent =
      if is_transparent_proof_fn_start cursor then Some (Cursor.take cursor).span
      else if is_transparent_fn_start cursor then begin
        let word = (Cursor.take cursor).span in
        Cursor.report cursor word Misplaced_transparent;
        None
      end
      else None
    in
    let is_proof_fn = Cursor.accept_keyword cursor Proof in
    Cursor.advance cursor;
    let intended = Some Syntax.Intended_function in
    let kind =
      match Atoms.lower_name cursor Method_name with
      | exception Cursor.Failed -> Syntax.Definition_error { intended; name = None }
      | name -> (
          let name = Syntax.Plain_name name in
          match parse_method_kind cursor ~container ~is_proof_fn ~transparent ~name with
          | kind -> kind
          | exception Cursor.Failed -> Definition_error { intended; name = Some name })
    in
    make_definition_node cursor start None kind
  end

let parse_fields cursor : Syntax.field list =
  let parse_field cursor : Syntax.field =
    let start = Cursor.index cursor in
    let name = Atoms.lower_name cursor Field_name in
    Cursor.expect_punctuation cursor Colon;
    let type_ = Parse_expression.parse_type_expression cursor in
    let default =
      if Cursor.accept_punctuation cursor Equal then Some (Parse_expression.parse_expression cursor)
      else None
    in
    { kind = Field_declaration { name; type_; default }; id = Cursor.allocate_id_from cursor start }
  in
  Cursor.parse_bracketed cursor ~parse_item:parse_field ~recover:(fun span ->
      { kind = Field_error; id = Cursor.allocate_id cursor span })

let parse_variants cursor =
  ignore (Cursor.accept_punctuation cursor Bar);
  let parse_variant cursor : Syntax.variant =
    let start = Cursor.index cursor in
    let indirect = Contextual_keyword.accept cursor Indirect in
    let name = Atoms.parse_upper_name cursor Variant_name in
    let fields =
      if Cursor.is_punctuation cursor (Open Paren) then Some (parse_fields cursor) else None
    in
    { indirect; name; fields; id = Cursor.allocate_id_from cursor start }
  in
  Cursor.parse_separated cursor ~separator:Bar parse_variant

let parse_type_clauses cursor =
  let rec gather clauses =
    match Contextual_keyword.peek_after_optional_newline cursor with
    | Some ((Invariant | Derives | Cost) as clause_word) ->
        if Cursor.is cursor Newline then Cursor.advance cursor;
        let start = Cursor.index cursor in
        Cursor.advance cursor;
        let kind =
          match clause_word with
          | Invariant -> Syntax.Type_invariant (Parse_expression.parse_expression cursor)
          | Derives -> Derives (Parse_expression.parse_path_type_list cursor)
          | _ ->
              ignore
                (Contextual_keyword.expect cursor ~accepted:[ Potential ]
                   ~category:Potential_cost_word ~expected:Potential_word);
              Potential (Parse_expression.parse_expression cursor)
        in
        gather
          (({ kind; id = Cursor.allocate_id_from cursor start } : Syntax.type_clause) :: clauses)
    | _ -> List.rev clauses
  in
  gather []

let parse_type_definition cursor ~name ~(tuple : Source.span option) =
  let generics = Parse_expression.parse_generics cursor in
  let body =
    if Cursor.is_punctuation cursor (Open Paren) then Syntax.Fields (parse_fields cursor)
    else if Cursor.accept_punctuation cursor Equal then
      if Cursor.accept_keyword cursor Todo then Type_todo else Variants (parse_variants cursor)
    else Cursor.fail cursor Type_body_start
  in
  let is_tuple =
    match (tuple, body) with
    | Some _, Fields (_ :: _ :: _) -> true
    | None, _ -> false
    | Some word, _ ->
        Cursor.report cursor word One_field_tuple;
        false
  in
  Syntax.Type_definition { is_tuple; name; generics; body; clauses = parse_type_clauses cursor }

let parse_trait cursor ~name =
  let generics = Parse_expression.parse_generics cursor in
  let requires =
    if Cursor.accept_punctuation cursor Colon then Parse_expression.parse_bounds cursor else []
  in
  let members, methods =
    parse_members cursor ~allow_proof_fn:true ~allow_law_proof:false
      ~parse_member:parse_trait_member ~error:Trait_member_error
  in
  (Syntax.Trait { name; generics; requires; members }, methods)

let parse_impl cursor =
  Cursor.advance cursor;
  if Contextual_keyword.is cursor Capability && Cursor.peek_ahead cursor 1 <> Punctuation Dot then begin
    Cursor.advance cursor;
    let capability = Parse_expression.parse_path_type cursor in
    Cursor.expect_keyword cursor For;
    let type_ = parse_type_head cursor in
    let uses =
      if Contextual_keyword.accept_after_optional_newline cursor Uses then
        Parse_expression.parse_capability_list cursor
      else []
    in
    let members, methods =
      parse_members cursor ~allow_proof_fn:false ~allow_law_proof:false
        ~parse_member:parse_capability_member ~error:Capability_member_error
    in
    (Syntax.Capability_impl { capability; type_; uses; members }, methods)
  end
  else begin
    (match if Cursor.is_punctuation cursor Less then Cursor.find_angle_closer cursor else None with
    | Some closer ->
        Habits.report_impl_parameters cursor ~opening:(Cursor.peek cursor);
        Cursor.skip_to cursor (closer + 1)
    | None -> ());
    let trait_ = Parse_expression.parse_path_type cursor in
    Cursor.expect_keyword cursor For;
    let type_ = parse_type_head cursor in
    let members, methods =
      parse_members cursor ~allow_proof_fn:true ~allow_law_proof:true
        ~parse_member:parse_impl_member ~error:Impl_member_error
    in
    (Syntax.Impl { trait_; type_; members }, methods)
  end

let parse_capability cursor ~name =
  let members, methods =
    parse_members cursor ~allow_proof_fn:false ~allow_law_proof:false
      ~parse_member:parse_capability_member ~error:Capability_member_error
  in
  (Syntax.Capability { name; members }, methods)

let parse_constant cursor ~name =
  Cursor.expect_punctuation cursor Colon;
  let type_ = Parse_expression.parse_type_expression cursor in
  Cursor.expect_punctuation cursor Equal;
  Syntax.Constant { name; type_; value = Parse_expression.parse_expression cursor }

let test cursor =
  Cursor.advance cursor;
  let name =
    match Cursor.peek_kind cursor with
    | String ({ tag = None; rest = [||]; _ } as literal) ->
        let start = Cursor.index cursor in
        Parse_expression.parse_string_literal cursor ~start ~modules:[] literal
    | String { tag = None; _ } ->
        Cursor.report cursor (Cursor.peek cursor).span Interpolated_test_name;
        raise Cursor.Failed
    | String _ -> Cursor.fail cursor Plain_test_name
    | _ -> Cursor.fail cursor Test_name
  in
  let uses =
    if Contextual_keyword.accept_after_optional_newline cursor Uses then
      Parse_expression.parse_capability_list cursor
    else []
  in
  Syntax.Test { name; uses; body = Parse_expression.parse_body cursor }

let parse_theorem cursor ~name =
  let generics = Parse_expression.parse_generics cursor in
  let parameters = parse_parameters cursor ~method_:false in
  let clauses = parse_clauses cursor in
  Syntax.Theorem { name; generics; parameters; clauses; body = Parse_expression.parse_body cursor }

type empty = |

let parse_top_level cursor ~parse_function =
  let start = Cursor.index cursor in
  let { visibility; tokens = visibility_tokens; opaque } = parse_visibility cursor in
  let reject_visibility owner = report_misplaced_visibility cursor visibility_tokens owner in
  let finish_definition kind =
    (match (visibility, opaque, kind) with
    | _, None, _
    | Some Public_opaque, Some _, Either.Left (Syntax.Type_definition _, _)
    | _, Some _, Left ((Impl _ | Capability_impl _ | Test _), _) ->
        ()
    | _, Some opaque, _ -> Cursor.report cursor opaque.span Misplaced_opaque);
    if not (Cursor.is_at_end cursor) then Cursor.fail cursor Line_break_after_definition;
    kind
  in
  let make_failure intended name = Either.Left (Syntax.Definition_error { intended; name }, []) in
  let parse_unnamed parse =
    match finish_definition (parse ()) with
    | kind -> kind
    | exception Cursor.Failed -> make_failure None None
  in
  let parse_named intended ~parse_name ~make_written_name ~parse =
    Cursor.advance cursor;
    match parse_name () with
    | exception Cursor.Failed -> make_failure (Some intended) None
    | parsed -> (
        match finish_definition (parse parsed) with
        | kind -> kind
        | exception Cursor.Failed -> make_failure (Some intended) (Some (make_written_name parsed)))
  in
  let make_plain name = Syntax.Plain_name name in
  let parse_upper expected () = Atoms.parse_upper_name cursor expected in
  let parse_type tuple =
    parse_named Intended_type ~parse_name:(parse_upper Defined_type_name)
      ~make_written_name:make_plain ~parse:(fun name ->
        Either.Left (parse_type_definition cursor ~name ~tuple, []))
  in
  let next = Cursor.peek_ahead cursor 1 in
  let has_name_following =
    visibility <> None || match next with Upper _ | Lower _ -> true | _ -> false
  in
  let kind =
    match (Cursor.peek_kind cursor, Contextual_keyword.of_token (Cursor.peek_kind cursor)) with
    | Keyword Fn, _ ->
        parse_named Intended_function
          ~parse_name:(fun () -> parse_definition_name cursor)
          ~make_written_name:Fun.id
          ~parse:(parse_function cursor ~is_proof_fn:false ~is_transparent:false)
    | _, Some Transparent when next = Keyword Proof && Cursor.peek_ahead cursor 2 = Keyword Fn ->
        Cursor.advance cursor;
        Cursor.advance cursor;
        parse_named Intended_function
          ~parse_name:(fun () -> parse_definition_name cursor)
          ~make_written_name:Fun.id
          ~parse:(parse_function cursor ~is_proof_fn:true ~is_transparent:true)
    | _, Some Transparent when next = Keyword Fn ->
        let word = (Cursor.take cursor).span in
        Cursor.report cursor word Misplaced_transparent;
        parse_named Intended_function
          ~parse_name:(fun () -> parse_definition_name cursor)
          ~make_written_name:Fun.id
          ~parse:(parse_function cursor ~is_proof_fn:false ~is_transparent:false)
    | _, Some Tuple when Contextual_keyword.of_token next = Some Type ->
        parse_type (Some (Cursor.take cursor).span)
    | _, Some Type when has_name_following -> parse_type None
    | _, Some Trait when has_name_following ->
        parse_named Intended_trait ~parse_name:(parse_upper Trait_name)
          ~make_written_name:make_plain ~parse:(fun name -> Either.Left (parse_trait cursor ~name))
    | _, Some Impl when has_name_following || next = Punctuation Less ->
        report_misplaced_visibility cursor visibility_tokens Impl_owner;
        parse_unnamed (fun () -> Either.Left (parse_impl cursor))
    | _, Some Capability when has_name_following ->
        parse_named Intended_capability ~parse_name:(parse_upper Capability_name)
          ~make_written_name:make_plain ~parse:(fun name ->
            Either.Left (parse_capability cursor ~name))
    | Keyword Let, _ ->
        parse_named Intended_constant
          ~parse_name:(fun () -> parse_definition_name cursor)
          ~make_written_name:Fun.id
          ~parse:(fun name -> Either.Left (parse_constant cursor ~name, []))
    | Lower (("const" | "static") as word), _ when has_name_following ->
        Habits.report_constant_keyword cursor ~token:(Cursor.peek cursor) ~word;
        parse_named Intended_constant
          ~parse_name:(fun () -> parse_definition_name cursor)
          ~make_written_name:Fun.id
          ~parse:(fun name -> Either.Left (parse_constant cursor ~name, []))
    | _, Some Test when visibility <> None || match next with String _ -> true | _ -> false ->
        reject_visibility Test_owner;
        parse_unnamed (fun () -> Either.Left (test cursor, []))
    | _, Some Theorem when has_name_following ->
        parse_named Intended_theorem
          ~parse_name:(fun () -> Atoms.lower_name cursor Theorem_name)
          ~make_written_name:make_plain
          ~parse:(fun name -> Either.Left (parse_theorem cursor ~name, []))
    | Keyword Proof, _ when next = Keyword Fn ->
        Cursor.advance cursor;
        parse_named Intended_function
          ~parse_name:(fun () -> parse_definition_name cursor)
          ~make_written_name:Fun.id
          ~parse:(parse_function cursor ~is_proof_fn:true ~is_transparent:false)
    | Lower written, _
      when Contextual_keyword.of_token next = Some Type
           && Cursor.peek_ahead cursor 2 <> Punctuation Dot ->
        let word = (Cursor.take cursor).span in
        Cursor.report cursor word (Misplaced_tuple_word { written });
        parse_type None
    | kind, _
      when visibility = None && Atoms.begins_statement kind
           && (kind <> Keyword Proof || next = Punctuation (Open Curly)) ->
        parse_unnamed (fun () ->
            Cursor.report cursor (Cursor.peek cursor).span Statement_at_top_level;
            raise Cursor.Failed)
    | _ -> parse_unnamed (fun () -> Cursor.fail cursor Definition)
  in
  Either.map
    ~left:(fun (kind, methods) -> (make_definition_node cursor start visibility kind, methods))
    ~right:(fun other -> (visibility, other))
    kind

let parse_definition cursor : Syntax.definition * Split.piece list =
  let parse_function cursor ~is_proof_fn ~is_transparent name :
      (Syntax.definition_kind * Split.piece list, empty) Either.t =
    let signature = parse_function_signature cursor ~is_proof_fn ~is_transparent ~name in
    Left (Function { signature; body = parse_body cursor }, [])
  in
  match parse_top_level cursor ~parse_function with
  | Left definition -> definition
  | Right (_, _) -> .

type example =
  | Whole of Syntax.definition * Split.piece list
  | Signature_alone of Syntax.visibility option * Syntax.signature

let parse_example cursor =
  let parse_function cursor ~is_proof_fn ~is_transparent name =
    let signature = parse_function_signature cursor ~is_proof_fn ~is_transparent ~name in
    match parse_optional_body cursor with
    | Some body -> Either.Left (Syntax.Function { signature; body }, [])
    | None -> Right signature
  in
  match parse_top_level cursor ~parse_function with
  | Left (definition, methods) -> Whole (definition, methods)
  | Right (visibility, signature) -> Signature_alone (visibility, signature)
