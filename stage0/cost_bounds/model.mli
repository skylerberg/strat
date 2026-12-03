type owner =
  | Clause_of of { definition : Path.t; clause : int }
  | Lambda_of of { definition : Path.t; body : int }
  | Loop_of of { definition : Path.t; loop : Mir.node }

type constant = Factor of owner | Offset of owner | Cycle_factor
type monomial

val exact : monomial
val is_exact : monomial -> bool
val of_constant : constant -> monomial
val compare_monomials : monomial -> monomial -> int
val list_owners : monomial -> owner list

type atom =
  | Function_value of { parameter : int; metric : Language.Metric.t }
  | Provider_method of { capability : Path.t; method_ : string; metric : Language.Metric.t }
  | Provider_potential of Path.t
  | Bound_method of { self_type : Types.ty; method_ : Path.t; metric : Language.Metric.t }
  | Own_bound of { clause : owner; callee : Path.t; metric : Language.Metric.t }

val equal_atoms : atom -> atom -> bool
val atom_floor : atom -> int

type charge

val nothing : charge
val of_term : monomial -> Term.t -> charge
val plus : charge -> charge -> charge
val scale : Term.t -> charge -> charge
val multiply_by_monomial : monomial -> charge -> charge
val choose : condition:Term.t -> charge -> charge -> charge
val maximum : charge -> charge -> charge
val negate : charge -> charge
val multiply : charge -> charge -> charge
val map_coefficients : (Term.t -> Term.t) -> charge -> charge
val exact_value : charge -> Term.t option
val list_terms : charge -> (monomial * Term.t) list
val domination_constant : owner -> charge
