type source = { key : Names.key; definition : Path.t }

type clauses = {
  callee : source;
  parameters : Mir.parameter list;
  conditional_uses : Mir.conditional_use list;
  requires : Mir.requirement list;
  ensures : Mir.formula list;
  decreases : Mir.formula list;
  costs : Mir.cost list;
  callbacks : (int * Mir.callback) list;
  inherited : bool;
  bindings : Types.substitution;
}

type contract = {
  callee_clauses : clauses;
  trait_clauses : clauses option;
  restated_clauses : clauses list;
  is_logic_function : bool;
  result_kind : [ `Returns | `Lends ];
}

type ruled_out = { capability : Types.capability; condition : Catalog.Prover.quoted list }
type kept = Every_capability | Capabilities of Types.capability list
type obligation_policy = { keeps : kept; ruled_out : ruled_out option }

type environment = {
  lookups : Lookups.t;
  current : Path.t;
  node : Path.t;
  home : Names.key;
  condition : Types.condition;
  bounds : Interface.Impls.bounds;
  disjoint : (Mir.node list * Mir.node list) list;
  inherits_precondition : bool;
  ranking : bool;
  terminates : bool;
  measures : Mir.formula list;
  termination : Size_change.verdict Lazy.t;
  blocked_holders : string list;
  proven_laws : (Types.trait_reference * Types.ty) option;
  inductive_heads : Path.t list;
  policy : obligation_policy;
  memos : Private_state.t;
  read_formula : frame -> Mir.formula -> arguments:Logic.term list -> frame * Logic.term;
  run_body : frame -> lambdas:Mir.body array -> Mir.body -> body_exits;
}

and known_function =
  | Named of {
      path : Path.t;
      contract : contract;
      substitution_of : clauses -> Types.substitution;
      type_arguments : Types.argument list;
      group_member : Path.t option;
      may_abort : bool;
    }
  | Own of { name : string; callback : Mir.callback; inherited : frame option }

and frame = {
  environment : environment;
  query : Query.t;
  source : source;
  locals : Logic.term Locals.t;
  types : Types.ty Locals.t;
  old_locals : Logic.term Locals.t;
  result : Logic.term option;
  condition : Logic.term;
  makes_obligations : bool;
  is_ghost : bool;
  bound : Logic.symbol list;
  binders : (Logic.symbol * Logic.sort * Logic.term) list;
  substitution : Types.substitution;
  visited : Logic.term option;
  final_result : Logic.term option;
  spent : (Costs.counter * Logic.term) list;
  conditional_counters : Costs.counter list;
  aliases : (Logic.term * Mir.place) list Locals.t;
  lends : (Logic.term * (frame -> Logic.term -> frame)) list Locals.t;
  callbacks : (Logic.term * (Types.function_type * known_function)) list;
  available : Types.capability_set;
  provided : Mir.provided list list;
  validating : Types.ty list;
  instantiating : (Path.t * int) list;
  callees_whose_requires_are_read : Path.t list;
  obligation_condition : Types.condition;
  is_reading_callback : bool;
  terminates : bool;
  lent_part_type : Types.ty option;
  definition_entry : definition_entry option;
}

and definition_entry = {
  entry_measures : Logic.term list;
  entry_ranks : ranked_value list;
  induction_bound : Logic.term option;
}

and ranked_value = { position : int; type_ : Types.ty; value : Logic.term }
and function_exit = { frame : frame; returned : Logic.term option; return_origin : Source.origin }
and lent_part = { lent_frame : frame; lent_origin : Source.origin }
and body_exits = { returns : function_exit list; lends : lent_part list }

type changed_part = {
  root : Locals.local;
  root_description : Catalog.Prover.value;
  declared_root_type : Types.ty;
  fields : string list;
}

type passed_place = {
  read : frame -> Logic.term;
  write : frame -> Logic.term -> frame * (frame -> unit);
}

type passed = {
  position : int;
  mode : Language.Mode.t;
  origin : Source.origin option;
  passed_place : passed_place option;
  type_ : Types.ty;
  declared_type : Types.ty;
  term : Logic.term;
}

type lambda_code = { code : Mir.body; lambdas : Mir.body array }

