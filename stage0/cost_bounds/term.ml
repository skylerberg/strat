type t =
  | Integer of Z.t
  | Boolean of bool
  | Ghost of { ghost : int; type_ : Types.ty }
  | Read of Mir.operand
  | Prior of t
  | Measured of Types.ty
  | Empty_sequence of Types.ty
  | Result of Types.ty
  | Visited of Types.ty
  | Field of { value : t; field : string; type_ : Types.ty }
  | Variant_field of { value : t; variant : string; field : string; type_ : Types.ty }
  | Is_variant of { value : t; variant : string }
  | Call of { function_ : int; arguments : t list; type_ : Types.ty }
  | Sum of { function_ : int; elements : t }
  | Intrinsic of {
      operation : Intrinsic.operation;
      type_arguments : Types.argument list;
      arguments : t list;
      type_ : Types.ty;
    }
  | Function_call of {
      path : Path.t;
      instantiation : Types.instantiation;
      arguments : t list;
      type_ : Types.ty;
    }
  | Add of t * t
  | Subtract of t * t
  | Multiply of t * t
  | Max of t * t
  | If of { condition : t; then_ : t; else_ : t; type_ : Types.ty }
  | Compare of Language.Comparison.t * t * t
  | Not of t
  | Connective of Language.Connective.t * t * t

let integer value = Integer (Z.of_int value)
let zero = integer 0
let one = integer 1
let is_integer expected = function Integer value -> Z.equal value expected | _ -> false

let add left right =
  match (left, right) with
  | Integer left, Integer right -> Integer (Z.add left right)
  | Integer zero, other when Z.equal zero Z.zero -> other
  | other, Integer zero when Z.equal zero Z.zero -> other
  | _ -> Add (left, right)

let subtract left right =
  match (left, right) with
  | Integer left, Integer right -> Integer (Z.sub left right)
  | other, Integer zero when Z.equal zero Z.zero -> other
  | _ -> Subtract (left, right)

let multiply left right =
  if is_integer Z.zero left || is_integer Z.zero right then zero
  else if is_integer Z.one left then right
  else if is_integer Z.one right then left
  else
    match (left, right) with
    | Integer left, Integer right -> Integer (Z.mul left right)
    | _ -> Multiply (left, right)

let sum terms = List.fold_left add zero terms

let at_least_zero = function
  | Integer value -> Integer (Z.max value Z.zero)
  | term -> Max (term, zero)

let choose ~condition then_ else_ =
  match condition with
  | Boolean true -> then_
  | Boolean false -> else_
  | _ -> If { condition; then_; else_; type_ = Types.Integer }

let counter ghost = Ghost { ghost; type_ = Types.Integer }

let map_children transform term =
  match term with
  | Integer _ | Boolean _ | Ghost _ | Read _ | Measured _ | Empty_sequence _ | Result _ | Visited _
    ->
      term
  | Prior earlier -> Prior (transform earlier)
  | Field { value; field; type_ } -> Field { value = transform value; field; type_ }
  | Variant_field { value; variant; field; type_ } ->
      Variant_field { value = transform value; variant; field; type_ }
  | Is_variant { value; variant } -> Is_variant { value = transform value; variant }
  | Call { function_; arguments; type_ } ->
      Call { function_; arguments = List.map transform arguments; type_ }
  | Sum { function_; elements } -> Sum { function_; elements = transform elements }
  | Intrinsic { operation; type_arguments; arguments; type_ } ->
      Intrinsic { operation; type_arguments; arguments = List.map transform arguments; type_ }
  | Function_call { path; instantiation; arguments; type_ } ->
      Function_call { path; instantiation; arguments = List.map transform arguments; type_ }
  | Add (left, right) -> Add (transform left, transform right)
  | Subtract (left, right) -> Subtract (transform left, transform right)
  | Multiply (left, right) -> Multiply (transform left, transform right)
  | Max (left, right) -> Max (transform left, transform right)
  | If { condition; then_; else_; type_ } ->
      If
        { condition = transform condition; then_ = transform then_; else_ = transform else_; type_ }
  | Compare (comparison, left, right) -> Compare (comparison, transform left, transform right)
  | Not negated -> Not (transform negated)
  | Connective (connective, left, right) -> Connective (connective, transform left, transform right)

let list_children term =
  let children = ref [] in
  ignore
    (map_children
       (fun child ->
         children := child :: !children;
         child)
       term);
  List.rev !children

let sequence_of element =
  Types.Named { path = Well_known.make_path Sequence; arguments = [ Type element ] }

let rec type_of = function
  | Integer _ | Sum _ | Add _ | Subtract _ | Multiply _ | Max _ -> Types.Integer
  | Boolean _ | Is_variant _ | Compare _ | Not _ | Connective _ -> Types.bool
  | Read operand -> Mir.extract_operand_type operand
  | Empty_sequence element -> sequence_of element
  | Prior earlier -> type_of earlier
  | Ghost { type_; _ }
  | Measured type_
  | Result type_
  | Visited type_
  | Field { type_; _ }
  | Variant_field { type_; _ }
  | Call { type_; _ }
  | Intrinsic { type_; _ }
  | Function_call { type_; _ }
  | If { type_; _ } ->
      type_

