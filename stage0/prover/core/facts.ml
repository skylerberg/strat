type unsupported = {
  location : Obligation.location;
  construct : Catalog.Prover.construct;
  foreign_definition : Path.t option;
}

exception Unsupported of unsupported

let is_home_source (environment : State.environment) (source : State.source) =
  source.key = environment.home && Path.equal source.definition environment.home.path

let is_home (state : State.symbolic_state) = is_home_source state.environment state.source

let is_in_home_package (state : State.symbolic_state) =
  Path.compare_package
    (Path.locate_package state.source.definition)
    (Path.locate_package state.environment.home.path)
  = 0

let raise_unsupported location construct =
  raise (Unsupported { location; construct; foreign_definition = None })

let run_in_source (state : State.symbolic_state) read =
  try read ()
  with Unsupported ({ foreign_definition = None; _ } as unsupported) when not (is_home state) ->
    raise (Unsupported { unsupported with foreign_definition = Some state.source.definition })

let raise_bug format = Compiler_bug.raise_bug ~stage:"Prover" format

let list_method_type_arguments (trait : Types.trait_reference) ~self_type arguments =
  trait.trait_arguments @ (Types.Type self_type :: arguments)

let read_parameter_name (parameter : Mir.parameter) =
  match Mir.find_local_name parameter.local with
  | Some name -> name
  | None -> raise_bug "a parameter that no definition names"

let list_clauses (requires : Mir.requirement list) =
  List.map (fun (requirement : Mir.requirement) -> requirement.clause) requires

let declare_value_symbol (state : State.symbolic_state) name sort =
  match List.rev state.binders with
  | [] ->
      Query.declare state.query (Logic.Constant (name, sort));
      Logic.Symbol name
  | outermost_first ->
      Query.declare state.query
        (Logic.Function (name, List.map (fun (_, sort, _) -> sort) outermost_first, sort));
      Logic.Apply (name, List.map (fun (bound, _, _) -> Logic.Symbol bound) outermost_first)

let declare_fresh (state : State.symbolic_state) label sort =
  declare_value_symbol state (Query.make_ordered_fresh_name state.query label) sort

let close_over_binders (state : State.symbolic_state) term =
  let names = List.map (fun (name, _, _) -> name) state.binders in
  if Logic.mentions (List.filter (fun name -> not (List.mem name names)) state.bound) term then None
  else if not (Logic.mentions names term) then Some term
  else
    let outermost_first = List.rev state.binders in
    Some
      (Logic.forall
         ( List.map (fun (name, sort, _) -> (name, sort)) outermost_first,
           Logic.( ==> )
             (Logic.conjunction (List.map (fun (_, _, premise) -> premise) outermost_first))
             term ))

let add_theorem (state : State.symbolic_state) ~because theorem =
  if not (Logic.mentions state.bound theorem) then Query.add_theorem state.query ~because theorem
  else Query.add_scoped_fact state.query ~bound:state.bound theorem

let define (state : State.symbolic_state) defined value =
  let definition = Logic.equal defined value in
  if Logic.mentions state.bound definition then
    Query.add_scoped_fact state.query ~bound:state.bound definition
  else Query.define state.query defined value

let assume ?under (state : State.symbolic_state) term =
  let condition = Option.value under ~default:state.condition in
  match term with
  | Logic.Boolean true -> ()
  | _ ->
      if not (Logic.mentions state.bound term || Logic.mentions state.bound condition) then
        Query.assume state.query ~under:condition term
      else Query.add_scoped_fact state.query ~bound:state.bound (Logic.( ==> ) condition term)

let locate_source environment source origin =
  if is_home_source environment source then Obligation.Node origin else Whole_definition

let locate (state : State.symbolic_state) origin =
  locate_source state.environment state.source origin

let remove_panic (uses : Types.capability_set) =
  Types.replace_capabilities
    (function
      | Types.Capability_unless_values _ | Types.Built_in Panic -> Some Types.no_capabilities
      | _ -> None)
    uses

let quote (source : State.source) origin : Catalog.Prover.quoted = { key = source.key; origin }

let run_once_at_top_level (state : State.symbolic_state) stated run =
  Query.run_once state.query stated (fun () -> run (State.enter_top_level state))

let run_in_axiom_scope (state : State.symbolic_state) bound read =
  let inside = State.enter_top_level ~bound state in
  Query.run_in_scope state.query bound (fun () -> read inside)

let suppose (state : State.symbolic_state) label =
  let hypothesis = declare_fresh state label Logic.Bool in
  (hypothesis, State.restrict state hypothesis)