type call_argument =
  | Value_argument of passed
  | Lambda_argument of {
      position : int;
      mode : Language.Mode.t;
      site : Invocation.site;
      lambda : lambda_code;
    }

let remove_temporary_locals locals =
  Locals.filter
    (fun key _ -> match key with Locals.Core_local _ -> true | Mir_local _ -> false)
    locals

let make_empty_frame ?(substitution = Types.no_substitution) ?(is_ghost = false)
    ?(available = Types.no_capabilities) environment query source =
  {
    environment;
    query;
    source;
    locals = Locals.empty;
    types = Locals.empty;
    old_locals = Locals.empty;
    result = None;
    condition = Logic.Boolean true;
    makes_obligations = true;
    is_ghost;
    bound = [];
    binders = [];
    substitution;
    aliases = Locals.empty;
    lends = Locals.empty;
    callbacks = [];
    spent = [];
    conditional_counters = [];
    available;
    provided = [];
    validating = [];
    instantiating = [];
    callees_whose_requires_are_read = [];
    obligation_condition = [];
    is_reading_callback = false;
    terminates = environment.terminates;
    lent_part_type = None;
    definition_entry = None;
    visited = None;
    final_result = None;
  }

let enter_top_level ?(bound = []) (frame : frame) =
  {
    frame with
    condition = Logic.Boolean true;
    bound;
    binders = [];
    makes_obligations = false;
    aliases = Locals.empty;
    lends = Locals.empty;
    spent = [];
    conditional_counters = [];
    available = Types.no_capabilities;
    provided = [];
    obligation_condition = [];
    is_reading_callback = false;
  }

let make_clause_frame ?(locals = Locals.empty) ?(types = Locals.empty) ?old_locals ?(result = None)
    ?(substitution = Types.no_substitution) ?(callbacks = []) (frame : frame) source =
  {
    (make_empty_frame frame.environment frame.query source) with
    locals;
    types;
    old_locals = Option.value old_locals ~default:locals;
    result;
    condition = frame.condition;
    makes_obligations = false;
    is_ghost = frame.is_ghost;
    bound = frame.bound;
    binders = frame.binders;
    substitution;
    callbacks;
    validating = frame.validating;
    instantiating = frame.instantiating;
    callees_whose_requires_are_read = frame.callees_whose_requires_are_read;
    terminates = frame.terminates;
    definition_entry = frame.definition_entry;
  }

let in_caller_context ~(from : frame) (frame : frame) =
  {
    frame with
    query = from.query;
    condition = from.condition;
    bound = from.bound;
    binders = from.binders;
    validating = from.validating;
    instantiating = from.instantiating;
    callees_whose_requires_are_read = from.callees_whose_requires_are_read;
  }

let enter_body ?(remove_temporaries = false) ?is_ghost ?available ?terminates (frame : frame) =
  {
    frame with
    locals = (if remove_temporaries then remove_temporary_locals frame.locals else frame.locals);
    aliases = Locals.empty;
    lends = Locals.empty;
    is_ghost = Option.value is_ghost ~default:frame.is_ghost;
    available = Option.value available ~default:frame.available;
    terminates = Option.value terminates ~default:frame.terminates;
  }

let restrict (frame : frame) condition =
  { frame with condition = Logic.( &&& ) frame.condition condition }

let restrict_unless_proven (frame : frame) precondition =
  if frame.makes_obligations then frame else restrict frame precondition

let collapse_unchanged_condition ~(outer : frame) ~(entered : frame) (after : frame) =
  if after.condition == entered.condition then { after with condition = outer.condition } else after

let without_obligations (frame : frame) = { frame with makes_obligations = false }

let run_without_obligations (frame : frame) run =
  Option.map
    (fun (after : frame) -> { after with makes_obligations = frame.makes_obligations })
    (run (without_obligations frame))

let with_bound (frame : frame) bound = { frame with bound = bound @ frame.bound }

let under_binder (frame : frame) symbol sort premise =
  let bound = if List.mem symbol frame.bound then frame.bound else symbol :: frame.bound in
  restrict { frame with bound; binders = (symbol, sort, premise) :: frame.binders } premise

let filter_binders (frame : frame) keep = { frame with binders = List.filter keep frame.binders }

