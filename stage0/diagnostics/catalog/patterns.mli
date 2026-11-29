type witness =
  | Any
  | Boolean of bool
  | Integers of { low : Z.t; high : Z.t }
  | Variant of { variant : string; fields : field_witness list }
  | Record of field_witness list

and field_witness = { field : string; witness : witness }

type t =
  | Shadowing_arm of {
      arm : Source.origin;
      name : string;
      constant : Path.t;
      bindings : Source.origin list;
    }
  | Unreachable_arm of { arm : Source.origin }
  | Unreachable_alternative of {
      alternative : Source.origin;
      previous : Source.origin option;
      next : Source.origin option;
      is_after_alternatives : bool;
    }
  | Not_covered of {
      match_ : Source.origin;
      last_arm : Source.origin option;
      witness : witness list;
      other_witnesses : witness list list;
      may_have_more : bool;
    }
  | Refutable of { pattern : Source.origin; witness : witness }
