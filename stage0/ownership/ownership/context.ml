module Local_table = Hashtbl.Make (Structural_key.Make (struct
  type t = Core.local
end))

module Type_table = Hashtbl.Make (Structural_key.Make (struct
  type t = Types.ty
end))

type owned_scrutinee = { scrutinee : Core.local; written : Core.origin; is_part : bool }

type decided_type = {
  plain : bool Lazy.t;
  view : bool Lazy.t;
  holds_function : bool Lazy.t;
  holds_array : bool Lazy.t;
}

type context = {
  lookups : Lookups.t;
  list_bounds : Interface.Impls.bounds;
  mode_keywords : (Syntax.id, Core.mode_keyword) Hashtbl.t;
  bare_names : (Syntax.id, string) Hashtbl.t Lazy.t;
  parameter_types : (Syntax.id, Syntax.id) Hashtbl.t Lazy.t;
  places_without_keyword : (Syntax.id, Language.Mode.t) Hashtbl.t;
  names : string Local_table.t;
  origins : Core.origin Local_table.t;
  binding_modes : Language.Mode.t Local_table.t;
  literal_views : unit Local_table.t;
  owned_scrutinees : owned_scrutinee Local_table.t;
  types : Types.ty Local_table.t;
  decided_types : decided_type Type_table.t;
  mutable parameters : Core.local list;
  implements_capability : bool;
  is_constant : bool;
  mutable mutable_locals : Core.local list;
  mutable diagnostics : Catalog.diagnostic list;
  mutable must_be_disjoint : (Core.id list * Core.id list) list;
}

let is_copyable context type_ =
  Interface.Impls.is_copyable context.lookups.interface ~list_bounds:context.list_bounds type_

let decide context (type_ : Types.ty) =
  match Type_table.find_opt context.decided_types type_ with
  | Some decided -> decided
  | None ->
      let interface = context.lookups.interface and list_bounds = context.list_bounds in
      let decided =
        {
          plain = lazy (Interface.Impls.is_plain interface ~list_bounds type_);
          view = lazy (Interface.Impls.is_view interface ~list_bounds type_);
          holds_function = lazy (Interface.Impls.holds_function interface ~list_bounds type_);
          holds_array = lazy (Interface.Impls.holds_array interface type_);
        }
      in
      Type_table.replace context.decided_types type_ decided;
      decided

let holds_array context type_ = Lazy.force (decide context type_).holds_array
let is_plain context type_ = Lazy.force (decide context type_).plain
let is_type_view context type_ = Lazy.force (decide context type_).view
let holds_function context type_ = Lazy.force (decide context type_).holds_function
let lends_nothing context type_ = is_plain context type_ && not (holds_array context type_)

let is_view context type_ =
  let visited = Type_table.create 16 in
  let rec has_borrowing_view (ty : Types.ty) =
    if not (is_type_view context ty) then false
    else
      match Types.find_viewed ty with
      | Some viewed ->
          not
            (is_plain context viewed
            && (not (holds_array context viewed))
            && not (is_type_view context viewed))
      | None -> (
          match ty with
          | Types.Named { path; arguments } -> (
              match Well_known.find_builtin_type path with
              | Some (Storage | Array | Shared) ->
                  List.exists
                    (function Types.Type inner -> has_borrowing_view inner | Value _ -> false)
                    arguments
              | Some _ -> false
              | None ->
                  if Type_table.mem visited ty then false
                  else begin
                    Type_table.replace visited ty ();
                    match
                      Interface.Definition.find_type_interface context.lookups.interface path
                    with
                    | Some ({ shape = Record _; _ } as type_interface) ->
                        List.exists
                          (fun (field : Types.field) -> has_borrowing_view field.field_type)
                          (Option.value ~default:[]
                             (Types.instantiate_fields type_interface arguments))
                    | Some ({ shape = Sum _; _ } as type_interface) ->
                        List.exists
                          (fun (variant : Types.variant) ->
                            List.exists
                              (fun (field : Types.field) -> has_borrowing_view field.field_type)
                              (Option.value ~default:[] variant.fields))
                          (Option.value ~default:[]
                             (Types.instantiate_variants type_interface arguments))
                    | Some { shape = Todo_type; _ } -> true
                    | Some { shape = Builtin_type _; _ } | None -> false
                  end)
          | _ -> true)
  in
  has_borrowing_view type_

