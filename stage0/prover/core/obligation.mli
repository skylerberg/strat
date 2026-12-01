type value =
  | Boolean of bool
  | Integer of Z.t
  | Float of float
  | Constructed of { variant : string option; fields : (string * value) list }
  | Elements of value list

type run =
  | Evaluated of value
  | Unfinished of Catalog.Codegen.stop
  | Failed of Catalog.Codegen.stop

type location = Catalog.Prover.location = Node of Source.origin | Whole_definition

type t = {
  obligation : Catalog.Prover.obligation;
  instance : Catalog.Prover.instance;
  location : location;
  cited : (Names.key * Source.origin) option;
  query : Logic.query;
  has_untriggered_written_fact : bool;
  withheld : Path.t list;
  refutation : Logic.term option;
  has_run_result : bool;
  failed_runs : Catalog.Prover.failed_run list;
}

type outcome = {
  obligations : t list;
  holes : (Names.key * location) list;
  failed_evaluations : Catalog.Prover.t list;
}
