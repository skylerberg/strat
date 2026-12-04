type receiver =
  | No_receiver
  | Checked_receiver of Tables.argument
  | Written_receiver of Types.parameter_info

type completion

type prepared = {
  site : Argument_matching.site;
  parameters : Types.parameter_info list;
  declared : Types.parameter_info list;
  flatten : Types.ty -> Types.ty;
  receiver : receiver;
  completion : completion;
}

type resolved =
  | Prepared of prepared
  | Method_in_full of {
      method_path : Path.t;
      self_type : Types.ty;
      mode : Language.Mode.t;
      expected : Types.ty option;
    }
  | Unknown of Types.ty
  | Rejected of Types.ty

val prepare_function :
  State.state ->
  ?expected:Types.ty ->
  Syntax.expression ->
  Path.t ->
  Types.signature ->
  type_arguments:Syntax.bracket_item list ->
  resolved

val prepare_construction :
  State.state ->
  ?expected:Types.ty ->
  ?type_arguments:Types.argument list ->
  Syntax.expression ->
  Path.t ->
  string option ->
  resolved

val prepare_method_with_receiver :
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  ?type_arguments:Syntax.bracket_item list ->
  Syntax.expression ->
  receiver:Syntax.expression ->
  receiver_type:Types.ty ->
  Path.t ->
  resolved

val resolve_static_call :
  State.state ->
  ?expected:Types.ty ->
  Syntax.expression ->
  Types.ty ->
  Syntax.name ->
  Syntax.argument list ->
  resolved

val resolve_trait_call_in_full :
  State.state ->
  Syntax.expression ->
  Path.t ->
  trait_arguments:Types.argument list option ->
  Syntax.name ->
  resolved

val resolve_capability_call : State.state -> Syntax.expression -> Path.t -> Syntax.name -> resolved

val resolve_method_call :
  State.state ->
  State.env ->
  ?expected:Types.ty ->
  Syntax.expression ->
  base:Syntax.expression ->
  written_receiver_type:Types.ty ->
  receiver_type:Types.ty ->
  Syntax.name ->
  type_arguments:Syntax.bracket_item list ->
  resolved

val finish_call :
  State.state ->
  State.env ->
  Syntax.expression ->
  completion ->
  Tables.argument list ->
  string list ->
  Types.ty

val find_record_fields :
  State.state -> Core.origin -> Types.ty -> (Path.t * Types.field list, Types.ty) result

val find_opaque_error : State.state -> Core.origin -> Path.t -> Types.ty -> Types.ty option
val make_field_parameters : keeps_unlisted:bool -> Types.field list -> Types.parameter_info list