let find_concrete_callee_signature context (callee : Mir.callee) : Types.signature option =
  match callee.target with
  | Function { path; _ } -> Interface.Impls.read_signature context.lookups.interface path
  | Trait_method
      { name; receiver; evidence = Impl { impl; _ } | Derived_for_view { viewed = impl; _ }; _ } ->
      Interface.Impls.read_signature context.lookups.interface
        (Method { owner = impl; name; receiver })
  | Trait_method { evidence = Bound; _ } | Capability_method _ | Intrinsic _ | Indirect _ -> None

let collect_viewed_targets interface (type_ : Types.ty) : [ `Any | `Targets of Types.ty list ] =
  let exception Any_target in
  let visited = Type_table.create 16 in
  let targets = Type_table.create 8 in
  let rec visit (ty : Types.ty) =
    match Types.find_viewed ty with
    | Some viewed -> Type_table.replace targets viewed ()
    | None -> (
        match ty with
        | Types.Parameter _ | Types.Projection _ | Types.Function _ | Types.Error _ | Types.Hole
        | Types.Variable _ ->
            raise Any_target
        | Types.Never | Types.Integer -> ()
        | Types.Named { path; arguments } -> (
            match Well_known.find_builtin_type path with
            | Some (Storage | Array | Shared) ->
                List.iter (function Types.Type inner -> visit inner | Value _ -> ()) arguments
            | Some _ -> ()
            | None ->
                if not (Type_table.mem visited ty) then begin
                  Type_table.replace visited ty ();
                  match Interface.Definition.find_type_interface interface path with
                  | Some ({ shape = Record _; _ } as type_interface) ->
                      let fields =
                        Option.value ~default:[] (Types.instantiate_fields type_interface arguments)
                      in
                      List.iter (fun (field : Types.field) -> visit field.field_type) fields
                  | Some ({ shape = Sum _; _ } as type_interface) ->
                      let variants =
                        Option.value ~default:[]
                          (Types.instantiate_variants type_interface arguments)
                      in
                      List.iter
                        (fun (variant : Types.variant) ->
                          List.iter
                            (fun (field : Types.field) -> visit field.field_type)
                            (Option.value ~default:[] variant.fields))
                        variants
                  | Some { shape = Todo_type; _ } -> raise Any_target
                  | Some { shape = Builtin_type _; _ } | None -> ()
                end))
  in
  try
    visit type_;
    `Targets (Type_table.fold (fun target () collected -> target :: collected) targets [])
  with Any_target -> `Any

