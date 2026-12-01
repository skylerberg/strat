type t = {
  definition : Path.t;
  file : string;
  line : int;
  column : int;
  expectation : Inspect.expectation;
  in_scope : (string * string) list;
}

let read_written (names : Names.lookups) (source_lookups : Names.source) key : Inspect.written =
  {
    text = source_lookups.read_text key;
    spans = source_lookups.read_spans key;
    definition = names.read_definition key;
  }

let list_in_declaration snapshot database (names : Names.lookups) (source_lookups : Names.source)
    (key : Names.key) =
  let definition = names.read_definition key and spans = source_lookups.read_spans key in
  let has_todo =
    List.exists
      (fun (unfinished : Inspect.unfinished) -> unfinished.keyword = `Todo)
      (Inspect.list_unfinished spans definition)
  in
  match if has_todo then Database.read_resolved database key else None with
  | Some resolved ->
      let written : Inspect.written = { text = source_lookups.read_text key; spans; definition } in
      let ({ file; base } : Names.place) = source_lookups.read_place key in
      let source = Command_packages.read_source snapshot database file in
      List.map
        (fun (hole : Inspect.hole) ->
          let line, column = Source.compute_position source (base + hole.offset) in
          {
            definition = key.path;
            file = Source.path source;
            line;
            column;
            expectation = hole.expectation;
            in_scope = hole.scope;
          })
        (Inspect.list_holes ~path:key.path
           ~read_trait:(fun trait ->
             Option.map (read_written names source_lookups) (names.find_key trait))
           written resolved
           (Option.map
              (fun (checked : Infer.checked) -> checked.tables)
              (Database.read_checked_body database key)))
  | None -> []

let gather snapshot database files =
  let names = Database.make_name_lookups database in
  let source_lookups = Database.make_source_lookups database in
  List.concat_map
    (fun file ->
      List.sort
        (fun left right -> compare (left.line, left.column) (right.line, right.column))
        (List.concat_map
           (fun (declaration : Names.declaration) ->
             if declaration.key.ordinal = 0 then
               list_in_declaration snapshot database names source_lookups declaration.key
             else [])
           (names.list_declarations_in file)))
    files

let to_json hole =
  let encode_strings items = Json.List (List.map (fun item -> Json.String item) items) in
  Json.Object
    [
      ("definition", Json.String (Path.show hole.definition));
      ("file", Json.String hole.file);
      ("line", Json.Int hole.line);
      ("column", Json.Int hole.column);
      ( "kind",
        Json.String
          (match hole.expectation with
          | Value _ -> "value"
          | Proof _ -> "proof"
          | Defined_type -> "type") );
      ("type", match hole.expectation with Value type_ -> Json.String type_ | _ -> Json.Null);
      ( "goal",
        match hole.expectation with
        | Proof goal ->
            Json.Object
              [
                ("requires", encode_strings goal.assumptions);
                ("ensures", encode_strings goal.conclusions);
              ]
        | _ -> Json.Null );
      ( "in_scope",
        Json.List
          (List.map
             (fun (name, type_) ->
               Json.Object [ ("name", Json.String name); ("type", Json.String type_) ])
             hole.in_scope) );
    ]

let render hole =
  let location = Printf.sprintf "%s:%d:%d" hole.file hole.line hole.column in
  let lines =
    match hole.expectation with
    | Value type_ -> [ Printf.sprintf "%s: hole of type %s" location type_ ]
    | Defined_type ->
        [ Printf.sprintf "%s: the type %s is defined as todo" location (Path.show hole.definition) ]
    | Proof goal ->
        Printf.sprintf "%s: hole in a proof" location
        :: List.map (fun clause -> "    requires: " ^ clause) goal.assumptions
        @ List.map (fun clause -> "    ensures: " ^ clause) goal.conclusions
  in
  let in_scope =
    if hole.in_scope = [] then []
    else
      [
        "    in scope: "
        ^ String.concat ", " (List.map (fun (name, type_) -> name ^ ": " ^ type_) hole.in_scope);
      ]
  in
  String.concat "" (List.map (fun line -> line ^ "\n") (lines @ in_scope))
