type removal =
  | Wildcard
  | Field_wildcard
  | Field_deletion of { field : Source.origin; next : Source.origin }

type occurrence = { binding : Source.origin; removal : removal }

type t =
  | Unread_variable of { binding : Source.origin; name : string }
  | Unused_variable of {
      name : string;
      binding : occurrence;
      alternatives : occurrence list;
      constant : Path.t option;
    }
  | Unreachable_code of { first : Source.origin; last : Source.origin }
  | Self_comparison of {
      comparison : Source.origin;
      operand : Source.origin;
      operator : Language.Comparison.t;
      is_float : bool;
    }
  | Unused_capability of {
      definition : Path.t;
      entry : Source.origin Description.range;
      siblings : Source.origin Description.siblings;
    }
  | Unmodified_part of {
      entry : Source.origin;
      function_ : Path.t;
      parameter : string;
      part : Types.modified;
      change : part_change;
    }
  | Unused_definition of {
      name : Source.origin;
      definition : Path.t;
      kind : definition_kind;
      is_used_by_unused : bool;
    }

and part_change =
  | Named_part_changed of Source.origin Description.siblings
  | Unnamed_part_changed
  | Parameter_unchanged

and definition_kind = Function | Constant
