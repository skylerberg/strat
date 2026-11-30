val list_mains : Workspace.snapshot -> Path.package list -> Path.t list
val run : release:bool -> skip_proofs:bool -> arguments:string list -> Outcome.t
val build : dev:bool -> skip_proofs:bool -> output:string option -> Outcome.t
val install : path:string option -> root:string option -> name:string option -> Outcome.t
