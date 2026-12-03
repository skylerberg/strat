val sort_in_dependency_order : Tracker.t -> Path.package list -> Path.package list
val make_names : Tracker.t -> Tracker.recorder -> Names.lookups
val make_interface : Tracker.t -> Tracker.recorder -> is_checked:bool -> Interface.Lookups.t

val make_elaboration :
  Tracker.t -> Tracker.recorder -> is_checked:bool -> Interface.Lookups.elaboration

val make_source : Tracker.t -> Tracker.recorder -> Names.source
val make_infer : Tracker.t -> Tracker.recorder -> Infer.Lookups.t
val make_mir : Tracker.t -> Tracker.recorder -> Mir.lookups
val make_call_edges : Tracker.t -> Tracker.recorder -> Call_edges.lookups
val may_abort : Tracker.t -> Tracker.recorder -> Path.t -> bool
val make_package_checks : Tracker.t -> Tracker.recorder -> Package_checks.Lookups.t
val locate_items : Tracker.t -> Path.package
val read_host_system : unit -> Libc.system
val make_evaluation_item : Catalog.Codegen.evaluated -> Lowered.Item.t
val is_worked_on : Tracker.t -> Path.package -> bool
val read_source : Tracker.t -> Tracker.recorder -> Path.file -> Source.t
val make_lowering : Tracker.t -> Tracker.recorder -> Lowering.Lookups.t
val make_proof : Tracker.t -> Tracker.recorder -> Prover.Lookups.t
val make_ownership : Tracker.t -> Tracker.recorder -> Ownership.Lookups.t

val instrument_costs :
  Tracker.t -> Tracker.recorder -> Names.key -> Prover.Lookups.t -> Prover.Lookups.t
