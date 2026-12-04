type simplified = Discharged | Remaining of Logic.query

val simplify_for_proof : Logic.query -> simplified