let type_may_contain interface ~(generics : Types.generic list) (source : Types.ty)
    (target : Types.ty) =
  let parameter_bounds_mention parameter target_param =
    List.exists
      (fun (generic : Types.generic) ->
        generic.generic = parameter
        &&
        match generic.kind with
        | Type_generic bounds ->
            List.exists
              (fun (bound : Types.trait_reference) ->
                List.exists
                  (function
                    | Types.Type arg ->
                        Types.exists (Types.equal (Types.Parameter target_param)) arg
                    | Value _ -> false)
                  bound.trait_arguments
                || List.exists
                     (fun (_, ty) -> Types.exists (Types.equal (Types.Parameter target_param)) ty)
                     bound.associated)
              bounds
        | Value_generic -> false)
      generics
  in
  let visited = Type_table.create 16 in
  let rec visit (ty : Types.ty) =
    if Types.equal ty target then true
    else
      match Types.find_viewed ty with
      | Some viewed -> visit viewed
      | None -> (
          match ty with
          | Types.Function _ | Types.Error _ | Types.Hole | Types.Variable _ -> true
          | Types.Never | Types.Integer -> false
          | Types.Parameter parameter -> (
              match target with
              | Types.Parameter target_param ->
                  parameter = target_param || parameter_bounds_mention parameter target_param
              | _ -> true)
          | Types.Projection _ -> (
              match target with
              | Types.Parameter _ -> Types.exists (Types.equal target) ty
              | _ -> true)
          | Types.Named { path; arguments } -> (
              match Well_known.find_builtin_type path with
              | Some Array -> (
                  match (arguments, target) with
                  | ( Types.Type element :: _,
                      Types.Named { path = target_path; arguments = [ Types.Type target_element ] }
                    )
                    when Well_known.is List target_path ->
                      visit element || Types.equal element target_element
                  | _ ->
                      List.exists
                        (function Types.Type inner -> visit inner | Value _ -> false)
                        arguments)
              | Some Storage -> (
                  match (arguments, target) with
                  | ( [ Types.Type element ],
                      Types.Named { path = target_path; arguments = [ Types.Type target_element ] }
                    )
                    when Well_known.is List target_path ->
                      visit element || Types.equal element target_element
                  | [ Types.Type element ], Types.Named { path = target_path; arguments = [] }
                    when Well_known.is String target_path
                         && Types.equal element (Types.make_builtin UInt8) ->
                      true
                  | _ ->
                      List.exists
                        (function Types.Type inner -> visit inner | Value _ -> false)
                        arguments)
              | Some Shared ->
                  List.exists
                    (function Types.Type inner -> visit inner | Value _ -> false)
                    arguments
              | Some _ -> false
              | None ->
                  if Type_table.mem visited ty then false
                  else begin
                    Type_table.replace visited ty ();
                    match Interface.Definition.find_type_interface interface path with
                    | Some ({ shape = Record _; _ } as type_interface) ->
                        let fields =
                          Option.value ~default:[]
                            (Types.instantiate_fields type_interface arguments)
                        in
                        List.exists (fun (field : Types.field) -> visit field.field_type) fields
                    | Some ({ shape = Sum _; _ } as type_interface) ->
                        let variants =
                          Option.value ~default:[]
                            (Types.instantiate_variants type_interface arguments)
                        in
                        List.exists
                          (fun (variant : Types.variant) ->
                            List.exists
                              (fun (field : Types.field) -> visit field.field_type)
                              (Option.value ~default:[] variant.fields))
                          variants
                    | Some { shape = Todo_type; _ } -> true
                    | Some { shape = Builtin_type _; _ } | None -> false
                  end))
  in
  visit source

let callee_argument_may_reach_return_view context (callee : Mir.callee) position =
  match find_concrete_callee_signature context callee with
  | None -> true
  | Some signature -> (
      let parameter_type =
        match signature.receiver with
        | Some (_, self_type) when position = 0 -> Some self_type
        | Some _ ->
            Option.map
              (fun (info : Types.parameter_info) -> info.type_)
              (List.nth_opt signature.parameters (position - 1))
        | None ->
            Option.map
              (fun (info : Types.parameter_info) -> info.type_)
              (List.nth_opt signature.parameters position)
      in
      match parameter_type with
      | None -> true
      | Some parameter_type -> (
          let interface = context.lookups.interface in
          match collect_viewed_targets interface (Types.extract_result_type signature.output) with
          | `Any -> true
          | `Targets targets ->
              List.exists
                (type_may_contain interface ~generics:signature.generics parameter_type)
                targets))

let list_callee_signatures context (callee : Mir.callee) : Types.signature list =
  let list_signatures path =
    Option.to_list (Interface.Impls.read_signature context.lookups.interface path)
  in
  match callee.target with
  | Function { path; _ } -> list_signatures path
  | Trait_method { trait; name; receiver; _ } ->
      list_signatures (Method { owner = trait.trait; name; receiver })
  | Capability_method { capability; name } ->
      list_signatures (Path.make_capability_method capability name)
  | Intrinsic _ | Indirect _ -> []

