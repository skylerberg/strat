type clause = Catalog.Prover.quoted * Logic.term

type t = {
  list_requires : Logic.term list -> clause list;
  list_ensures :
    entries:Logic.term list -> exits:Logic.term list -> result:Logic.term -> clause list;
  has_ensures : bool;
}

let assume_requires (symbolic_state : State.symbolic_state) specification entries =
  State.restrict symbolic_state
    (Logic.conjunction (List.map snd (specification.list_requires entries)))

let oblige_each (symbolic_state : State.symbolic_state) location clauses ~describe =
  List.iter
    (fun (clause, term) -> Obligations.oblige symbolic_state location (describe clause) term)
    clauses

let oblige_requires symbolic_state location specification entries ~describe =
  let required = specification.list_requires entries in
  oblige_each symbolic_state location required ~describe;
  Logic.conjunction (List.map snd required)

let assume_ensures (symbolic_state : State.symbolic_state) specification ~entries ~exits ~result =
  List.iter
    (fun (_, term) -> Facts.assume symbolic_state term)
    (specification.list_ensures ~entries ~exits ~result)

let refine (symbolic_state : State.symbolic_state) location ~by refined entries ~havoc
    ~describe_ensures =
  let at_call = assume_requires symbolic_state refined entries in
  let executed =
    Option.map
      (fun (specify, describe) ->
        let by = specify at_call in
        let required = oblige_requires at_call location by entries ~describe in
        (by, State.restrict_unless_proven at_call required))
      by
  in
  if refined.has_ensures then begin
    let exits, result = havoc () in
    Option.iter (fun (by, returned) -> assume_ensures returned by ~entries ~exits ~result) executed;
    oblige_each at_call location
      (refined.list_ensures ~entries ~exits ~result)
      ~describe:describe_ensures
  end
