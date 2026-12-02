type t
type 'value outcome = Value of 'value | Failed | Blocked

exception Unusable of string
exception Cancelled

val with_cancellation : (unit -> bool) -> (unit -> 'result) -> 'result

type progress = { stage : Kind.stage; completed : int; total : int; building : Path.package option }

val with_progress : (progress option -> unit) -> (unit -> 'result) -> 'result
val with_building : Path.package -> (unit -> 'result) -> 'result
val create : ?on_bug:(Compiler_bug.t -> unit) -> ?loaded:string list -> Project.package list -> t

val build_package :
  loaded:string list -> ?check:(t -> unit) -> Project.package -> into:string -> unit

val export_package : t -> into:string -> unit
val update : ?on_bug:(Compiler_bug.t -> unit) -> t -> (Path.file * string option) list -> unit

val relayout :
  ?on_bug:(Compiler_bug.t -> unit) -> t -> loaded:string list -> Project.package list -> unit

val open_file :
  ?on_bug:(Compiler_bug.t -> unit) ->
  string ->
  compiler:string ->
  loaded:string list ->
  Project.package list ->
  t

val commit : t -> unit
val close : t -> unit
val close_uncommitted : t -> unit
val copy : t -> t
val merge_packages : string list -> into:string -> unit
val list_file_diagnostics : t -> Path.file -> Diagnostic.t list
val list_dependency_diagnostics : t -> Path.package -> (Source.t * Diagnostic.t list) list
val read_source : t -> Path.file -> Source.t

type proofs
type proof_scope = In_packages of Path.package list | In_files of Path.file list

val prove : ?on_bug:(Compiler_bug.t -> unit) -> t -> proof_scope -> Solver.t Lazy.t -> proofs
val list_evaluations : t -> proof_scope -> Lowered.Item.t list

type proof_site = { code : string; span : Source.span; shows : string }
type proof_state = { site : proof_site; is_proven : bool; trusts_compiled_code : bool }

val list_proof_states : t -> Path.file -> proof_state list
val list_proof_diagnostics : t -> Path.file -> Diagnostic.t list
val list_holes : proofs -> reached:Path.t list -> (Path.file * int * int * Path.t list) list
val make_interface_lookups : t -> Interface.Lookups.t
val read_resolved : t -> Names.key -> Resolve.resolved option
val read_checked_body : t -> Names.key -> Infer.checked option
val read_parsed : t -> Path.file -> Syntax.file
val find_main : t -> Path.package -> Path.t option

type read = {
  reader : Path.t;
  reader_kind : string;
  read : Path.t;
  read_kind : string;
  is_signature : bool;
}

val list_dependencies : t -> Path.t list -> read list
val list_dependents : t -> Path.t list -> read list

type counts = {
  kind : string;
  computed : int;
  unchanged : int;
  writes : int;
  reads : int;
  distinct_reads : int;
}

val count : (unit -> 'result) -> 'result * counts list

type statement_count = { statement : string; runs : int; steps : int; seconds : float }

val count_statements : (unit -> 'result) -> 'result * statement_count list

type change = { changed : Path.t; kind : string; is_signature : bool }

val list_changes : t -> t -> change list

type manifest_problem =
  | Not_a_capability of { dependency : Path.package; capability : Grant.capability }
  | Unused_dependency of Path.package

val list_manifest_problems : t -> Path.package -> manifest_problem list
val find_code_packages : t -> Path.package -> Path.package list option
val find_lowered_lookups : t -> Path.package list -> (Lowering.lowered_lookups, string) result
val make_name_lookups : t -> Names.lookups
val make_source_lookups : t -> Names.source
val list_definitions_naming : t -> Path.t -> Names.key list
val list_readers_of_module : t -> Path.module_ -> Names.key list * Path.file list

module Kind = Kind

module For_testing : sig
  type checker =
    | Parse
    | Resolve
    | Derive
    | Interface
    | Infer
    | Usage
    | Ownership
    | Package_checks
    | Package_usage

  val list_diagnostics : checker list -> t -> Path.file -> Diagnostic.t list
  val fragment_checkers : checker list
  val make_unchecked_interface_lookups : t -> Interface.Lookups.t
  val make_mir_lookups : t -> Mir.lookups
  val read_core : t -> Path.t -> (Core.t * Types.substitution) option

  val find_elaborated_interface :
    t -> Names.key -> Interface.Environment.elaborated_interface option

  val read_ownership : t -> Names.key -> (Mir.node list * Mir.node list) list outcome
  val list_unread : t -> string list
  val make_proof_lookups : t -> Prover.Lookups.t
  val find_proof : proofs -> Names.key -> Prover.proof outcome option

  val prove_rewritten :
    t -> Names.key -> rewrite:(Mir.t -> Mir.t) -> Solver.t Lazy.t -> Diagnostic.t list

  val render_rewritten : t -> Names.key -> rewrite:(Mir.t -> Mir.t) -> string
  val list_evaluation_roots : t -> proof_scope -> Lowered.Item.t list
  val block_proof : t -> Names.key -> unit
  val list_queries : t -> proof_scope -> (proof_site * string) list
  val lower_roots : ?on_bug:(Compiler_bug.t -> unit) -> t -> unit
  val propagate : ?on_bug:(Compiler_bug.t -> unit) -> t -> Solver.t Lazy.t -> unit

  type computed = { stage : Kind.stage; id : int }
  type observed = { recomputed : computed list; collected : int list }

  val observe : (unit -> 'result) -> 'result * observed
  val identify_key : Names.key -> int
  val identify_path : Path.t -> int
  val identify_trait_for_type : trait:Path.t -> type_:Path.t -> int
  val identify_file : Path.file -> int
  val identify_module : Path.module_ -> int
  val identify_package : Path.package -> int
  val identify_item : Lowered.Item.t -> int
  val list_reads : t -> Kind.stage -> int -> (Kind.target * int * string) list
  val mark_stale : t -> Kind.stage -> int list -> unit
  val forget : t -> Kind.stage -> int list -> unit
  val drain_stage : ?on_bug:(Compiler_bug.t -> unit) -> t -> Kind.stage -> unit
  val with_failing_unit : ?raising:exn -> Kind.stage -> int -> (unit -> 'result) -> 'result
  val add_root : t -> Lowered.Item.t -> unit
  val supply_lowered : t -> Lowered.Item.t -> Lowering.lowered -> unit
  val list_differences : t -> t -> (string * int) list
  val list_items : t -> Lowered.Item.t list
  val extend_package : loaded:string -> Project.package list -> t
end
