type owner =
  | Clause_of of { definition : Path.t; clause : int }
  | Lambda_of of { definition : Path.t; body : int }
  | Loop_of of { definition : Path.t; loop : Mir.node }

type constant = Factor of owner | Offset of owner | Cycle_factor
type monomial = constant list

let rank_owner = function Clause_of _ -> 0 | Lambda_of _ -> 1 | Loop_of _ -> 2

let compare_owners first second =
  match (first, second) with
  | Clause_of first, Clause_of second ->
      let by_definition = Path.compare first.definition second.definition in
      if by_definition <> 0 then by_definition else Int.compare first.clause second.clause
  | Lambda_of first, Lambda_of second ->
      let by_definition = Path.compare first.definition second.definition in
      if by_definition <> 0 then by_definition else Int.compare first.body second.body
  | Loop_of first, Loop_of second ->
      let by_definition = Path.compare first.definition second.definition in
      if by_definition <> 0 then by_definition else Int.compare first.loop second.loop
  | _ -> Int.compare (rank_owner first) (rank_owner second)

let compare_constants first second =
  match (first, second) with
  | Factor first, Factor second | Offset first, Offset second -> compare_owners first second
  | Factor _, (Offset _ | Cycle_factor) | Offset _, Cycle_factor -> -1
  | (Offset _ | Cycle_factor), Factor _ | Cycle_factor, Offset _ -> 1
  | Cycle_factor, Cycle_factor -> 0

let exact = []
let is_exact monomial = monomial = []
let of_constant constant = [ constant ]
let times first second = List.stable_sort compare_constants (first @ second)
let compare_monomials = List.compare compare_constants

let list_owners monomial =
  List.sort_uniq compare_owners
    (List.filter_map
       (function Factor owner | Offset owner -> Some owner | Cycle_factor -> None)
       monomial)

type atom =
  | Function_value of { parameter : int; metric : Language.Metric.t }
  | Provider_method of { capability : Path.t; method_ : string; metric : Language.Metric.t }
  | Provider_potential of Path.t
  | Bound_method of { self_type : Types.ty; method_ : Path.t; metric : Language.Metric.t }
  | Own_bound of { clause : owner; callee : Path.t; metric : Language.Metric.t }

let equal_atoms first second =
  match (first, second) with
  | Function_value first, Function_value second ->
      first.parameter = second.parameter && first.metric = second.metric
  | Provider_method first, Provider_method second ->
      Path.equal first.capability second.capability
      && String.equal first.method_ second.method_
      && first.metric = second.metric
  | Bound_method first, Bound_method second ->
      Types.equal first.self_type second.self_type
      && Path.equal first.method_ second.method_
      && first.metric = second.metric
  | Provider_potential first, Provider_potential second -> Path.equal first second
  | Own_bound first, Own_bound second ->
      compare_owners first.clause second.clause = 0
      && Path.equal first.callee second.callee
      && first.metric = second.metric
  | (Function_value _ | Provider_method _ | Provider_potential _ | Bound_method _ | Own_bound _), _
    ->
      false

let atom_floor = function
  | Function_value { metric; _ }
  | Provider_method { metric; _ }
  | Bound_method { metric; _ }
  | Own_bound { metric; _ } -> (
      match (metric : Language.Metric.t) with Time -> 1 | Allocations | Allocated_bytes -> 0)
  | Provider_potential _ -> 0

type charge = (monomial * Term.t) list

let nothing = []
let of_term monomial term = [ (monomial, term) ]

let rec plus first second =
  match (first, second) with
  | [], charge | charge, [] -> charge
  | (first_monomial, first_term) :: first_rest, (second_monomial, second_term) :: second_rest ->
      let order = compare_monomials first_monomial second_monomial in
      if order < 0 then (first_monomial, first_term) :: plus first_rest second
      else if order > 0 then (second_monomial, second_term) :: plus first second_rest
      else (first_monomial, Term.add first_term second_term) :: plus first_rest second_rest

let normalize charge =
  List.fold_left
    (fun total (monomial, term) -> plus total (of_term monomial term))
    nothing
    (List.stable_sort (fun (first, _) (second, _) -> compare_monomials first second) charge)

let scale factor charge =
  List.map (fun (monomial, term) -> (monomial, Term.multiply factor term)) charge

let multiply_by_monomial factor charge =
  normalize (List.map (fun (monomial, term) -> (times factor monomial, term)) charge)

let find_coefficient charge monomial =
  match List.find_opt (fun (other, _) -> compare_monomials other monomial = 0) charge with
  | Some (_, term) -> term
  | None -> Term.zero

let choose ~condition when_true when_false =
  List.map
    (fun (monomial, _) ->
      ( monomial,
        Term.choose ~condition
          (find_coefficient when_true monomial)
          (find_coefficient when_false monomial) ))
    (plus
       (List.map (fun (monomial, _) -> (monomial, Term.zero)) when_true)
       (List.map (fun (monomial, _) -> (monomial, Term.zero)) when_false))

let maximum first second =
  List.map
    (fun (monomial, _) ->
      (monomial, Term.Max (find_coefficient first monomial, find_coefficient second monomial)))
    (plus
       (List.map (fun (monomial, _) -> (monomial, Term.zero)) first)
       (List.map (fun (monomial, _) -> (monomial, Term.zero)) second))

let negate charge =
  List.map (fun (monomial, term) -> (monomial, Term.subtract Term.zero term)) charge

let list_terms charge = charge

let domination_constant owner =
  plus
    (of_term (of_constant (Factor owner)) Term.one)
    (of_term (of_constant (Offset owner)) Term.one)

let multiply first second =
  List.fold_left
    (fun total (first_monomial, first_term) ->
      List.fold_left
        (fun total (second_monomial, second_term) ->
          plus total
            (of_term (times first_monomial second_monomial) (Term.multiply first_term second_term)))
        total second)
    nothing first

let map_coefficients transform charge =
  List.map (fun (monomial, term) -> (monomial, transform term)) charge

let exact_value charge =
  match charge with
  | [] -> Some Term.zero
  | [ (monomial, term) ] when is_exact monomial -> Some term
  | _ -> None
