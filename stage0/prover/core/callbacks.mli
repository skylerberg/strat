type expected = Contracts.clauses * Types.substitution * (int * Logic.term) list * Mir.callback

type relation_binders = {
  inputs : (int * Language.Mode.t * Types.ty * Logic.symbol) list;
  muts : (int * (Logic.symbol * Logic.sort)) list;
  result_binder : (Logic.symbol * Logic.sort) option;
  entries : (int * Logic.term) list;
  exits : (int * Logic.term) list;
  result_term : Logic.term;
  all_binders : (Logic.symbol * Logic.sort) list;
}

val is_in_the_logic : Types.function_type -> bool
val apply_function : Types.function_type -> Logic.term -> Logic.term list -> Logic.term
val make_relation_binders : Symbols.t -> string -> Types.function_type -> relation_binders

val make_callback_ensures_term :
  Types.function_type ->
  Logic.term ->
  Logic.sort ->
  (Language.Mode.t * Types.ty * Logic.term * Logic.term option) list ->
  Logic.term ->
  Logic.term

val emit_logic_link :
  Vc.builder -> Symbols.t -> Types.function_type -> Types.ty -> Logic.term -> unit

val bind_callback_inputs :
  Spec.context ->
  Core.local list ->
  (Types.ty * Logic.term * Logic.term option) list ->
  use_exit:bool ->
  Spec.context

val bind_expected :
  Spec.runner ->
  ?result:Logic.term ->
  expected ->
  (Types.ty * Logic.term * Logic.term option) list ->
  use_exit:bool ->
  Spec.context

val make_callback_base :
  Spec.runner ->
  source:Env.source ->
  substitution:Types.substitution ->
  ?result:Logic.term ->
  Store.t ->
  Store.callback_context option ->
  Env.source * Spec.context

val assume_formulas : Vc.builder -> Spec.context -> Mir.formula list -> unit

val assert_formulas :
  Vc.builder ->
  Spec.context ->
  make_check:(Mir.formula -> Logic.term -> Vc.check) ->
  Mir.formula list ->
  unit

val fresh_valid_term :
  Vc.builder -> Env.t -> Symbols.t -> string -> Types.ty -> Types.ty * Logic.term

val check_contract_subtyping :
  Vc.builder ->
  Places.context ->
  location:Obligation.location ->
  inputs:(Language.Mode.t * Types.ty) list ->
  output:Types.ty ->
  expected_cb:expected option ->
  list_modified:(int -> Types.modified list option) ->
  check_actual_requires:(Vc.builder -> (Language.Mode.t * Types.ty * Logic.term) list -> unit) ->
  assume_actual_ensures:
    (Vc.builder ->
    (Language.Mode.t * Types.ty * Logic.term * Logic.term option) list ->
    Types.ty ->
    Logic.term ->
    unit) ->
  unpromised:Catalog.Prover.unpromised ->
  unit

val check_impl_contract :
  Vc.builder ->
  Spec.runner ->
  source:Env.source ->
  substitution:Types.substitution ->
  store:Store.t ->
  parameter:string ->
  function_type:Types.function_type ->
  own:Mir.callback ->
  trait:(Store.callback_context * Mir.callback) option ->
  unit

val check_callback_param_subtyping :
  Vc.builder ->
  Places.context ->
  Store.t ->
  location:Obligation.location ->
  fn_type:Types.function_type ->
  arg_name:string ->
  arg_cb:Mir.callback ->
  inherited:Store.callback_context option ->
  expected_cb:expected option ->
  use:Catalog.Prover.function_use ->
  unit

val check_escaping_callback :
  Vc.builder -> Places.context -> Store.t -> term:Logic.term -> fn_ty:Types.ty -> unit

val verify_function_ref :
  Vc.builder ->
  Places.context ->
  path:Path.t ->
  instantiation:Types.instantiation ->
  fn_ty:Types.ty ->
  fn_val:Logic.term ->
  cb_opt:expected option ->
  check_escaping:bool ->
  origin:Core.origin ->
  unit

val lower_function_value_assign :
  Vc.builder ->
  Places.context ->
  Store.t ->
  target:Mir.place ->
  path:Path.t ->
  instantiation:Types.instantiation ->
  is_argument:bool ->
  rvalue:Mir.rvalue ->
  origin:Core.origin ->
  Places.outcome

val apply_indirect :
  Vc.builder ->
  Places.context ->
  Store.t ->
  callee_term:Logic.term ->
  fn_ty:Types.ty ->
  values:Store.passed_arg list ->
  origin:Core.origin ->
  result_type:Types.ty ->
  declared_result_type:Types.ty ->
  Store.t * Logic.term
