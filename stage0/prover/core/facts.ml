type unsupported = {
  location : Obligation.location;
  construct : Catalog.Prover.construct;
  foreign_definition : Path.t option;
}

exception Unsupported of unsupported

let is_home_source (environment : State.environment) (source : State.source) =
  source.key = environment.home && Path.equal source.definition environment.home.path

let is_home (symbolic_state : State.symbolic_state) =
  is_home_source symbolic_state.environment symbolic_state.source

let is_in_home_package (symbolic_state : State.symbolic_state) =
  Path.compare_package
    (Path.locate_package symbolic_state.source.definition)
    (Path.locate_package symbolic_state.environment.home.path)
  = 0

let raise_unsupported location construct =
  raise (Unsupported { location; construct; foreign_definition = None })

let run_in_source (symbolic_state : State.symbolic_state) read =
  try read ()
  with
  | Unsupported ({ foreign_definition = None; _ } as unsupported)
  when not (is_home symbolic_state)
  ->
    raise
      (Unsupported { unsupported with foreign_definition = Some symbolic_state.source.definition })

let raise_bug format = Compiler_bug.raise_bug ~stage:"Prover" format

let list_method_type_arguments (trait : Types.trait_reference) ~self_type arguments =
  trait.trait_arguments @ (Types.Type self_type :: arguments)

let read_parameter_name (parameter : Prover_tree.parameter) =
  match Mir.find_local_name parameter.local with
  | Some name -> name
  | None -> raise_bug "a parameter that no definition names"

let list_clauses (requires : Prover_tree.requirement list) =
  List.map (fun (requirement : Prover_tree.requirement) -> requirement.clause) requires

let declare_value_symbol (symbolic_state : State.symbolic_state) name sort =
  match List.rev symbolic_state.binders with
  | [] ->
      Query.declare symbolic_state.query (Logic.Constant (name, sort));
      Logic.Symbol name
  | outermost_first ->
      Query.declare symbolic_state.query
        (Logic.Function (name, List.map (fun (_, sort, _) -> sort) outermost_first, sort));
      Logic.Apply (name, List.map (fun (bound, _, _) -> Logic.Symbol bound) outermost_first)

let declare_fresh (symbolic_state : State.symbolic_state) label sort =
  declare_value_symbol symbolic_state
    (Query.make_ordered_fresh_name symbolic_state.query label)
    sort

let close_over_binders (symbolic_state : State.symbolic_state) term =
  let names = List.map (fun (name, _, _) -> name) symbolic_state.binders in
  if Logic.mentions (List.filter (fun name -> not (List.mem name names)) symbolic_state.bound) term
  then None
  else if not (Logic.mentions names term) then Some term
  else
    let outermost_first = List.rev symbolic_state.binders in
    Some
      (Logic.forall
         ( List.map (fun (name, sort, _) -> (name, sort)) outermost_first,
           Logic.( ==> )
             (Logic.conjunction (List.map (fun (_, _, premise) -> premise) outermost_first))
             term ))

let add_theorem (symbolic_state : State.symbolic_state) ~because theorem =
  if not (Logic.mentions symbolic_state.bound theorem) then
    Query.add_theorem symbolic_state.query ~because theorem
  else Query.add_scoped_fact symbolic_state.query ~bound:symbolic_state.bound theorem

let define (symbolic_state : State.symbolic_state) defined value =
  let definition = Logic.equal defined value in
  if Logic.mentions symbolic_state.bound definition then
    Query.add_scoped_fact symbolic_state.query ~bound:symbolic_state.bound definition
  else Query.define symbolic_state.query defined value

let assume ?under (symbolic_state : State.symbolic_state) term =
  let condition = Option.value under ~default:symbolic_state.condition in
  match term with
  | Logic.Boolean true -> ()
  | _ ->
      if
        not
          (Logic.mentions symbolic_state.bound term || Logic.mentions symbolic_state.bound condition)
      then Query.assume symbolic_state.query ~under:condition term
      else
        Query.add_scoped_fact symbolic_state.query ~bound:symbolic_state.bound
          (Logic.( ==> ) condition term)

let locate_source environment source origin =
  if is_home_source environment source then Obligation.Node origin else Whole_definition

let locate (symbolic_state : State.symbolic_state) origin =
  locate_source symbolic_state.environment symbolic_state.source origin

let remove_panic (uses : Types.capability_set) =
  Types.replace_capabilities
    (function
      | Types.Capability_unless_values _ | Types.Built_in Panic -> Some Types.no_capabilities
      | _ -> None)
    uses

let quote (source : State.source) origin : Catalog.Prover.quoted = { key = source.key; origin }

let run_once_at_top_level (symbolic_state : State.symbolic_state) stated run =
  Query.run_once symbolic_state.query stated (fun () -> run (State.enter_top_level symbolic_state))

let run_in_axiom_scope (symbolic_state : State.symbolic_state) bound read =
  let inside = State.enter_top_level ~bound symbolic_state in
  Query.run_in_scope symbolic_state.query bound (fun () -> read inside)

let suppose (symbolic_state : State.symbolic_state) label =
  let hypothesis = declare_fresh symbolic_state label Logic.Bool in
  (hypothesis, State.restrict symbolic_state hypothesis)
