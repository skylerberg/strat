val output_ty : Ground.ty
val make_writer_signature : Memory_layout.env -> Ground.ty -> Lowered.signature

val list_writer_arguments :
  Memory_layout.env -> Ground.ty -> Lowered.place -> output:Lowered.operand -> Lowered.operand list

type writer = { value : Lowered.place; output : Lowered.operand; parameters : Lowered.local list }

val start_writer : Memory_layout.env -> Emit_c.Ir_builder.t -> Ground.ty -> writer

val emit_write_call :
  Memory_layout.env ->
  Emit_c.Ir_builder.t ->
  output:Lowered.operand ->
  Well_known.t ->
  Ground.ty ->
  Lowered.place ->
  unit

val emit_write_bytes_call :
  Memory_layout.env ->
  Emit_c.Ir_builder.t ->
  output:Lowered.operand ->
  Well_known.t ->
  buffer:Lowered.operand ->
  length:Lowered.operand ->
  unit
