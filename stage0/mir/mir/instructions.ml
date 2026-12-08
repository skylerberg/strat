type node = Core.id
type source_local = Core.local
type 'operand target = 'operand Core.target
type provided_capability = Core.provided
type local = int

type local_kind =
  | Source of { local : source_local; mode : Language.Mode.t; is_var : bool; is_binding : bool }
  | Temporary
  | Lent of Language.Mode.t

type local_info = {
  kind : local_kind;
  type_ : Types.ty;
  origin : Source.origin;
  has_several_bindings : bool;
  is_bound_from_a_local : bool;
}

type constant = Unit | Integer of Z.t | Float of float | Boolean of bool

type place = { root : root; projections : projection list }

and root =
  | Local of local
  | Constant of { path : Path.t; substitution : Types.substitution }
  | Literal of { value : Language.Literal.t; type_ : Types.ty }

and projection =
  | Field of string
  | Tuple_element of int
  | Variant_field of { variant : string; field : string }
  | Deref
  | Element of { node : node; index : operand; sequence : Types.ty; origin : Source.origin }
  | Range of {
      node : node;
      start : operand;
      stop : operand option;
      sequence : Types.ty;
      origin : Source.origin;
    }

and operand =
  | Use of { place : place; type_ : Types.ty; origin : Source.origin }
  | Borrow of { place : place; type_ : Types.ty; mode : Language.Mode.t; origin : Source.origin }
  | Take of { place : place; type_ : Types.ty; origin : Source.origin }
  | Immediate of { value : constant; type_ : Types.ty }

type callee = { target : operand target; uses : Types.capability_set }

type function_argument =
  | Function_reference of { path : Path.t; origin : Source.origin }
  | Lambda_expression of { body : int; origin : Source.origin; type_ : Types.ty }

type argument = {
  mode : Language.Mode.t;
  value : operand;
  function_ : function_argument option;
  is_lent_capture : bool;
}

type call = { callee : callee; arguments : argument list; node : node; origin : Source.origin }
type capture = { local : source_local; type_ : Types.ty; place : place; is_modified : bool }

type provided = {
  mode : Language.Mode.t;
  value : operand;
  type_ : Types.ty;
  provides : provided_capability list;
  origin : Source.origin;
}

type loan_duration = Loop_body | Provide_body | Operand_evaluation
type task = Branch of { fork : node; index : int } | Iteration of { loop : node }

type iteration =
  | Range of { start : operand; stop : operand; inclusive : bool }
  | Pull of { cursor : place; next : callee; next_origin : Source.origin }

type loop_element =
  | From_call of local
  | Sequence_element of { place : place; mode : Language.Mode.t }

type loop_elements = { element : loop_element; collection : place }
type loop_info = { node : node; schedule : Language.Loop_mode.t; origin : Source.origin }

type rvalue =
  | Operand of operand
  | Operation of {
      operation : Intrinsic.scalar;
      type_arguments : Types.argument list;
      operands : operand list;
    }
  | Compare of { comparison : Language.Comparison.t; left : operand; right : operand }
  | Not of operand
  | Construct of { variant : string option; fields : (string * operand) list; type_ : Types.ty }
  | Tuple of operand list
  | Array of operand list
  | Is_variant of { place : place; variant : string }
  | Convert of {
      conversion : Core.conversion;
      value : operand;
      converts_function_expression : bool;
    }
  | Copy of operand
  | Function_value of { path : Path.t; instantiation : Types.instantiation; is_argument : bool }
  | Lambda of { body : int; captures : capture list; is_argument : bool }
  | Value_parameter of Types.parameter

type basic =
  | Assign of { target : place; value : rvalue }
  | Call of { destination : place option; call : call }
  | Live of local list
  | Dead of local list
  | Assert of operand
  | Echo of operand
  | Loan_start of {
      loan : int;
      borrowed : operand;
      mode : Language.Mode.t;
      duration : loan_duration;
    }
  | Loan_end of int list

