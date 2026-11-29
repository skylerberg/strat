let rec extract_field_prefix = function
  | Mir.Field field :: rest -> field :: extract_field_prefix rest
  | _ -> []

let rec is_prefix_of prefix full =
  match (prefix, full) with
  | [], _ -> true
  | x :: xs, y :: ys -> x = y && is_prefix_of xs ys
  | _ :: _, [] -> false

let collapse_modified_parts parts =
  let grouped =
    List.fold_left
      (fun acc (key, fields) ->
        match List.assoc_opt key acc with
        | Some existing -> (key, fields :: existing) :: List.remove_assoc key acc
        | None -> (key, [ fields ]) :: acc)
      [] parts
  in
  List.concat_map
    (fun (key, field_lists) ->
      let unique = List.sort_uniq compare field_lists in
      List.filter_map
        (fun candidate ->
          if List.exists (fun other -> other <> candidate && is_prefix_of other candidate) unique
          then None
          else Some (key, candidate))
        unique)
    (List.rev grouped)

let collect_modified_parts (ctx : Places.context) (store : Store.t) (blocks : Mir.block list) =
  let env = ctx.runner.env in
  let parts = ref [] in
  let add_part key fields =
    if not (List.mem (key, fields) !parts) then parts := (key, fields) :: !parts
  in
  let combine_fields projections suffix =
    let prefix = extract_field_prefix projections in
    if List.for_all (function Mir.Field _ -> true | _ -> false) projections then prefix @ suffix
    else prefix
  in
  let add_local_with_fields local fields =
    add_part (Locals.make_key ctx.infos local) fields;
    List.iter
      (fun (_, (resolved : Mir.place)) ->
        match resolved.root with
        | Local root ->
            add_part (Locals.make_key ctx.infos root) (combine_fields resolved.projections fields)
        | Constant _ | Literal _ -> ())
      (Places.resolve_aliases ctx store { root = Local local; projections = [] })
  in
  let add_place_with_suffix (place : Mir.place) suffix =
    match place.root with
    | Local local -> add_local_with_fields local (combine_fields place.projections suffix)
    | Constant _ | Literal _ -> ()
  in
  let add_place place = add_place_with_suffix place [] in
  let add_call_mut_args (call : Mir.call) =
    let list_modified =
      Mir.list_callee_modified_parts ~read_signature:(Env.read_signature env) env.lookups.interface
        ctx.substitution call.callee
    in
    List.iteri
      (fun pos (arg : Mir.argument) ->
        if arg.mode = Language.Mode.Mut then
          match arg.value with
          | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> (
              match list_modified pos with
              | Some modified ->
                  List.iter
                    (fun (part : Types.modified) -> add_place_with_suffix place part.field_path)
                    modified
              | None -> add_place place)
          | Immediate _ -> ())
      call.arguments
  in
  let rec scan_block (block : Mir.block) = List.iter scan_statement block.statements
  and scan_statement (stmt : Mir.statement) =
    (match stmt.kind with
    | Basic (Assign { target; _ }) | Choose { target; _ } -> add_place target
    | Basic (Call { destination; call }) ->
        Option.iter add_place destination;
        add_call_mut_args call
    | Basic (Lend { part; call }) ->
        add_local_with_fields part [];
        add_call_mut_args call
    | While { failed; _ } -> List.iter scan_statement failed
    | For { iteration; part; _ } -> (
        add_local_with_fields part [];
        match iteration with Pull { cursor; _ } -> add_place cursor | Range _ -> ())
    | Provide { target; provided; _ } ->
        add_place target;
        List.iter
          (fun (item : Mir.provided) ->
            if item.mode = Language.Mode.Mut then
              match item.value with
              | Borrow { place; _ } | Use { place; _ } | Take { place; _ } -> add_place place
              | Immediate _ -> ())
          provided
    | Jump (Cancel { winner; returned; _ }) ->
        add_local_with_fields winner [];
        Option.iter (fun (_, local) -> add_local_with_fields local []) returned
    | Basic _ | Fork _ | Resume _ | Assert_by_bit_vector _ | Yield _ | Jump _ -> ());
    List.iter scan_block (Mir.list_nested_blocks stmt)
  in
  List.iter scan_block blocks;
  collapse_modified_parts (List.rev !parts)

let describe_key : Locals.local -> Catalog.Prover.value = function
  | Core_local Self -> Self_value
  | Core_local local -> (
      match Mir.find_local_name local with Some name -> Named name | None -> Temporary)
  | Mir_local _ -> Temporary

let build_changed_parts (ctx : Places.context) (store : Store.t) parts =
  let env = ctx.runner.env in
  List.filter_map
    (fun (key, fields) ->
      let info_opt =
        Array.find_map
          (fun (info : Mir.local_info) ->
            match (key, info.kind) with
            | Locals.Core_local expected, Source { local; _ } when expected = local -> Some info
            | _ -> None)
          ctx.infos
      in
      let declared_opt =
        match (info_opt, Locals.find_opt key store.types) with
        | Some info, _ -> Some (Encoding.substitute_declared_type env ctx.substitution info.type_)
        | None, Some ty -> Some ty
        | None, None -> None
      in
      Option.map
        (fun declared_root_type ->
          {
            Loop_costs.root_key = key;
            declared_root_type;
            root_description = describe_key key;
            fields;
          })
        declared_opt)
    parts

let collect_preserved_invariants (ctx : Places.context) (entry_store : Store.t) parts =
  let env = ctx.runner.env in
  List.filter_map
    (fun key ->
      match (Locals.find_opt key entry_store.locals, Locals.find_opt key entry_store.types) with
      | Some term, Some ty ->
          let valid = Validity_theory.make_valid_term env ty term in
          if valid = Logic.Boolean true then None
          else
            let valid_on_entry =
              if Store.is_known_valid entry_store ty term then Logic.Boolean true else valid
            in
            Some (key, ty, describe_key key, valid_on_entry)
      | _ -> None)
    (List.sort_uniq compare (List.map fst parts))

let assume_preserved_invariants vc (ctx : Places.context) (head_store : Store.t) preserved =
  List.iter
    (fun (key, ty, _, valid_on_entry) ->
      Option.iter
        (fun term ->
          let goal, assumptions =
            Places.expand_validity vc ctx.runner ~includes_ranges:false ~deep:true ty term
          in
          if goal <> Logic.Boolean true then (
            Vc.emit_assumes vc assumptions;
            Vc.emit_assume vc (Logic.( ==> ) valid_on_entry goal)))
        (Locals.find_opt key head_store.locals))
    preserved

let assert_preserved_invariants vc (ctx : Places.context) location (next_store : Store.t) preserved
    =
  List.iter
    (fun (key, ty, description, valid_on_entry) ->
      match Locals.find_opt key next_store.locals with
      | Some term when not (Store.is_known_valid next_store ty term) ->
          let goal, assumptions =
            Places.expand_validity vc ctx.runner ~includes_ranges:false ~deep:true ty term
          in
          if goal <> Logic.Boolean true then (
            Vc.emit_assumes vc assumptions;
            Vc.emit_assert vc
              (Vc.make_check location
                 (Preserved_invariant { type_ = ty; value = description })
                 (Logic.( ==> ) valid_on_entry goal)))
      | _ -> ())
    preserved
