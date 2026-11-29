let make ?(severity = Diagnostic.Error) code location message : Nodes.description =
  { code = Patterns code; severity; location; message; notes = [] }

let unreachable = "Earlier arms already match everything this arm matches, so it is never reached."
let is_any (field : Patterns.field_witness) = field.witness = Any

let rec show_witness : Patterns.witness -> string = function
  | Any -> "_"
  | Boolean value -> if value then "true" else "false"
  | Integers { low; high } ->
      if Z.equal low high then Z.to_string low
      else Printf.sprintf "%s..=%s" (Z.to_string low) (Z.to_string high)
  | Variant { variant; fields = [] } -> variant
  | Record [] -> "()"
  | Variant { variant; fields = [ { witness = Any; _ } ] } -> variant ^ "(_)"
  | Variant { variant; fields } when List.for_all is_any fields -> variant ^ "(..)"
  | Record fields when List.for_all is_any fields -> "_"
  | Variant { variant; fields = [ only ] } ->
      Printf.sprintf "%s(%s)" variant (show_witness only.witness)
  | Record [ only ] -> Printf.sprintf "(%s)" (show_witness only.witness)
  | Variant { variant; fields } -> Printf.sprintf "%s(%s)" variant (show_fields fields)
  | Record fields -> Printf.sprintf "(%s)" (show_fields fields)

and show_fields fields =
  String.concat ", "
    (List.map
       (fun (field : Patterns.field_witness) -> field.field ^ ": " ^ show_witness field.witness)
       fields)

let show_row row = String.concat ", " (List.map show_witness row)

let describe : Patterns.t -> Nodes.description = function
  | Shadowing_arm { arm; name; constant } ->
      let written = Path.show constant in
      make Unreachable_arm (Build.at arm) ~severity:Warning
        [
          Text
            (Printf.sprintf
               "%s `%s` in an earlier arm binds a variable, which matches every value. To match \
                the constant, write `%s`."
               unreachable name written);
        ]
  | Unreachable_arm { arm } ->
      make Unreachable_arm (Build.at arm) ~severity:Warning [ Text unreachable ]
  | Unreachable_alternative { alternative; is_after_alternatives } ->
      make Unreachable_alternative (Build.at alternative) ~severity:Warning
        [
          Text
            (if is_after_alternatives then
               "The alternatives before this one already match everything it matches."
             else "Earlier arms already match everything this alternative matches.");
        ]
  | Not_covered { match_; witness; other_count; may_have_more } ->
      make Not_covered (Build.at match_)
        [
          Text
            (Printf.sprintf "This `match` does not cover every case: `%s` is not covered%s."
               (show_row witness)
               (match (other_count, may_have_more) with
               | 0, _ -> ""
               | _, true -> ", nor others"
               | 1, false -> ", nor 1 other"
               | count, false -> Printf.sprintf ", nor %d others" count));
        ]
  | Refutable { pattern; witness } ->
      make Refutable (Build.at pattern)
        [
          Text
            (Printf.sprintf
               "This pattern can fail: it does not match `%s`. Use `match`, an `is` test, or `let \
                ... else`."
               (show_witness witness));
        ]
