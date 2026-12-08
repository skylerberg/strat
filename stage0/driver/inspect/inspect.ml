module References = References

let find_at table id = if id < Array.length table then table.(id) else None

let show_type (tables : Infer.tables) id =
  match find_at tables.types id with
  | Some (Types.Error _ | Types.Hole) -> "not decided yet"
  | Some type_ -> Types.show type_
  | None -> "an unknown type"

let show_local_type (tables : Infer.tables) id =
  match find_at tables.local_types id with
  | Some type_ -> Types.show type_
  | None -> "an unknown type"

let show_from_tables (tables : Infer.tables option) show id =
  match tables with Some tables -> show tables id | None -> "an unknown type"

type unfinished = {
  keyword : [ `Todo | `Echo ];
  id : Syntax.id option;
  span : Source.Definition_span.t;
}

let list_unfinished (spans : Source.Definition_span.t array) (definition : Syntax.definition) =
  let unfinished = ref [] in
  let add keyword id (span : Source.Definition_span.t) =
    unfinished := { keyword; id; span } :: !unfinished
  in
  Syntax_walk.walk_definition
    {
      Syntax_walk.ignore_all with
      expression =
        (fun value ->
          match value.kind with
          | Todo -> add `Todo (Some value.id) spans.(value.id)
          | Echo _ -> add `Echo (Some value.id) spans.(value.id)
          | _ -> ());
    }
    definition;
  (match definition.kind with
  | Type_definition { name; body = Type_todo; _ } -> add `Todo None spans.(name.id)
  | _ -> ());
  List.sort (fun left right -> compare left.span.start right.span.start) !unfinished

type written = {
  text : string;
  spans : Source.Definition_span.t array;
  definition : Syntax.definition;
}

type goal = { assumptions : string list; conclusions : string list }
type expectation = Value of string | Proof of goal | Defined_type
type hole = { offset : int; expectation : expectation; scope : (string * string) list }

let quote_on_one_line (written : written) id =
  String.concat " "
    (List.filter
       (fun line -> line <> "")
       (List.map String.trim
          (String.split_on_char '\n' (Source.Definition_span.quote written.text written.spans.(id)))))

let quote_law_body written (body : Syntax.block) =
  match body.statements with
  | [ statement ] -> quote_on_one_line written statement.id
  | _ -> quote_on_one_line written body.id

let find_law (trait : written) name =
  match trait.definition.kind with
  | Trait { members; _ } ->
      List.find_map
        (fun (member : Syntax.trait_member Syntax.node) ->
          match member.kind with Law law when law.name.text = name -> Some law | _ -> None)
        members
  | _ -> None

let read_goal ~path ~read_trait (written : written) =
  let of_clauses clauses =
    let quote_each choose =
      List.filter_map
        (fun (clause : Syntax.clause) ->
          Option.map
            (fun (value : Syntax.expression) -> quote_on_one_line written value.id)
            (choose clause.kind))
        clauses
    in
    {
      assumptions = quote_each (function Syntax.Requires value -> Some value | _ -> None);
      conclusions = quote_each (function Syntax.Ensures value -> Some value | _ -> None);
    }
  in
  match (written.definition.kind, path) with
  | Theorem { clauses; _ }, _ | Function { signature = { clauses; _ }; _ }, _ -> of_clauses clauses
  | Law_proof _, Path.Law_proof { owner = Path.Impl { trait = { path = trait_path; _ }; _ }; law }
    -> (
      match
        Option.bind (read_trait trait_path) (fun trait ->
            Option.map (fun law -> (trait, law)) (find_law trait law))
      with
      | Some (trait, (law : Syntax.law)) ->
          {
            assumptions =
              List.map
                (fun (value : Syntax.expression) -> quote_on_one_line trait value.id)
                law.requires;
            conclusions = [ quote_law_body trait law.body ];
          }
      | None -> { assumptions = []; conclusions = [] })
  | _ -> { assumptions = []; conclusions = [] }

let list_proof_spans (written : written) =
  let proofs = ref [] in
  Syntax_walk.walk_definition
    {
      Syntax_walk.ignore_all with
      statement =
        (fun statement ->
          match statement.kind with
          | Proof _ -> proofs := written.spans.(statement.id) :: !proofs
          | _ -> ());
    }
    written.definition;
  match written.definition.kind with
  | Theorem { body; _ } | Law_proof { body; _ } -> written.spans.(body.id) :: !proofs
  | _ -> !proofs

let stands_for_a_proof (tables : Infer.tables option) id =
  match Option.bind tables (fun (tables : Infer.tables) -> find_at tables.types id) with
  | None | Some (Types.Hole | Types.Error _) -> true
  | Some type_ -> Types.equal type_ Types.unit

let list_holes ~path ~read_trait (written : written) (resolved : Resolve.resolved) tables =
  let proof_spans = list_proof_spans written in
  let goal = lazy (read_goal ~path ~read_trait written) in
  List.filter_map
    (fun { keyword; id; span } ->
      match (keyword, id) with
      | `Echo, _ -> None
      | `Todo, None -> Some { offset = span.start; expectation = Defined_type; scope = [] }
      | `Todo, Some id ->
          Option.map
            (fun scope ->
              {
                offset = span.start;
                expectation =
                  (if
                     List.exists
                       (fun (proof : Source.Definition_span.t) ->
                         proof.start <= span.start && span.stop <= proof.stop)
                       proof_spans
                     && stands_for_a_proof tables id
                   then Proof (Lazy.force goal)
                   else Value (show_from_tables tables show_type id));
                scope =
                  List.map
                    (fun (name, (value : Resolve.value)) ->
                      ( name,
                        match value with
                        | Value_local binding -> show_from_tables tables show_local_type binding
                        | Value_generic _ -> "UInt64"
                        | Value_field _ -> "a field"
                        | Value_law_parameter _ -> "a parameter of the law" ))
                    scope;
              })
            (List.assoc_opt id resolved.holes))
    (list_unfinished written.spans written.definition)

