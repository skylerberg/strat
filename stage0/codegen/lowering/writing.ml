let raise_bug format = Compiler_bug.raise_bug ~stage:"Writing" format
let output_ty = Storage.make_storage_type (Ground.make_builtin UInt8)

let make_output_parameter env =
  match Convention.classify_parameter env Mut output_ty with
  | Some parameter -> parameter
  | None -> raise_bug "storage of no size"

let find_value_parameter env ty =
  if Memory_layout.has_zero_size env ty then None
  else Some (Lowered.Pointer { target = Value ty; writable = false })

let make_writer_signature env ty : Lowered.signature =
  {
    parameters = Option.to_list (find_value_parameter env ty) @ [ make_output_parameter env ];
    result = None;
    returns = true;
  }

let list_writer_arguments env ty (place : Lowered.place) ~output =
  Option.fold ~none:[]
    ~some:(fun _ -> [ Lowered.Address { place; writable = false } ])
    (find_value_parameter env ty)
  @ [ output ]

type writer = { value : Lowered.place; output : Lowered.operand; parameters : Lowered.local list }

let start_writer env builder ty =
  let value, value_parameters =
    match find_value_parameter env ty with
    | Some parameter ->
        let pointer = Emit_c.Ir_builder.allocate_local builder parameter in
        (Lowered.make_deref_place pointer, [ pointer ])
    | None -> (Lowered.make_local_place (Emit_c.Ir_builder.allocate_local builder (Value ty)), [])
  in
  let output_pointer = Emit_c.Ir_builder.allocate_local builder (make_output_parameter env) in
  {
    value;
    output = Copy (Lowered.make_local_place output_pointer);
    parameters = value_parameters @ [ output_pointer ];
  }

let emit_write_call env builder ~output (writer : Well_known.t) ty (place : Lowered.place) =
  let parameter, argument =
    match Convention.classify_parameter env Read ty with
    | Some (Pointer _ as parameter) -> (parameter, Lowered.Address { place; writable = false })
    | Some parameter -> (parameter, Copy place)
    | None -> raise_bug "%s is written, and has no size" (Ground.to_string ty)
  in
  Emit_c.Ir_builder.emit builder
    (Call
       {
         target =
           Direct
             {
               function_ =
                 Item (Lowered.Item.make_code (Well_known.make_path writer) Ground.no_instantiation);
               signature =
                 Convention.make_signature [ make_output_parameter env; parameter ] Nothing;
             };
         arguments = [ output; argument ];
         result = Discarded;
       })

let emit_write_bytes_call env builder ~output writer ~buffer ~length =
  let bytes = Emit_c.Ir_builder.allocate_local builder (Value output_ty) in
  Emit_c.Ir_builder.emit builder
    (Assign (Lowered.make_local_place bytes, Storage.build_borrowed output_ty ~buffer ~length));
  emit_write_call env builder ~output writer output_ty (Lowered.make_local_place bytes)
