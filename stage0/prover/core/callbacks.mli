val bind_own :
  State.symbolic_state ->
  (Mir.source_local * string * Prover_tree.callback * State.symbolic_state option) list ->
  State.symbolic_state

val apply_function : Types.function_type -> Logic.term -> Logic.term list -> Logic.term
val returns_value : Types.function_type -> bool
val is_in_the_logic : Types.function_type -> bool
val declare_arguments : State.symbolic_state -> (Language.Mode.t * Types.ty) list -> Logic.term list

val make_input_variables :
  Types.function_type -> label:string -> numbers:int list -> (Logic.symbol * Logic.sort) list

type relation_variables = {
  inputs : (Logic.symbol * Logic.sort) list;
  changed : (int * (Logic.symbol * Logic.sort)) list;
  returned : (Logic.symbol * Logic.sort) list;
  entries : Logic.term list;
  exits : Logic.term list;
  result : Logic.term;
}

val make_relation_variables :
  Types.function_type -> label:string -> numbers:int list -> relation_variables

val make_callback_ensures :
  Types.function_type ->
  Logic.term ->
  entries:Logic.term list ->
  exits:Logic.term list ->
  result:Logic.term ->
  Logic.term

val apply_callback_ensures : Types.function_type -> Logic.term list -> Logic.term
val find_logic_link : Types.function_type -> Logic.term -> Logic.term option

type parameter_contract = (State.source * State.symbolic_state * Prover_tree.callback) option

val read_requires :
  parameter_contract -> Logic.term list -> (Catalog.Prover.quoted * Logic.term) list

val read_ensures :
  parameter_contract ->
  entries:Logic.term list ->
  exits:Logic.term list ->
  result:Logic.term ->
  (Catalog.Prover.quoted * Logic.term) list

val read_named_function :
  State.symbolic_state ->
  Invocation.site ->
  Path.t ->
  Types.instantiation ->
  is_argument:bool ->
  Logic.term

val check_read : State.symbolic_state -> Logic.term -> unit

val check_passed :
  State.symbolic_state ->
  at:Source.origin ->
  havoc_modified:
    (State.symbolic_state -> Types.ty -> Logic.term -> Types.modified list -> Logic.term option) ->
  Callee.t ->
  State.passed ->
  arguments:(int * Logic.term) list ->
  unit

val check_impl_contract :
  State.symbolic_state ->
  havoc_modified:
    (State.symbolic_state -> Types.ty -> Logic.term -> Types.modified list -> Logic.term option) ->
  parameter:string ->
  function_type:Types.function_type ->
  own:Prover_tree.callback ->
  trait:parameter_contract ->
  unit

val oblige_requires :
  State.symbolic_state -> Invocation.site -> Logic.term -> Logic.term list -> Logic.term

val assume_returned :
  State.symbolic_state ->
  Types.function_type ->
  Logic.term ->
  entries:Logic.term list ->
  exits:Logic.term list ->
  result:Logic.term ->
  unit