type explanation = {
  text : string;
  meaning : string option;
  refers_to : Path.t option;
  type_ : string option;
}

let describe_target (target : Resolve.target) =
  match target with
  | Definition (_, path) -> (Printf.sprintf "the definition %s" (Path.show path), Some path)
  | Local _ -> ("a local variable or parameter", None)
  | Law_parameter _ -> ("a parameter of the law that this proves", None)
  | Binding -> ("a name bound here", None)
  | Type_parameter _ | Value_parameter _ -> ("a generic parameter", None)
  | Capability_parameter _ -> ("a capability parameter", None)
  | Variant (path, name) -> (Printf.sprintf "the variant %s of %s" name (Path.show path), None)
  | Module { module_; _ } -> (Printf.sprintf "the module %s" (Path.show_module module_), None)
  | Field name -> (Printf.sprintf "the field %s" name, None)
  | Result_value -> ("the result, in a specification", None)
  | Old -> ("a value as it was when the function was called", None)
  | Identical -> ("identity of two values, in a specification", None)
  | Visited -> ("the values of the loop's iterations before, in a loop's clauses", None)
  | Final -> ("a mutable borrow's value when the borrow ends, in a specification", None)
  | Specification_function _ -> ("a specification function", None)

let explain_resolved (resolved : Resolve.resolved) (name : Syntax.name) =
  match find_at resolved.names name.id with
  | Some target ->
      let meaning, refers_to = describe_target target in
      (Some meaning, refers_to)
  | None -> (None, None)

let explain_definition path = (Some (Printf.sprintf "the definition %s" (Path.show path)), Some path)
let is_inside (span : Source.Definition_span.t) offset = span.start <= offset && offset <= span.stop

let find_known_type (tables : Infer.tables) id =
  Option.map (fun _ -> show_type tables id) (find_at tables.types id)

let explain_name ~(path : Path.t) (definition : Syntax.definition) (resolved : Resolve.resolved)
    (tables : Infer.tables option) (name : Syntax.name) =
  let is_declared =
    match References.find_declared_name definition with
    | Some declared -> declared.id = name.id
    | None -> false
  in
  let meaning, refers_to =
    if is_declared then explain_definition path else explain_resolved resolved name
  in
  let type_ =
    Option.bind tables (fun (tables : Infer.tables) ->
        Option.map Types.show (find_at tables.local_types name.id))
  in
  { text = name.text; meaning; refers_to; type_ }

let explain_at ~path (spans : Source.Definition_span.t array) (definition : Syntax.definition)
    (resolved : Resolve.resolved) (tables : Infer.tables option) ~text offset =
  let innermost = ref None in
  let calls = Hashtbl.create 8 in
  let rec visit (value : Syntax.expression) =
    if is_inside spans.(value.id) offset then begin
      (match value.kind with
      | Call (({ kind = Member _; _ } as callee), _) -> Hashtbl.replace calls callee.id value.id
      | _ -> ());
      (match value.kind with
      | Name _ | Member _ | Call _ | Bracket _ -> innermost := Some value
      | _ -> if !innermost = None then innermost := Some value);
      Syntax_walk.walk_expression_children (Syntax_walk.make_expression_visitor visit) value
    end
  in
  Syntax_walk.walk_definition_children (Syntax_walk.make_expression_visitor visit) definition;
  let name_at =
    List.find_opt
      (fun (name : Syntax.name) -> is_inside spans.(name.id) offset)
      (Syntax_walk.collect_names spans definition)
  in
  let is_written_in (value : Syntax.expression) (name : Syntax.name) =
    match value.kind with Name written | Member (_, written) -> written.id = name.id | _ -> false
  in
  match (!innermost, name_at) with
  | Some value, Some name when not (is_written_in value name) ->
      Some (explain_name ~path definition resolved tables name)
  | None, Some name -> Some (explain_name ~path definition resolved tables name)
  | None, None -> None
  | Some value, _ ->
      let written = Source.Definition_span.quote text spans.(value.id) in
      let meaning, refers_to =
        match value.kind with
        | Name name -> explain_resolved resolved name
        | _ -> (
            match tables with
            | Some tables -> (
                match find_at tables.resolutions value.id with
                | Some (Global { path; _ }) -> explain_definition path
                | Some resolution -> (Some (Infer.show_resolution resolution), None)
                | None -> (
                    match
                      Option.bind (Hashtbl.find_opt calls value.id) (find_at tables.callees)
                    with
                    | Some callee -> explain_definition callee
                    | None -> (None, None)))
            | None -> (None, None))
      in
      let type_ = Option.bind tables (fun tables -> find_known_type tables value.id) in
      Some { text = written; meaning; refers_to; type_ }
