type counts = { node_count : int; synthetic_local_count : int }

val build_contract :
  Lookups.t ->
  signatures:Signatures.t ->
  resolved:Resolve.resolved ->
  tables:Tables.t ->
  context:Interface.Elaborator.t ->
  package:Path.package ->
  key:Names.key ->
  definition:Syntax.definition ->
  elaborated:Interface.Environment.elaborated_interface ->
  law_parameters:(string * Types.ty) list ->
  has_syntax_error:(Names.Parts.part -> bool) ->
  Core.t * counts

val build_body :
  Lookups.t ->
  signatures:Signatures.t ->
  resolved:Resolve.resolved ->
  tables:Tables.t ->
  context:Interface.Elaborator.t ->
  package:Path.package ->
  key:Names.key ->
  definition:Syntax.definition ->
  elaborated:Interface.Environment.elaborated_interface ->
  law_parameters:(string * Types.ty) list ->
  counts:counts ->
  Core.block option

val attach_body : Core.t -> Core.block -> Core.t
val find_measure_condition : Core.loop_clause Core.conditional list -> Types.condition option

val list_capability_impls :
  Lookups.t ->
  list_bounds:Interface.Properties.Bounds.t ->
  package:Path.package ->
  Types.ty ->
  (Core.provided * Types.impl_interface) list

module For_testing : sig
  val is_written_expression : Syntax.expression -> Core.kind -> bool
end
