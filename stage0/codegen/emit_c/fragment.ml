let ( ++ ) = C_text.( ++ )

type kind = Functions of { nested : int; weight : int } | Static_data | Table_entries of Path.t

type function_text = {
  symbol : string;
  header : string;
  opening : Lowered.site option;
  body : C_text.segment list;
}

type function_pieces = {
  symbol : C_text.reference;
  header : C_text.t;
  opening : Lowered.site option;
  body : C_text.t;
  name_local : Lowered.local -> string;
}

type t = {
  item : Lowered.Item.t;
  kind : kind;
  functions : function_text list;
  definition : string;
  types : C_text.key list;
  environments : (C_text.key * string C_types.defined) list;
  prototypes : (string * string) list;
  statics : string list;
  sites : Lowered.site list;
  capabilities : Path.t list;
  helpers : C_runtime.helper list;
  references : Lowered.Item.t list;
  calls : (Path.t * int) list;
  called : Lowered.Item.t list;
  failures : (C_runtime.failure * Lowered.site) list;
  hash : string;
}

let is_environment : C_text.key -> bool = function Environment _ -> true | _ -> false

let resolve ~item ~name_local : C_text.reference -> string = function
  | Local local -> name_local local
  | Helper helper -> C_runtime.render_helper_name helper
  | Item referenced -> Mangling.render (Item referenced)
  | Type_name key -> Mangling.render (Type_name key)
  | Site site -> Mangling.render (Site site)
  | Byte_constant index -> Mangling.render (Byte_constant (item, index))
  | Nested_function index -> Mangling.render (Nested_function (item, index))
  | Nested_body index -> Mangling.render (Nested_body (item, index))
  | Static index -> Mangling.render (Static (item, index))
  | Capability capability -> Mangling.render (Capability capability)

let raise_local_outside_function local =
  C_runtime.raise_bug "local %d is named outside the function that holds it" local

let make (emission : Emission.t) ~kind ~references ~functions ~definition =
  let item = emission.item in
  let resolve = resolve ~item in
  let render_outside text =
    C_text.render text ~resolve:(resolve ~name_local:raise_local_outside_function)
  in
  let type_keys = C_types.list_keys emission.types in
  let functions =
    List.map
      (fun (pieces : function_pieces) : function_text ->
        let resolve = resolve ~name_local:pieces.name_local in
        {
          symbol = resolve pieces.symbol;
          header = C_text.render pieces.header ~resolve;
          opening = pieces.opening;
          body = C_text.render_segments pieces.body ~site:pieces.opening ~resolve;
        })
      functions
  and definition = render_outside definition
  and environments =
    List.filter_map
      (fun key ->
        if is_environment key then
          Some (key, C_types.map_defined render_outside (C_types.define emission.types key))
        else None)
      type_keys
  and prototypes =
    List.rev_map
      (fun (symbol, declaration) -> (render_outside symbol, render_outside declaration))
      emission.prototypes
  and statics =
    List.map render_outside
      (List.map
         (fun (index, text) ->
           Text "static const uint8_t " ++ Name (Byte_constant index)
           ++ Text (C_values.render_bytes_initializer text ^ ";\n"))
         (Emission.list_bytes emission)
      @ List.rev emission.statics)
  in
  {
    item;
    kind;
    functions;
    definition;
    types = List.filter (fun key -> not (is_environment key)) type_keys;
    environments;
    prototypes;
    statics;
    sites = List.sort_uniq compare emission.sites;
    capabilities = List.sort_uniq Path.compare emission.capabilities;
    helpers = emission.helpers_used;
    references;
    calls = List.rev emission.calls;
    called = List.rev emission.called;
    failures = List.rev emission.failures;
    hash =
      Blake3.derive_key ~context:"truss 2026-11-23 item fragment hash"
        (String.concat "\n"
           (List.concat_map
              (fun (text : function_text) ->
                text.header :: List.map (fun (segment : C_text.segment) -> segment.text) text.body)
              functions
           @ definition
             :: List.concat_map
                  (fun (key, (defined : string C_types.defined)) ->
                    [
                      Mangling.render (Type_name key);
                      (match defined.definition with
                      | Struct { body; _ } | Typedef body | Code_typedef body -> body);
                    ])
                  environments
           @ List.map snd prototypes @ statics));
  }
