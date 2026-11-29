type witness =
  | Any
  | Boolean of bool
  | Integers of { low : Z.t; high : Z.t }
  | Variant of { variant : string; fields : field_witness list }
  | Record of field_witness list

and field_witness = { field : string; witness : witness }

type t =
  | Shadowing_arm of { arm : Source.origin; name : string; constant : Path.t }
  | Unreachable_arm of { arm : Source.origin }
  | Unreachable_alternative of { alternative : Source.origin; is_after_alternatives : bool }
  | Not_covered of {
      match_ : Source.origin;
      witness : witness list;
      other_count : int;
      may_have_more : bool;
    }
  | Refutable of { pattern : Source.origin; witness : witness }
