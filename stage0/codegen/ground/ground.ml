type ty =
  | Named of { path : Path.t; arguments : argument list }
  | Function of function_type
  | Tuple of ty list
  | Never

and argument = Type of ty | Value of Z.t

and function_type = {
  parameters : (Language.Mode.t * ty) list;
  return_type : ty;
  uses : Path.t list;
}

type instantiation = {
  type_arguments : argument list;
  capability_arguments : (string * Path.t list) list;
}

let no_instantiation = { type_arguments = []; capability_arguments = [] }
let compare = Stdlib.compare

let make_builtin ?(arguments = []) builtin =
  Named { path = Well_known.make_builtin_type_path builtin; arguments }

let find_viewed = function
  | Named { path; arguments = [ Type viewed ] } when Well_known.find_builtin_type path = Some View
    ->
      Some viewed
  | Named _ | Function _ | Tuple _ | Never -> None

let find_mut = function
  | Named { path; arguments = [ Type inner ] } when Well_known.find_builtin_type path = Some Mut ->
      Some inner
  | Named _ | Function _ | Tuple _ | Never -> None

let rec erase_views ty =
  match find_viewed ty with
  | Some viewed -> erase_views viewed
  | None -> (
      match ty with
      | Named { path; arguments } ->
          Named
            {
              path;
              arguments =
                List.map
                  (function
                    | Type argument -> Type (erase_views argument) | Value _ as value -> value)
                  arguments;
            }
      | Tuple elements -> Tuple (List.map erase_views elements)
      | Function _ | Never -> ty)

let rec to_string = function
  | Named { path; arguments = [ Type viewed ] } when Well_known.find_builtin_type path = Some View
    ->
      "view " ^ to_string viewed
  | Named { path; arguments = [ Type inner ] } when Well_known.find_builtin_type path = Some Mut ->
      "mut " ^ to_string inner
  | Named { path; arguments = [] } -> Path.show_name path
  | Named { path; arguments } -> Path.show_name path ^ show_arguments arguments
  | Function function_type ->
      let parameters =
        List.map
          (fun (mode, ty) -> Language.Mode.show_prefix mode ^ to_string ty)
          function_type.parameters
      in
      let return_type =
        match function_type.return_type with
        | Named { path; arguments = [] } when Well_known.find_builtin_type path = Some Unit -> ""
        | ty -> " -> " ^ to_string ty
      in
      let text = "fn(" ^ String.concat ", " parameters ^ ")" ^ return_type in
      if function_type.uses = [] then text
      else
        "(" ^ text ^ " uses "
        ^ String.concat ", " (List.map Path.show_name function_type.uses)
        ^ ")"
  | Tuple elements -> "(" ^ String.concat ", " (List.map to_string elements) ^ ")"
  | Never -> "Never"

and show_argument = function Type ty -> to_string ty | Value value -> Z.to_string value
and show_arguments arguments = "[" ^ String.concat ", " (List.map show_argument arguments) ^ "]"