let rec map_priors resolve term =
  match term with Prior earlier -> resolve earlier | _ -> map_children (map_priors resolve) term

let rec list_priors term =
  match term with
  | Prior earlier -> [ earlier ]
  | _ -> List.concat_map list_priors (list_children term)

let rec list_ghosts term =
  match term with
  | Ghost { ghost; _ } -> [ ghost ]
  | _ -> List.concat_map list_ghosts (list_children term)

let rec list_integers term =
  match term with
  | Integer value | Read (Immediate { value = Integer value; _ }) -> [ value ]
  | _ -> List.concat_map list_integers (list_children term)

let rec list_calls term =
  match term with
  | Call { function_; arguments; _ } -> function_ :: List.concat_map list_calls arguments
  | _ -> List.concat_map list_calls (list_children term)

let rec reads is_wanted term =
  match term with
  | Read operand -> is_wanted operand
  | _ -> List.exists (reads is_wanted) (list_children term)

let is_same_projection (left : Mir.projection) (right : Mir.projection) =
  match (left, right) with
  | Field left, Field right -> String.equal left right
  | Variant_field left, Variant_field right ->
      String.equal left.variant right.variant && String.equal left.field right.field
  | (Field _ | Variant_field _ | Element _ | Range _), _ -> false

let is_same_read (left : Mir.operand) (right : Mir.operand) =
  left == right
  ||
  match (left, right) with
  | ( Use { place = { root = Local left_local; projections = left_projections }; _ },
      Use { place = { root = Local right_local; projections = right_projections }; _ } ) ->
      left_local = right_local && List.equal is_same_projection left_projections right_projections
  | _ -> false

let rec collect_reads collected term =
  match term with
  | Read (Immediate _) -> collected
  | Read operand ->
      if List.exists (is_same_read operand) collected then collected else collected @ [ operand ]
  | _ -> List.fold_left collect_reads collected (list_children term)

let list_reads terms = List.fold_left collect_reads [] terms

type builder = {
  origin : Source.origin;
  locals : Mir.local_info Dynarray.t;
  read_argument : Mir.operand -> Mir.operand;
  measured : Mir.operand option;
}

let make_local_info origin type_ : Mir.local_info =
  { kind = Temporary; type_; origin; has_several_bindings = false; is_bound_from_a_local = false }

let add_local builder type_ =
  let local = Dynarray.length builder.locals in
  Dynarray.add_last builder.locals (make_local_info builder.origin type_);
  local

let make_place local : Mir.place = { root = Local local; projections = [] }

let use builder local type_ : Mir.operand =
  Use { place = make_place local; type_; origin = builder.origin }

