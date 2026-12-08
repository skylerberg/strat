type t =
  | Shape of Memory_layout.shape
  | Storage of Ground.ty
  | View of Ground.ty
  | Mut of Ground.ty
  | Handle
  | Shared of Ground.ty

let classify env (ty : Ground.ty) =
  match ty with
  | Named { path; arguments } -> (
      match (Well_known.find_builtin_type path, arguments) with
      | Some Storage, [ Type element ] -> Storage element
      | Some View, [ Type viewed ] -> (
          match Memory_layout.find_view_target env ty with
          | Some _ -> Shape (View_pointer viewed)
          | None -> View viewed)
      | Some Mut, [ Type inner ] -> Mut inner
      | Some Handle, [] -> Handle
      | Some Shared, [ Type value ] -> Shared value
      | _ -> Shape (Memory_layout.compute_shape env ty))
  | Function _ | Tuple _ | Never -> Shape (Memory_layout.compute_shape env ty)
