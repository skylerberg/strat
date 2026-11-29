type removal = Wildcard | Field_wildcard | Field_deletion | Every_alternative

type t =
  | Unread_variable of { binding : Source.origin; name : string }
  | Unused_variable of {
      name : string;
      binding : Source.origin;
      removal : removal;
      constant : Path.t option;
    }
  | Unreachable_code of { first : Source.origin }
  | Self_comparison of {
      comparison : Source.origin;
      operand : Source.origin;
      operator : Language.Comparison.t;
      is_float : bool;
    }
  | Unused_capability of { definition : Path.t; entry : Source.origin Description.range }
  | Unmodified_part of {
      entry : Source.origin;
      function_ : Path.t;
      parameter : string;
      part : Types.modified;
      is_parameter_changed : bool;
    }
  | Unused_definition of {
      name : Source.origin;
      definition : Path.t;
      kind : definition_kind;
      is_used_by_unused : bool;
    }

and definition_kind = Function | Constant
