# Why Z3 proves what the native solver does not

Status: resolved. The first three causes are fixed. The product of two ranges is
proven in the compiler of `e1391e367`. The query that this analysis saved from an
earlier compiler is still proven in no order of its facts.

CI with the native solver alone fails 2 proofs of the compiler and 5 integration
tests that Z3 proves. The 7 failures have 4 causes.

| Cause | Failures | Prototype |
|---|---|---|
| A property of a float is evaluated once, before substitution | 3 tests | proves all 3 |
| An unknown term counts as different from every other term | 2 tests | proves both |
| Instances wait for a complete model | associativity of the bitwise operators | proves it in 0.12 s |
| No complete procedure for real polynomials | product of two ranges | none |

## Evaluation is not stable under substitution

`floats.describe` replaces a float by its order, its sign, and whether it is NaN,
and evaluates them for a literal. A quantified fact has a variable there, so its
body contains `float.order(x)`. `Formulas.rebuild` substitutes `0.0` for `x` and
builds `float.order(0.0)`, an application of an unknown function. Z3 rewrites
each instance again.

Every rewrite of the solver must hold for the result of a substitution. The
constructor of a term should be the only place that evaluates it.

## An unknown term counts as different

`Assignment.determine_atom` reads an equation of two terms that are not numbers.
If their classes differ, it answers that the equation is false, even when the
solver has never entered one of the terms. An instance that needs the equation
to be false then counts as satisfied. The search does not draw it, the new term
does not exist, and the facts that the term would trigger are never found.

An instance is satisfied only if its truth rests on terms that the model has. A
search that stops with instances about unknown terms is not saturated.

## Instances wait for a complete model

Z3 was run on four orders of the facts of each missed query, with one feature
switched off at a time and 8 s for each run.

| Switched off | Bitwise operators | Product of ranges |
|---|---|---|
| nothing | 4 of 4, 0.07 s | 4 of 4, 0.6 s |
| eager instances | 0 of 4 | 0 of 4 |
| relevancy | 4 of 4 | 3 of 4 |
| model-based instances, restarts | 4 of 4 | 4 of 4 |
| the solver for real polynomials (`nra`) | not needed | 0 of 4 |
| Gröbner bases, tangents, order lemmas, Horner forms | not needed | 4 of 4 each |

Z3 draws an instance as soon as its trigger matches, between two decisions. It
proves the first query without one complete model. The native solver decides
until it has a complete model and then draws the instances that the model
violates. Until then it reasons about up to 71 products that no instance has yet
shown to be irrelevant. This is why adding facts exhausts its budget.

A prototype draws every match of depth 10 or less before each decision. It
proves the bitwise operators in 6 of 6 orders, instead of 0. It takes 10 times
longer on a sample of 60 other queries. It proves 79 of 87 past misses and 684 of
697 other queries, where the solver with both small fixes proves 85 and 696.
Most of the lost queries exceed the time limit of the run. Two parts of Z3
make eager instances affordable, and the prototype has neither:

- Matching is incremental. A new term or a merge visits only the triggers that
  it can complete. The native solver surveys every trigger again.
- Relevancy limits matching to terms that the current assignment uses.

Earlier experiments rejected eager instances. They drew them before the first
decision, where nothing is known about their relevance.

## Real polynomials

Only `nra` is necessary for the product of ranges. It decides whether polynomial
constraints have a real solution. The native solver approximates each product by
linear constraints. It proves the arithmetic of the query in isolation, so better
use of the approximation may suffice, and that is not shown.

## Proposed order

1. Evaluate properties in the constructor of a term, and read an equation with
   an unknown term as unmentioned. Both are defects, and each fix is small.
2. Make matching incremental: a queue of new terms and merges, with an index from
   symbols to triggers.
3. Draw instances between decisions, for terms that the assignment uses, in the
   order of their depth. Remove the assessment of instances against a model, the
   depth limits of the first round and the two bindings if they no longer earn
   their place.
4. Measure the product of ranges again before a solver for real polynomials is
   considered.