let rec compile_into builder emit term : Mir.operand =
  let compile = compile_into builder emit in
  let compute type_ value =
    let local = add_local builder type_ in
    emit
      ({ kind = Basic (Assign { target = make_place local; value }); origin = builder.origin }
        : Mir.statement);
    use builder local type_
  in
  let compute_integer operation left right =
    let left = compile left in
    let right = compile right in
    compute Types.Integer
      (Operation { operation; type_arguments = [ Type Types.Integer ]; operands = [ left; right ] })
  in
  let call target arguments type_ =
    let arguments =
      List.map
        (fun value : Mir.argument ->
          { mode = Read; value = compile value; function_ = None; is_lent_capture = false })
        arguments
    in
    let local = add_local builder type_ in
    emit
      ({
         kind =
           Basic
             (Call
                {
                  destination = Some (make_place local);
                  call =
                    {
                      callee = { target; uses = Types.no_capabilities };
                      arguments;
                      origin = builder.origin;
                    };
                });
         origin = builder.origin;
       }
        : Mir.statement);
    use builder local type_
  in
  let choose_into type_ choice =
    let local = add_local builder type_ in
    emit
      ({ kind = Choose { target = make_place local; choice }; origin = builder.origin }
        : Mir.statement);
    use builder local type_
  in
  let place_of value =
    match compile value with
    | Use { place; _ } -> place
    | Immediate { type_; _ } as immediate -> (
        match compute type_ (Operand immediate) with
        | Use { place; _ } -> place
        | _ -> Compiler_bug.raise_bug ~stage:"cost_bounds" "a computed value is not a place")
    | Borrow _ | Take _ ->
        Compiler_bug.raise_bug ~stage:"cost_bounds" "a ghost term compiled to a borrow"
  in
  let project value projection type_ : Mir.operand =
    let place = place_of value in
    Use
      {
        place = { place with projections = place.projections @ [ projection ] };
        type_;
        origin = builder.origin;
      }
  in
  match term with
  | Integer value -> Immediate { value = Integer value; type_ = Types.Integer }
  | Boolean value -> Immediate { value = Boolean value; type_ = Types.bool }
  | Ghost { ghost; type_ } -> compute type_ (Specification (Ghost ghost))
  | Read (Immediate _ as immediate) -> immediate
  | Read operand -> builder.read_argument operand
  | Prior _ ->
      Compiler_bug.raise_bug ~stage:"cost_bounds"
        "a ghost term reads a value from before a call that its site did not resolve"
  | Measured _ -> (
      match builder.measured with
      | Some measured -> measured
      | None ->
          Compiler_bug.raise_bug ~stage:"cost_bounds"
            "a ghost statement reads the value that a potential's ghost function measures")
  | Empty_sequence element ->
      let sequence = sequence_of element in
      let local = add_local builder sequence in
      emit
        ({
           kind =
             Basic
               (Call
                  {
                    destination = Some (make_place local);
                    call =
                      {
                        callee =
                          {
                            target =
                              Function
                                {
                                  path = Well_known.make_method_path Sequence_empty;
                                  instantiation =
                                    { type_arguments = [ Type element ]; capability_arguments = [] };
                                };
                            uses = Types.no_capabilities;
                          };
                        arguments = [];
                        origin = builder.origin;
                      };
                  });
           origin = builder.origin;
         }
          : Mir.statement);
      use builder local sequence
  | Result type_ -> compute type_ (Specification Result)
  | Visited type_ -> compute type_ (Specification Visited)
  | Field { value; field; type_ } -> project value (Field field) type_
  | Variant_field { value; variant; field; type_ } ->
      project value (Variant_field { variant; field }) type_
  | Is_variant { value; variant } ->
      compute Types.bool (Is_variant { place = place_of value; variant })
  | Call { function_; arguments; type_ } ->
      let arguments = List.map compile arguments in
      compute type_ (Specification (Ghost_call { function_; arguments }))
  | Sum { function_; elements } ->
      let elements = compile elements in
      compute Types.Integer (Specification (Ghost_sum { function_; elements }))
  | Intrinsic { operation; type_arguments; arguments; type_ } ->
      call (Intrinsic { operation; type_arguments }) arguments type_
  | Function_call { path; instantiation; arguments; type_ } ->
      call (Function { path; instantiation }) arguments type_
  | Add (left, right) -> compute_integer Add left right
  | Subtract (left, right) -> compute_integer Subtract left right
  | Multiply (left, right) -> compute_integer Multiply left right
  | Max (left, right) ->
      let left = compile left in
      let right = compile right in
      choose_into Types.Integer
        (Conditional
           {
             condition =
               compile_block builder (fun builder emit ->
                   let local = add_local builder Types.bool in
                   emit
                     ({
                        kind =
                          Basic
                            (Assign
                               {
                                 target = make_place local;
                                 value = Compare { comparison = Greater_equal; left; right };
                               });
                        origin = builder.origin;
                      }
                       : Mir.statement);
                   use builder local Types.bool);
             then_ = { statements = []; value = Some left };
             else_ = { statements = []; value = Some right };
           })
  | If { condition; then_; else_; type_ } ->
      choose_into type_
        (Conditional
           {
             condition = compile_term_block builder condition;
             then_ = compile_term_block builder then_;
             else_ = compile_term_block builder else_;
           })
  | Compare (comparison, left, right) ->
      let left = compile left in
      let right = compile right in
      compute Types.bool (Compare { comparison; left; right })
  | Not negated -> compute Types.bool (Not (compile negated))
  | Connective (connective, left, right) ->
      choose_into Types.bool
        (Connective
           {
             connective;
             left = compile_term_block builder left;
             right = compile_term_block builder right;
           })

and compile_block builder produce : Mir.block =
  let statements = ref [] in
  let value = produce builder (fun statement -> statements := statement :: !statements) in
  { statements = List.rev !statements; value = Some value }

and compile_term_block builder term =
  compile_block builder (fun builder emit -> compile_into builder emit term)

let make_formula builder ~parameters ~type_ term : Mir.formula =
  let value = compile_term_block builder term in
  {
    parameters;
    locals = Dynarray.to_array builder.locals;
    value;
    type_;
    origin = builder.origin;
    lambdas = [||];
    holds_when = [];
  }

let compile ~origin ~arguments ~type_ term =
  let locals =
    Dynarray.of_list
      (List.map
         (fun argument -> make_local_info origin (Mir.extract_operand_type argument))
         arguments)
  in
  let read_argument operand : Mir.operand =
    match List.find_index (is_same_read operand) arguments with
    | Some parameter ->
        Use { place = make_place parameter; type_ = Mir.extract_operand_type operand; origin }
    | None ->
        Compiler_bug.raise_bug ~stage:"cost_bounds"
          "a ghost term reads a value that its statement's arguments leave out"
  in
  make_formula
    { origin; locals; read_argument; measured = None }
    ~parameters:(List.mapi (fun parameter _ -> parameter) arguments)
    ~type_ term

let compile_measured ~origin ~measured ~type_ term =
  let parameter : Mir.operand = Use { place = make_place 0; type_ = measured; origin } in
  let read_argument _ =
    Compiler_bug.raise_bug ~stage:"cost_bounds"
      "a potential's ghost function reads a value of the body it is measured in"
  in
  make_formula
    {
      origin;
      locals = Dynarray.of_list [ make_local_info origin measured ];
      read_argument;
      measured = Some parameter;
    }
    ~parameters:[ 0 ] ~type_ term
