val find_operand_origin : Mir.operand -> Core.origin option

val read_root :
  Theory.t ->
  substitution:Types.substitution ->
  read_local:(Mir.local -> Logic.term) ->
  Mir.root ->
  Vc.evaluated

val read_resolved_place :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  infos:Mir.local_info array ->
  ?from:Path.t ->
  read_local:(Mir.local -> Logic.term) ->
  read_place:(Mir.place -> Vc.evaluated) ->
  Mir.place ->
  Vc.evaluated

val eval_operand :
  Theory.t ->
  substitution:Types.substitution ->
  read_place:(Mir.place -> Vc.evaluated) ->
  Mir.operand ->
  Vc.evaluated

val eval_pure_rvalue :
  Theory.t ->
  source:Env.source ->
  substitution:Types.substitution ->
  infos:Mir.local_info array ->
  is_spec:bool ->
  read_place:(Mir.place -> Vc.evaluated) ->
  origin:Core.origin ->
  result_type:Types.ty ->
  Mir.rvalue ->
  Vc.evaluated option

val find_compiler_given_result :
  Theory.t -> Callee.trait_method -> Logic.term list -> Logic.term option

val eval_intrinsic_call :
  Theory.t ->
  source:Env.source ->
  is_spec:bool ->
  origin:Core.origin ->
  result_type:Types.ty ->
  Intrinsic.operation ->
  type_arguments:Types.argument list ->
  arg_types:Types.ty list ->
  arg_origins:Core.origin option list ->
  arg_terms:Logic.term list ->
  Vc.evaluated
