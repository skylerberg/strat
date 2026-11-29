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