type changed = { origin : Source.origin; place : place; is_elements : bool }

let find_local_name : source_local -> string option = function
  | Declared { name; _ } | Trait_parameter { name; _ } -> Some name
  | Self -> Some "self"
  | Synthetic _ -> None

let extract_operand_type : operand -> Types.ty = function
  | Use { type_; _ } | Borrow { type_; _ } | Take { type_; _ } | Immediate { type_; _ } -> type_

let is_in_sequence (place : place) =
  List.exists
    (fun (projection : projection) ->
      match projection with
      | Element _ | Range _ -> true
      | Field _ | Tuple_element _ | Variant_field _ | Deref -> false)
    place.projections

let rec list_leading_fields : projection list -> string list = function
  | Field field :: projections -> field :: list_leading_fields projections
  | Deref :: projections -> list_leading_fields projections
  | (Tuple_element _ | Variant_field _ | Element _ | Range _) :: _ | [] -> []

let append_fields (place : place) fields =
  { place with projections = place.projections @ List.map (fun field -> Field field) fields }

let list_mut_provided_places (provided : provided list) =
  List.filter_map
    (fun (implementation : provided) ->
      match (implementation.mode, implementation.value) with
      | Language.Mode.Mut, Borrow { place; _ } -> Some place
      | Mut, (Use _ | Take _ | Immediate _) | (Read | Own), _ -> None)
    provided

let list_parameter_arguments (call : call) =
  List.filter (fun (argument : argument) -> not argument.is_lent_capture) call.arguments

let classify_changed_part (changed : changed) =
  let fields = list_leading_fields changed.place.projections in
  ( fields,
    match List.drop (List.length fields) changed.place.projections with
    | [] -> changed.is_elements
    | (Element _ | Range _) :: _ -> true
    | (Field _ | Tuple_element _ | Variant_field _ | Deref) :: _ -> false )

let list_passed_changed_places ~list_modified origin callee position place =
  match list_modified callee position with
  | Some modified ->
      List.map
        (fun (part : Types.modified) ->
          { origin; place = append_fields place part.field_path; is_elements = part.is_elements })
        modified
  | None -> [ { origin; place; is_elements = false } ]

let list_call_changed_places ~list_modified origin (call : call) =
  List.concat
    (List.mapi
       (fun position (argument : argument) ->
         match argument with
         | {
          mode = Language.Mode.Mut;
          value = Borrow { place; _ } | Use { place; _ };
          is_lent_capture;
          _;
         } ->
             if is_lent_capture then [ { origin; place; is_elements = false } ]
             else list_passed_changed_places ~list_modified origin call.callee position place
         | { mode = Mut; value = Take _ | Immediate _; _ } | { mode = Read | Own; _ } -> [])
       call.arguments)

let list_operand_mut_borrows origin = function
  | Borrow { place; mode = Language.Mode.Mut; _ } -> [ { origin; place; is_elements = false } ]
  | Borrow _ | Use _ | Take _ | Immediate _ -> []

let list_rvalue_mut_borrows origin = function
  | Operand operand -> list_operand_mut_borrows origin operand
  | Construct { fields; _ } ->
      List.concat_map (fun (_, operand) -> list_operand_mut_borrows origin operand) fields
  | Tuple operands | Array operands -> List.concat_map (list_operand_mut_borrows origin) operands
  | Operation _ | Compare _ | Not _ | Is_variant _ | Convert _ | Copy _ | Function_value _
  | Lambda _ | Value_parameter _ ->
      []

let list_basic_changed_places ~list_modified origin = function
  | Assign { target; value } ->
      { origin; place = target; is_elements = false } :: list_rvalue_mut_borrows origin value
  | Call { destination; call } ->
      (match destination with
        | Some target -> [ { origin; place = target; is_elements = false } ]
        | None -> [])
      @ list_call_changed_places ~list_modified origin call
  | Live _ | Dead _ | Assert _ | Echo _ | Loan_start _ | Loan_end _ -> []
