type definition_kind = Function | Constant

type t =
  | Unused_definition of {
      name : Source.origin;
      definition : Path.t;
      kind : definition_kind;
      is_used_by_unused : bool;
    }
  | Unused_parameter of { parameter : Source.origin; name : string; definition : Path.t }