let stores_function context (callee : Mir.callee) position =
  let is_declared (signature : Types.signature) =
    let parameter =
      match signature.receiver with
      | None -> List.nth_opt signature.parameters position
      | Some _ when position = 0 -> None
      | Some _ -> List.nth_opt signature.parameters (position - 1)
    in
    match parameter with
    | Some parameter -> List.mem parameter.name signature.capture_free_parameters
    | None -> false
  in
  match callee.target with
  | Indirect _ -> true
  | _ -> List.exists is_declared (list_callee_signatures context callee)

let find_mode_keyword context (place : Core.origin) =
  Hashtbl.find_opt context.mode_keywords (Core_walk.locate_origin place)

let find_place_without_keyword context (place : Core.origin) =
  Hashtbl.find_opt context.places_without_keyword (Core_walk.locate_origin place)

let report context diagnostic =
  let description = Catalog.Ownership_description.describe diagnostic in
  let is_reported =
    List.exists
      (fun reported ->
        let (reported : Catalog.description) = Catalog.describe reported in
        reported.location = description.location && reported.message = description.message)
      context.diagnostics
  in
  if not is_reported then context.diagnostics <- Catalog.Ownership diagnostic :: context.diagnostics

let classify_binding_mode context (root : Place.root) : Language.Mode.t =
  match root with
  | Constant _ -> Read
  | Environment | Temporary _ -> Own
  | Local local ->
      Option.value ~default:Language.Mode.Own (Local_table.find_opt context.binding_modes local)

let views_literal context (root : Place.root) =
  match root with
  | Local local -> Local_table.mem context.literal_views local
  | Temporary _ | Constant _ | Environment -> false

let find_root context (root : Place.root) : Catalog.Ownership.root =
  match root with
  | Local Self -> Self
  | Local local -> (
      match
        (Local_table.find_opt context.names local, Local_table.find_opt context.origins local)
      with
      | Some name, _ -> Named name
      | None, Some origin -> Unnamed origin
      | None, None -> Compiler_bug.raise_bug ~stage:"Ownership" "a local that no body holds")
  | Temporary _ -> Temporary
  | Constant path -> Constant path
  | Environment -> Environment

let find_place context (place : Place.t) : Catalog.Ownership.place =
  {
    root = find_root context place.root;
    steps =
      List.map
        (function
          | Place.Field name -> Catalog.Ownership.Field name | Element _ | Range _ -> Indexed)
        place.steps;
  }

let note_owned_scrutinee context (body : Mir.Graph.body) ~bound ~(viewed : Mir.place) ~written =
  match (body.locals.(bound).kind, viewed.root) with
  | Source { local = binding; mode = Read; is_binding = true; _ }, Local scrutinee_local
    when not (List.mem scrutinee_local body.captures) -> (
      match body.locals.(scrutinee_local).kind with
      | Source { local = scrutinee; _ }
        when classify_binding_mode context (Local scrutinee) = Own
             && List.for_all
                  (function Mir.Field _ | Variant_field _ -> true | Element _ | Range _ -> false)
                  viewed.projections ->
          Local_table.replace context.owned_scrutinees binding
            { scrutinee; written; is_part = viewed.projections <> [] }
      | Source _ | Temporary | Lent _ -> ())
  | _ -> ()

let is_written_as context (written : Core.origin) (root : Catalog.Ownership.root) =
  let written = Core_walk.locate_origin written in
  match root with
  | Self -> Hashtbl.find_opt (Lazy.force context.bare_names) written = Some "self"
  | Named name -> Hashtbl.find_opt (Lazy.force context.bare_names) written = Some name
  | Unnamed origin -> Core_walk.locate_origin origin = written
  | Temporary | Constant _ | Environment -> false

