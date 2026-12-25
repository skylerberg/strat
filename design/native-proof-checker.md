# A proof checker for the native solver

Status: proposed. Nothing is built.

## Purpose

The native solver answers `Proven` without evidence. The evidence so far is
that it never contradicted Z3. A checker replaces that trust: the solver
records a proof, and a small program that shares no search code confirms it.
A defect of the solver, or of the compiler that built it, then rejects a proof
instead of accepting a false program.

## The proof

A proof is a list of clauses. Each clause has a justification that the checker
verifies on its own, against the clauses before it. The last clause is empty.

| Justification | Certificate | What the checker does |
|---|---|---|
| Resolution | the clauses used | unit propagation derives the clause |
| Instance | the quantifier and the values | substitutes the values and compares |
| Witness | the quantifier and the fresh symbols | checks that the symbols are fresh |
| Congruence | the equations used | closes the equations and compares classes |
| Linear | a weight for each bound | adds the weighted bounds and compares with zero |
| Cut | the split, and a linear certificate for each side | checks both sides |
| Product | the pairs of constraints multiplied, and weights | multiplies, adds and compares |
| Law | the scheme and the term | states the scheme again and compares |

The solver has most of this. `Knowledge.accept` receives every inference with
its premises and its rule. The simplex computes the weights as a list of
`Multiple`, and `list_reasons` discards them. The clauses learned from a
conflict need no certificate beyond their place in the list.

## What stays trusted

- The checker: about 700 lines, estimated from the table.
- The schemes of the laws: division, datatypes, bit vectors and floats. They
  are about 1,600 lines of the solver today. The checker can state them again,
  which catches a wrong use of a law and not a wrong law.
- The translation of a query, about 400 lines with elimination.

The search, the simplex, matching, cuts, branching and the models leave the
trusted base. They are about 7,000 lines.

## Order of work

1. **Audit.** A tool replays a query and asks Z3 whether each inference
   follows from its premises. It needs no change to the solver and about 150
   lines. It finds unsound rules now, and it shows which laws are wrong, which
   the checker cannot.
2. **Resolution, instances, witnesses and linear certificates.** Together they
   cover the queries without products, bit vectors and floats.
3. **Congruence and cuts.**
4. **Products and laws.**

After each step the checker reports the share of the proofs that it confirms
in full. A proof that it cannot confirm goes to Z3, so each step is useful
before the next one.

## Open questions

- Whether every build checks its proofs, or only continuous integration. The
  cost is unknown until step 2.
- Whether the checker itself is proved in Strat. It is small enough to try,
  and its correctness is a statement about formulas, not about a search.
