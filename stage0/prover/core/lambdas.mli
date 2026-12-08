val run_lambda_body :
  ?enter:(State.symbolic_state -> State.symbolic_state) ->
  ?is_ghost:bool ->
  State.symbolic_state ->
  lambdas:Prover_tree.body array ->
  Prover_tree.body ->
  type_:Types.ty ->
  (State.symbolic_state * Logic.term) option

val run_code :
  obliges_witnesses:bool ->
  State.symbolic_state ->
  Prover_tree.t ->
  type_:Types.ty ->
  State.symbolic_state * Logic.term

val run_nested_tree :
  State.symbolic_state ->
  Prover_tree.nested_tree ->
  type_:Types.ty ->
  State.symbolic_state * Logic.term

val translate_lambda :
  State.symbolic_state ->
  site:Invocation.site ->
  State.lambda_code ->
  stated:Callbacks.parameter_contract ->
  State.symbolic_state * Logic.term

val make_passed_values :
  State.symbolic_state ->
  at:Source.origin ->
  Callee.t ->
  State.call_argument list ->
  State.passed list