let outside_binders ?(clear_binders = false) (frame : frame) =
  if clear_binders then { frame with binders = []; condition = Logic.Boolean true }
  else
    let binder_names = List.map (fun (name, _, _) -> name) frame.binders in
    let outer_conditions =
      List.filter
        (fun conjunct -> not (Logic.mentions binder_names conjunct))
        (Logic.list_conjuncts frame.condition)
    in
    { frame with condition = Logic.conjunction outer_conditions }

let bind (frame : frame) local ty term =
  {
    frame with
    locals = Locals.add local term frame.locals;
    types = Locals.add local ty frame.types;
  }

let update_local (frame : frame) local term =
  { frame with locals = Locals.add local term frame.locals }

let snapshot_entry (frame : frame) = { frame with old_locals = frame.locals }
let at_entry (frame : frame) = { frame with locals = frame.old_locals }
let with_result (frame : frame) result = { frame with result }
let with_final_result (frame : frame) final = { frame with final_result = Some final }
let with_visited (frame : frame) visited = { frame with visited }

let leave_loop_scope ~(outer : frame) exits join =
  Option.map
    (fun (joined : frame) ->
      { joined with locals = Locals.filter (fun id _ -> Locals.mem id outer.locals) joined.locals })
    (join
       (List.map (fun (exit_frame : frame) -> { exit_frame with visited = outer.visited }) exits))

let bind_alias (frame : frame) key ty place =
  {
    frame with
    aliases = Locals.add key [ (Logic.Boolean true, place) ] frame.aliases;
    types = Locals.add key ty frame.types;
  }

let bind_lend (frame : frame) key end_lend =
  { frame with lends = Locals.add key [ (Logic.Boolean true, end_lend) ] frame.lends }

let drop_locals (frame : frame) keys =
  let remove map = List.fold_left (fun map key -> Locals.remove key map) map keys in
  {
    frame with
    locals = remove frame.locals;
    aliases = remove frame.aliases;
    lends = remove frame.lends;
  }

let bind_callback (frame : frame) term function_type known =
  { frame with callbacks = (term, (function_type, known)) :: frame.callbacks }

let set_costs ?conditional_counters (frame : frame) spent =
  {
    frame with
    spent;
    conditional_counters = Option.value conditional_counters ~default:frame.conditional_counters;
  }

let stop_counting (frame : frame) = { frame with spent = []; conditional_counters = [] }

let copy_costs ~(from : frame) (frame : frame) =
  { frame with spent = from.spent; conditional_counters = from.conditional_counters }

let run_providing (frame : frame) provided run =
  let pop (inside : frame) = { inside with provided = frame.provided } in
  run ~pop { frame with provided = provided :: frame.provided }

let run_as_specification ?is_ghost ?holds_when (frame : frame) read =
  let after, value =
    read
      {
        frame with
        is_ghost = Option.value is_ghost ~default:frame.is_ghost;
        spent = [];
        conditional_counters = [];
        available = Types.no_capabilities;
        provided = [];
        obligation_condition = Option.value holds_when ~default:frame.obligation_condition;
      }
  in
  ( {
      after with
      is_ghost = frame.is_ghost;
      spent = frame.spent;
      conditional_counters = frame.conditional_counters;
      available = frame.available;
      provided = frame.provided;
      obligation_condition = frame.obligation_condition;
      is_reading_callback = frame.is_reading_callback;
    },
    value )

let reading_callback (frame : frame) read = read { frame with is_reading_callback = true }

let run_reading_callback (frame : frame) read =
  let after, value = reading_callback frame read in
  ({ after with is_reading_callback = frame.is_reading_callback }, value)

let guard_validating (frame : frame) ty = { frame with validating = ty :: frame.validating }

let guard_instantiation (frame : frame) path size =
  { frame with instantiating = (path, size) :: frame.instantiating }

let guard_requires (frame : frame) path =
  { frame with callees_whose_requires_are_read = path :: frame.callees_whose_requires_are_read }

let with_definition_entry (frame : frame) entry = { frame with definition_entry = Some entry }
let with_lent_part_type (frame : frame) ty = { frame with lent_part_type = Some ty }

let join_frame (first : frame) ~condition ~locals ~types ~aliases ~lends ~spent ~result
    ~final_result =
  { first with condition; locals; types; aliases; lends; spent; result; final_result }