let find_owned_scrutinee context (root : Place.root) : Catalog.Ownership.scrutinee option =
  match root with
  | Local local -> (
      match Local_table.find_opt context.owned_scrutinees local with
      | Some owned ->
          let scrutinee = find_root context (Local owned.scrutinee) in
          if is_written_as context owned.written scrutinee then
            Some { scrutinee; written = owned.written; is_part = owned.is_part }
          else None
      | None -> None)
  | Temporary _ | Constant _ | Environment -> None

let collect context (mir : Mir.Graph.t) ~mode_keywords =
  List.iter
    (fun (keyword : Core.mode_keyword) ->
      Hashtbl.replace context.mode_keywords keyword.place keyword)
    mode_keywords;
  let visit_body (body : Mir.Graph.body) =
    Array.iteri
      (fun local (info : Mir.local_info) ->
        (match info.kind with
        | Source { local = core; _ } ->
            Local_table.replace context.origins core info.origin;
            Option.iter (Local_table.replace context.names core) (Mir.find_local_name core)
        | Temporary | Lent _ -> ());
        match info.kind with
        | Source { local = core; mode; is_var; is_binding = true }
          when not (List.mem local body.captures) ->
            Local_table.replace context.binding_modes core mode;
            Local_table.replace context.types core info.type_;
            if is_var then context.mutable_locals <- core :: context.mutable_locals
        | Source _ | Temporary | Lent _ -> ())
      body.locals;
    Array.iter
      (fun (basic : Mir.Graph.basic_block) ->
        List.iter
          (fun (statement : Mir.Graph.statement) ->
            match statement.kind with
            | Basic
                (Assign
                   {
                     target = { root = Local local; projections = [] };
                     value = Operand (Borrow { place = { root = Literal _; _ }; _ });
                   }) -> (
                match body.locals.(local).kind with
                | Source { local = core; is_binding = true; _ } ->
                    Local_table.replace context.literal_views core ()
                | Source { is_binding = false; _ } | Temporary | Lent _ -> ())
            | Basic
                (Assign
                   {
                     target = { root = Local bound; projections = [] };
                     value = Operand (Borrow { place = viewed; mode = Read; origin; _ });
                   }) ->
                note_owned_scrutinee context body ~bound ~viewed ~written:origin
            | Basic _ | Provide_start _ | Provide_end -> ())
          basic.statements)
      body.blocks
  in
  visit_body mir.body;
  Array.iter visit_body mir.lambdas;
  context.parameters <-
    List.rev
      (List.filter_map
         (fun local ->
           match mir.body.locals.(local).kind with
           | Source { local = core; _ } -> Some core
           | Temporary | Lent _ -> None)
         mir.body.parameters)

let find_copy context type_ (moved : Core.origin) : Catalog.Ownership.copy option =
  if is_copyable context type_ then
    Some
      {
        moved;
        own_keyword =
          (match find_mode_keyword context moved with
          | Some { mode = Own; written; operand; _ } -> Some (Written written, Written operand)
          | Some { mode = Read | Mut; _ } | None -> None);
      }
  else None

let cover_with_mode_keyword context (place : Core.origin) : Core.origin Catalog.range =
  match find_mode_keyword context place with
  | Some { written; _ } -> { covering = [ Written written; place ] }
  | None -> { covering = [ place ] }

let find_view_declaration context (root : Place.root) : Catalog.Ownership.view_declaration option =
  match root with
  | Local local when classify_binding_mode context root = Read -> (
      match
        (Local_table.find_opt context.origins local, Local_table.find_opt context.types local)
      with
      | Some (Written name), Some type_ when not (lends_nothing context type_) ->
          Option.map
            (fun type_node : Catalog.Ownership.view_declaration ->
              { type_node = Written type_node; view_type = Types.make_view type_ })
            (Hashtbl.find_opt (Lazy.force context.parameter_types) name)
      | _ -> None)
  | Local _ | Temporary _ | Constant _ | Environment -> None
