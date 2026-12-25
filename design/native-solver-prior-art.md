# The native solver and prior art

This survey compares `strat/prover/solver/native` with Z3, cvc5 and
SMTInterpol. It read their sources of 23 and 24 December 2026, and of
10 October 2026 for SMTInterpol. Z3 is under the MIT licence and cvc5 under a
BSD licence. SMTInterpol is under the LGPL, so its code is a source of ideas
only.

Each difference below names its evidence. *Measured* means that a trace of
the native solver on a stored query shows the effect. *Read* means that only
the sources were compared.

## What agrees

| Concept | Native | Prior art |
|---|---|---|
| A theory reports inferences and one component accepts them | `Knowledge.accept` | cvc5 `TheoryInferenceManager` |
| An inference names its rule | `calculus.Rule` | cvc5 `InferenceId` |
| Costlier reasoning waits for the cheaper to be silent | `Theory` lists, `Schedule` | cvc5 `Strategy`, Z3 `nla_core::check` |
| A linear fact is scaled by a factor of a product | `Multiplication.divide_products` | cvc5 `MonomialBoundsCheck` |
| An instance costs more the further it is from the query | `Universe.depths` | Z3 `qi_queue` with cost `weight + generation` |
| A trigger of several patterns waits | `Reach` | Z3 `m_lazy_mam` |
| An equality between theories is guessed from the model | `equality.arrange` | Z3 `assume_eqs`, cvc5 care graph |

cvc5 also restricts what may be scaled, to constraints in which the scaled
term has maximal degree. The native solver excludes facts already derived for
the same factor. Both conditions prevent a rule from consuming its own result.

The native solver separates theories from the search more strictly. A theory
of Z3 holds a mutable reference to the whole context.

## Where the native solver falls short

### 1. A theory cannot propagate a literal

In SMTInterpol a theory offers `getPropagatedLiteral` and explains it later
with `getUnitClause`. Z3 propagates the bounds that a touched row implies, and
it relates every two bounds of one term. In the native solver only congruence
propagates. Arithmetic either finds a conflict or stays silent, so the search
decides atoms that the bounds already settle.

*Measured.* Between 0.1% and 10% of the decisions choose an atom that a bound
of the same term already settles. The share that a row settles is not yet
measured.

A theory needs a second kind of result: a literal that follows, explained only
when conflict analysis asks for it. Today each deduction is a clause that stays.

### 2. A conflict discards work that is unrelated to it

Backjumping undoes every level above the asserting level.

*Measured.* On one query 91 conflicts undo 19,550 levels, about 215 for each
conflict, and the search then decides most of them again in the same way.

Z3's SAT solver has chronological backtracking, which undoes only the
conflicting level when the jump is long.

### 3. Most decisions choose a bound

*Measured.* On the same query 84% of 23,243 decisions choose a bound. Z3
decides only atoms that are relevant, meaning that the truth of the query
depends on them under the current assignment. `choose_decision` approximates
this through unsatisfied clauses, but every bound of every definition is in one.

### 4. Matching starts again in each situation

Z3's matching abstract machine matches the terms and the merges that are new.
`Instantiation.survey` matches every term again after a merge.

*Measured.* Evaluating and matching proposals takes three quarters of the
budget of three of the queries that still fail.

### 5. Values coincide by accident

Z3 moves the free values of shared terms apart before it compares them, in
`random_update`, so an equality is guessed only where the constraints suggest
it. `equality.arrange` guesses every coincidence, and an unconstrained term
has the value zero. *Read.*

### 6. The model of a product is never repaired

Z3 first tries to move a variable so that the product holds, in
`nla_patcher`, and states a lemma only when that fails. The native solver
always states a lemma. *Read.*

## What not to adopt

- Z3 orders its nonlinear lemmas by random weights and by the parity of call
  counters. `Schedule` measures cost instead.
- Z3 switches strategies on constants such as a limit of eight monomials.
- A complete procedure for real polynomials, such as cylindrical coverings,
  is large and does not decide integers.

## What the experiments showed

Each change below ran on the stored queries of the standard library: those
that Z3 proves and the native solver does not, and 2,930 that both prove.

| Change | Result | Decision |
|---|---|---|
| A bound settles every atom of the same term | One more query proven, none lost | Kept |
| A row settles the atoms of its basic term | 24 queries lost to the cost of scanning. Without a charge for the scan it proves nothing new. | Rejected |
| Chronological backtracking beyond 1, 20 and 100 levels | One or two queries gained, and one to six lost | Rejected |

The differences in points 1 and 2 are therefore real, but they do not explain
the queries that fail.

## Instances during the search

These measurements use the hard set in four orders of its assertions. The mean
number of failures is 7.25 without a change.

Z3 proves `h-3954`, `h-4168` and `h-1038` without a final check: a conflict
arises before any assignment is complete. The native solver completes an
assignment before it draws the instances of open formulas.

| Query | Z3 instances | Native instances when its budget ends |
|---|---|---|
| `h-3954` | 1,118 | 229 |
| `h-4168` | 596 | 207 |
| `h-4593` | 1,665 | 138 |
| `h-8345` | 3,530 | 195 |

The step limits of the two solvers allow a similar number of instructions, by
estimate. Z3 needs about a tenth of its limit on these queries.

| Experiment | Mean failures | Verdict |
|---|---|---|
| Instances of depth 1 with triggers of several terms, before the first decision | 8.5 | Rejected |
| Instances of depth 2 before the first decision | 20.75 | Rejected. Seven stubborn queries improve, and other queries drown. |
| Half of the budget without early instances, then half with them | 7.5 | Rejected. Twice the budget gives 4.0. |
| A learned unit clause keeps the decisions | 10.25 | Rejected. A return to level 0 acts as a restart. |
| One price in time for every unit of effort | 8.25 | Rejected |
| Decide only the clauses that the model violates | 14.0 | Not adopted. `h-1038` and `h-4593` improve, and queries with products lose facts that nothing decided. |
| The same, but decide every clause before an examination of products | 11.75 | Not adopted. The cause of the remaining losses is unknown. |

An early instance helps only if its cost is small when it is irrelevant.

Those results rested on depths that were too small, for four reasons, which
are corrected:

- A witness started again at the distance of its nearest constant.
- A match was as deep as its nearest term. It is as deep as its farthest.
- A literal that the goal mentions brought every term with it near the goal.
- A shared path condition linked every fact to the goal.

With correct depths, instances of depth 2 before the first decision fail 7.25
queries instead of 20.75, with 14% less work than without them. They are adopted.

## Order of work

Values that differ, incremental matching and the repair of products are done.

1. Make the case split of a table lookup cheap. `h-3954` needs 36 cases and no
   instance.
2. Decide only the clauses that the model violates.

## Tests of prior art

The regressions of Z3 and cvc5 state the expected answer of each query. A
converter keeps those that use only integers, propositions, uninterpreted
functions and quantifiers, which leaves 659 queries. They stay outside the
repository, and a failure becomes a focused unit test.

| Expected answer | Queries | Native | Z3 |
|---|---|---|---|
| Satisfiable | 227 | proves none of them, refutes the claim of 138 | proves none of them |
| Unsatisfiable | 432 | proved 268 at first, and 275 now | proves 385 |

The 121 queries that Z3 proved and the native solver at first did not fall into these
groups.

| Group | Queries | Relevance to Strat |
|---|---|---|
| Quantifiers without a term to match | 87 | Low. The compiler infers triggers, and such a fact seldom holds in a program. |
| Ground functions, mostly large puzzles | 15 | Mixed. Three small ones show a defect: a proposition that is an argument was never decided, which is fixed. |
| Ground nonlinear arithmetic | 11 | High. The divisibility of `x * m * y` by `m` is now a law. |
| Ground linear arithmetic, with and without functions | 8 | Mixed. Most are puzzles that need a fast search. |

## Products and decisions

- The witness of the products becomes the model, and the search decides only
  the clauses that the witness violates. Where the products stay unsettled,
  the search completes the assignment before it states a split of its own.
  Several of the hardest queries became 3 to 10 times cheaper. A few queries
  about powers and logarithms became more expensive.
- Multiplying by every stated relation between two unknowns was rejected. It
  proved no further query and doubled the cost of others. `h-5282`, the
  recurrence of merge sort, does not need it: its core has 12 instances and 9
  products and takes 25,000 steps. The whole query has 92 instances and 15
  products and does not finish.

## Matching

- A term under a quantifier that mentions no bound variable is a term of the
  world. Without it, a nested quantifier hides the trigger of a stated fact.
- Congruent applications offer one candidate, whichever of them is known. The
  owner of the shared signature may be known to the congruence alone, and
  matching lost both applications then.
- The distance of a product from the goal does not separate the products that
  a proof needs: nearly all of them are at distance 0.

## Conflicts

- The query set decides what an experiment shows. The misses of the parser
  and of the ownership kernel are case analyses with deep conflicts, and the
  hard set of the standard library has shallow ones. Chronological
  backtracking was rejected three times on the hard set alone.
- In `e-11` of the parser, 38 conflicts undid 4,667 decisions. A belief now
  records the level of its premises, and a conflict undoes one level. Of 49
  parser misses 32 are proven, against 3 before, and the hard set takes 10%
  less effort for the same number of proofs.
- The newest learned clause that the model violates is decided first. It
  proved 7 of the 16 misses of the ownership kernel that were left.
- Near instances are still drawn at level 0 only. Drawing them at every level
  loses nearly every parser proof, and never drawing them loses a few.

## Records and argument positions

- A selection from a construction simplifies to its argument, so a trigger
  that selects a field did not match a record that the query writes out. The
  world now holds the selections of each construction. The misses of the
  compiler fell from 21 to 18.
- Instantiating each fact at every combination of the known arguments of its
  trigger, before the search gives up, proves one more query. It made a check
  of the compiler run for more than 15 minutes instead of about two, and it is
  removed.

## Giving up, and replays

- A search that has only satisfied instances left stops. Drawing them proved
  no query, and it ran 783 comparisons of the prover to the end of their
  budget: 1,444 seconds, against 54 for Z3.
- A replay of a printed query is not the query of the compiler. The printed
  form has no kinds of symbols, so a validity predicate becomes a function
  that may trigger. `ownership_kernel-o-00` is proven in a replay for that
  reason alone. In the compiler it saturates: two records equal a third one
  element by element, both facts match only an element of the third, and the
  query mentions none at the index that matters.

## Prices

A price converts work into effort, and effort is what a budget limits. The
prices follow a measurement of about 300 queries of the library, the parser
and the ownership kernel: the share of the charges of each kind of work,
against its share of the time.

| Work | Charged before | Time |
|---|---|---|
| Acting on an assigned literal | 49% | 26% |
| Checking the candidates of a trigger | 14% | 3% |
| Computing the matches of a trigger | 3% | 13% |
| Adding instances | 9% | 10% |
| Judging instances | 6% | 5% |
| Pivots | 6% | 4% |

The first three changed. The same work costs about 14% less in all. An
earlier price of the scan for a clause was five times its time.

## The two rules of products

`multiplication.strat` scales a stated bound by a factor in the simplex of
the search. `arithmetic.strat` derives products in a relaxation of its own.
They overlap, and four ways to drop the first were measured on 283 library
queries with products, of which 279 are proven.

| Variant | Proven |
|---|---|
| Both, as they are | 279 |
| Without the scaled bounds | 275 |
| Without them, stating the products of each refutation | 277 |
| Without them, stating every violated product | 275 |
| With them, stating the products of each refutation | 279 |

The third variant takes 20% more effort. The scaled bounds stay: they do the
common case on the values that the search already has.

## An invalid free, seen twice

A check of `strat/driver` with a build of `4d6960b5b` by release v0.0.94
aborted once: libmalloc reported the free of a pointer that it had not
allocated. A rebuild has the same functions at the same offsets, so the
frames name the value. `native.solve` drops its `Search`, which drops the
`Assignment`, its `Congruence`, and the table of vertices. The bad pointer is
the buffer of the `premises` of a `Justification.Implied` in the proof link of
a vertex. `Congruence.reroot` and `Congruence.merge` move that list by
`own link.justification` and `own equality.justification`.

It occurred again in a check of `strat/driver` with a build of `fbf2467c7`,
under the same drop of the table of vertices. The table had a different
representation by then. The bad pointer was the buffer of a vertex's
`members`, not of the `premises` of its proof link.

Two fields and two representations of the table make a wrong move of one list
unlikely. Corrupted memory of a vertex, or a vertex that is dropped twice,
fits both reports. The instructions of `Congruence.reroot` in the second build
match its source. The cause is unknown.

Most checks do not reproduce it: 331 replays with guard edges and scribbled
memory did not, nor did a full comparison of the library and the compiler with
a build of `efa4b7738`. A check of `strat/driver` with that build under an
allocator that guards both ends of each block, and that holds freed blocks to
detect a second free or a late write, reported nothing. The defect therefore
depends on the schedule of the tasks, and not on the queries alone.

Release v0.0.94 lacks `7968e60f2`, which fixes drops that free a value that a
sibling task still reads, and drops of an overwritten value before its last
read. Releases from v0.0.96 have the fix. Whether it is the cause is not
proven. The branch now merges `main`, so v0.0.99 builds it.

## After the merge of main

The compiler has 23,225 provable queries after the merge, and the library
12,244. A build by v0.0.99 missed 67 and 9 of them. These changes were measured
on the 76 misses and on 697 other saved queries.

| Change | Proven of 76 |
|---|---|
| Widths of bit constants, and triggers of an inner universal | 17 |
| Products of pairs of linear facts | 21 |
| High bits cleared by the range of a number | 24 |
| No remainders of factors for a divisor that is not a literal | 27 |
| No guessed equality for an operand of a linear operation | 37 |
| A limit on each fruitless examination of products, not only on their sum | 38 |

- A product with a literal, and a division by one, are linear. The simplex
  decides them, so an equality of two operands says nothing new. The guesses
  used most of the effort of queries that truncate to several widths.
- An examination of products could borrow as much as the search had spent,
  so one fruitless examination could use half of the budget.
- The other saved queries stay at 676 proven, but not the same 676: queries
  close to the limit change with every change of the order.

## Instances before the search

Half of the 44 misses that are left have no products. They spend 85% to 99% of
their effort on instances. At level 0 the search drew every instance at depth
1 and 2, whatever the model says: 9,086 instances for one query about a large
recursive type.

| Rule for depth 2 at level 0 | 44 misses | 697 others |
|---|---|---|
| Always | 2 | 676 |
| Never | 9 | 673 |
| While the effort so far is below a tenth of the budget | 3 | 679 |
| While the effort with the whole round is below a tenth | 3 | 679 |
| The same, with a twentieth | 3 | 676 |

The fourth rule stays, because a round can hold thousands of instances. The
second proves more of the misses and loses proofs that the search has now, so
the choice of instances is still open. Drawing the instances that the model
leaves open in small batches changed nothing.

## Irrelevant facts

Twelve of twenty misses without products were cut down to the facts that a
proof needs. The solver proves each of the twelve in at most 0.2 seconds, so
it has the rules, and the irrelevant facts cost it the budget.

- Selecting the facts that share rare symbols with the goal, in growing rings,
  proves 4 of the 20. A ring without a proof mostly saturates at once. It is
  not built.
- Each match of a trigger was charged for a substitution, although most
  matches repeat a stored one. One query used its whole budget in 93
  milliseconds, 68% of it for this. A match now costs 1, and a new
  substitution pays for itself. It proves 4 more of the 44 misses and 1 more
  of the others, and it loses none.

## The budget

A budget of 1,000,000 was set with builds of release v0.0.94. A build by
v0.0.99 runs the same effort in about half of the time or less, so the search
stopped after 0.2 to 1 second on the hard queries that were timed. A full
budget is now 2,000,000 and a reduced one 200,000. This is more time and not a
better search.

| Full comparison | Misses, library | Misses, compiler | Time, library | Time, compiler |
|---|---|---|---|---|
| 1,000,000 | 4 | 35 | 45 s | 279 s |
| 2,000,000 | 3 | 24 | 39 s | 363 s |
| Z3 in the second run | | | 273 s | 773 s |

Within one budget, no split between two strategies proves more than one
strategy alone: drawing instances at depth 2 before the search, or never doing
so. Matching is about 13% of the time of slow queries, so matching only what is
new could save at most that.

## Limits of a type

A bound of a product by its greatest corner was proven in 20 milliseconds, and
not at all when each number also had a range of 64 bits. The search took a
bound of 2^63 as a multiplier as readily as a sign. It combined and multiplied
such facts until the coefficients had 250 to 750 bits, and a pivot of 50 rows
cost 40 to 90 times as much as one of small numbers.

The order is now: products by signs, a split on a factor whose sign is open,
the bounds of factors times the known signs, and then larger limits by size.

- Multiplying all factor bounds in pairs, and not only those of a product
  whose value is wrong, lost a family of four queries.
- An equation without a unit coefficient was set aside and not simplified by
  the definitions found after it. `a * b = 2^64 * b` stayed although `a = 2^64`
  was known, and the search split on the sign of `a` without end.

## Which ways to examine a product are needed

Each way is one entry of a list, so each was removed alone and tried on 820
saved queries, of which 742 are proven with all of them.

| Removed | Lost | Gained | Unit tests that fail |
|---|---|---|---|
| Products by the limits of a factor | 0 | 4 | 0 |
| Squares | 0 | 0 | 1 |
| New products | 0 | 0 | 2 |
| Cuts by signs | 4 | 5 | |
| Factor bounds by signs | 6 | 4 | |
| Pairs with a mentioned product | 10 | 5 | |

The products by limits are removed. Squares and new products stay: the saved
queries do not contain what they prove, and the unit tests do.

## Instances about a witness

For ten misses without products the number of instances was compared.

| Facts | Instances, Z3 | Instances, native |
|---|---|---|
| 545 | 80 | 8,580 |
| 752 | 276 | 7,779 |
| 1,042 | 523 | 5,517 |

A proof of the first needs 10 instances. Six of them are about two witnesses,
the elements at which a universal is assumed to fail. The search drew them
among 2,769 others that mention an unknown atom, and the last one never.

- The instances that the model refutes come first, then those that match a
  term with a witness, then the others. An instance about a witness may be two
  steps deeper than the others. This proves 5 more of 25 misses, and 685
  instead of 683 of the other saved queries.
- Matching only terms of atoms that hold changed nothing. After thousands of
  decisions nearly every term occurs in one.

## Which literal of a clause to decide

A query about a program with 200 branches took 2,557 conflicts, against 270 of
Z3, and the median learned clause had 232 literals. Each branch states
`flag or value = previous`. The search decided the equations, so a conflict
rested on a chain of 200 guesses and never on a flag.

| Rule | 25 misses | 697 others | Effort |
|---|---|---|---|
| The first literal, without other evidence | 7 | 685 | 69.7M |
| A negative literal before a positive one | 10 | 686 | 64.1M |
| Also, first deny each literal that is false in the model | 10 | 680 | 75.3M |
| The same, for propositions alone | 11 | 687 | 62.5M |

The last rule stays. The value of an arithmetic atom in the model changes with
each pivot, so a decision that repeats it says little.

## Zero factors, and the cost of an examination

- A factor known to be at most 0 had a settled sign, and the search never
  asked whether it is 0. A query of 12 facts guessed bounds of a sum down to
  -136 instead. The question comes after the products by signs.
- An examination of products read every arithmetic fact of the assignment. It
  now reads those that share an unknown with a product, directly or through
  other facts.
- A definition was expanded through each later one, again for every fact. The
  definitions are now kept in reduced form, so one pass expands a fact. Two
  queries that exhaust the budget take 2.4 and 1.4 seconds instead of 8 and 3.

## A case analysis over a large record

A miss with 752 facts is a case analysis over about 11 cases. A chain of four
instances about a witness refutes each case. The search refutes a few of them
before its budget ends, because a refuted case undoes nearly the whole
assignment.

- Each new case took about 2,700 decisions. Of these, 97% set the atom of a
  connective, such as `a or b`, to false. The model has no value for such an
  atom, so each clause with one looks violated.
- With the value of a connective computed from its parts, later cases take 19
  to 321 decisions. The query still fails: each case asserts about 58,000
  implied literals again, which is half of the effort.

None of these changes is kept. The baseline proves 4 of the 19 saved misses and
688 of the other saved queries.

| Change | 19 misses | 697 others |
|---|---|---|
| Decide the literals that demand a witness last | 3 | 688 |
| Draw the instances about a witness before any decision | 4 | 684 |
| Scan the clauses from the newest to the oldest | 3 | 683 |
| A connective has its latest value in the model | 4 | 686 |
| A connective has the value of its parts in the model | 2 | 686 |

The next step for these queries is a smaller assignment: 1,400 instances lead
to 62,000 assigned atoms.

## The definition of a compound formula

An atom of a connective was defined as soon as it was made, and so were all
atoms below it. Each part became a term of the world, with its laws and its
matches, in cases that never apply. A definition is now stated when its
literal is assumed.

| | At creation | When assumed |
|---|---|---|
| Atoms, for the miss with 752 facts | 62,000 | 11,000 |
| Time | 5 s, not proven | 0.6 s, proven |
| 19 saved misses | 4 | 8 |
| 697 others | 688 | 688 |

This is the relevancy that a filter on the terms of an assignment did not
give: the terms of a case that does not apply are never made.

A full comparison with the late definitions alone missed 22 queries, and 17
before them. Two changes belong with them:

- The value of a connective in the model comes from its parts. Without a
  definition its atom had no value, and the search decided it. This was
  rejected while every definition was early. With both, 15 queries are missed.
- A fact can match a term of a case that does not apply. When nothing else is
  left, the search states each definition that is missing. Offering this
  earlier, by its cost, proves 682 of the 697 others instead of 690.

## Multiples that are close

Two multiples of `b` that are less than `b` apart are the same multiple. When
the model gives two products of `b` such values, the search asks whether their
cofactors are equal, or opposite. The earlier rule read the question from one
fact that holds both products. It missed `a mod b = a mod -b` when the
definitions had solved for the remainders, and each product was in a fact of
its own. The earlier rule stays, because a test about parity needs it.

## Prices of matching, again

The fit of the prices against time gave the count of candidates and repeated
matches almost no time. They were 5% and 2% of the charges then and were left.
With late definitions the search draws instances in many small rounds, and the
two reached 58% of the effort of one miss. Their prices now follow the fit. It
proves 6 instead of 5 of 15 misses and 692 instead of 691 of the others, with
14% less effort.

## When to scale a bound

Each of six parts of the search was removed alone. Without the scaled bounds of
`multiplication.strat` the search proves 5 of 11 misses, and it loses 14 other
queries and gains 15. The rule ran before every examination of a model.

- It is now the last but one of the options that the schedule ranks by cost.
  All 5 are proven, and 691 instead of 692 of the 697 others.
- For a product `d * q` the search now asks for the quotient that the value of
  the product gives. It guessed the divisor before: at most 2, 3, 4, and on.
- With that question, the cofactors of one stated fact are needed no more, and
  the code that lists them is removed.
- The scaled bounds are needed by one test alone, about the parity of a
  square. A check that `4 * a - 2 * b = 1` has no solution does not replace
  them, because the search does not see that a remainder is fixed when that
  follows from several facts.

The full comparison did not confirm this: 15 misses, against 11 before. The 86
distinct queries that any full comparison missed since the merge now form a set
of their own. It orders the versions as the full comparison does.

| Scaled bounds | 86 past misses | 697 others | Full comparison |
|---|---|---|---|
| Before each examination | 74 | 692 | 11 misses |
| By cost alone | 70 | 691 | 15 misses |
| First while a tenth of the budget is not spent, then by cost | 76 | 691 | 10 misses |
| The same, with a third | 73 | 690 | |
| The same, with a thirtieth | 74 | 691 | |

The question for the quotient of a product changes neither set by itself.

## Facts without a quantifier

The last two misses of the library are contradictions among facts without a
quantifier. The search drew instances before it had a model of those facts,
and never came to them.

| Order | 87 past misses | 697 others |
|---|---|---|
| As before | 77 | 691 |
| The same search takes the ground facts first | 74 | 687 |

A search that starts with the ground facts leaves other values behind, and
queries close to the limit change. The ground facts now have a search of their
own, with a tenth of the budget, and the main search starts as before. Both
misses are proven in 0.2 seconds. A sample of 204 queries of the library takes
20% fewer instructions, and a set of slow queries takes 1.6% more.

A witness whose range is covered by the literals that the facts use is examined
value by value. That proves one more miss of the library.

## An attempt without products

Z3 proves several of the last misses of the compiler without a lemma about
products. The search examined products at each step and had no budget left for
the instances. When a query mentions a product or a division by a term, the
search now makes one attempt that treats products as unknown numbers, with a
quarter of the budget. The main search follows unchanged. It proves 2 more of
the 87 past misses, 692 of the others as before, and the instructions on two
sets of queries stay within 5%.

Rejected: guessing an equality of two numbers only when two applications of one
function agree on the values of all arguments and differ in their own. It takes
12% fewer instructions on slow queries, and it proves 78 instead of 81 of the
past misses and 694 instead of 692 of the others. A full comparison missed 9
queries instead of 5.

Rejected: deciding the variant of each named value first. It proves 76 of the
past misses instead of 81. For the values that the goal names alone it proves
81, and a full comparison misses 5 queries as before, one of them another one.

## A second search

Parts of the search take a share of the budget, so another budget is another
search. A full comparison with 3,000,000 misses 7 queries instead of 5. With
the shares of 2,000,000 and a budget of 4,000,000, none of the 5 is proven.
With the shares of 4,000,000 two of them are.

When an obligation exhausts its budget, one more search now follows, with
4,000,000. The first search is unchanged, so it can lose nothing.

## Terms that a guess puts into instances

A match binds a variable to the representative of the argument's class. Under a
decision, the instance therefore mentions a term that is equal to the argument
only by that decision, and it outlives the decision. Z3 binds the argument.

The branch `native-bind-arguments` binds the argument, and uses representatives
only before the first decision. It proves `a - (b - t) = t + (a - b)` modulo a
power of two, which the solver missed before, and it takes 250 s instead of
298 s on the compiler. A full comparison misses 4 queries instead of 3: it
loses two that were proven in half a second. One of them is proven again
without the definition of the signed reading of an integer, which it does not
need.

Rejected on top of it: skipping an instance whose arguments are congruent to
those of an earlier one (6 misses, twice the time), and binding the literal or
the construction of a class under a decision (77 instead of 83 past misses).

Rejected without it: a law that relates two quotients of one dividend (82
instead of 84 past misses), and bisection of a range that an integer split
already bounds (no change).

Rejected before it was built: a first search with only the facts nearest to the
goal. For five missed queries, the distance of each fact from the goal was
compared with a minimal set of facts that Z3 needs. By shared symbols, 1 to 3
steps reach the needed facts and most of the others alike: one query has 16
needed facts and 89 others at distance 1. By triggers, up to 21 of 24 needed
facts are not reached at all. No limit on the distance separates them.

The two bindings fail on different queries. The first search therefore binds
representatives, and the second search binds arguments. A full comparison
misses 2 of 35,478 queries. With the bindings in the other order it would miss
at least 3, because the second search does not prove one query that only the
first proves with 2,000,000. The first search keeps the defect: an instance made
under a decision can still mention a term that only the decision made equal.

Integer splits of quotients that a proof does not need are 7% of the work of a
query that the binding of arguments loses, and products are 43%.

## Equations that define a factor of a product

The product theory solves each equation for one unknown and substitutes it. For
`A = 256 * q + a` it could choose the remainder `a`, and `a * b` then became
four products. `(A mod 256) * (B mod 256)` with bounded factors exhausted the
budget, and Z3 needs 0.01 s. An equation is now solved for an unknown that no
product contains, if it has one. A full comparison misses 2 queries as before,
and a minimal set of facts for one of them is proven for the first time.

Rejected: always solving a division for its dividend. It proves the same small
cases, and a full comparison misses 4 queries, one of them in the library.

Rejected: guessing no equality between operands of a nonlinear product, or of
any nonlinear operation. A model that satisfies the products needs no such
guess. The 64-bit case of the product of two ranges is then proven in 1 s, which
exhausted the budget before. Both versions prove 82 instead of 85 past misses
and 694 instead of 695 others, and neither proves a query that the solver
misses. One of the lost queries took 1.96 of its 2.0 million steps before.

The two missed queries are proven from a minimal set of facts. In the product of
two ranges, 9 of 86 other facts exhaust the budget when one is added alone, and
7 of the 9 state bounds. The 33 quantified facts alone do so, the 53 ground facts
alone do so, and leaving out any quarter of the quantified facts does not help.
The number of facts is the obstacle, not one of them.

Rejected: starting the simplex of the product theory from the values of the main
simplex, and a new product from the product of its factors. In the associativity
of the bitwise operators, the simplex falls from 43% to 14% of the work, and the
theory is consulted 106 instead of 71 times, without a proof. In the product of
two ranges it stays at two thirds, and above 90% for 64 bits, so there the
derived products cost the pivots and not the facts. A full comparison misses 4
queries instead of 2, one of them in the library, and the proof of the parity of
a square exceeds the time limit of its test.

## Rules that take part in conflicts

After a search exhausts its budget, the variables of its conflicts name the
quantifiers whose instances introduced them. Compared with a minimal set of
facts, this selects far better than the distance from the goal: in the product
of two ranges, conflicts involve 9 of 43 quantified facts, and 7 of the 9 are
needed. It is not complete. 4 of 11 needed facts take part in no conflict there,
and 22 of 26 in the subtraction modulo a power of two, so it cannot exclude a
fact.

Rejected: delaying the other quantified facts by 1 or 3 steps of depth in the
second search. It proves neither missed query and loses one that the second
search proves. Ground facts alone exhaust the budget too, and a delay of
quantified facts does not address them.

## Reordered facts

One run of a query near the limit of its budget says little. A query is now also
judged by six random orders of its facts. The solver proves the queries that
need its second search in 6, 5 and 5 of 6 orders, and the two missed queries in
none.

Combinations of rejected changes prove the associativity of the bitwise
operators: the warm start with delayed quantified facts in 4 of 6 orders, and
with no guessed equality between factors as well in 3 of 6, the original order
included. They prove a query of the second search in 1 of 6 orders instead of 5.
As a third search, on the branch `native-third-search`, the warm start with
delayed facts proves at most 2 of 6 orders and not the original one. The product
of two ranges is proven in no order by any combination that was tried on it.
Choosing the variant that proves the original order would fit the solver to one
query.

## One square for each product

For a product `x * y` whose value contradicts the values of its squares, the
product theory added `(a * x - b * y)^2 >= 0` for the simplest ratio that the
values violate, solved, and repeated with a better ratio. The ratios can
converge without end, and the theory did nothing else meanwhile. A query made up
to 376 of these steps in a row, and they were 73% of the simplex work of the
theory in the 64-bit case of the product of two ranges. A product now gets one
square. No replayed query changes its result, and a full comparison misses 2
queries as before.

## Quotients of one dividend

Proofs about a number that is truncated twice divide it by 65,536 and by 2^32.
Branch and bound split one quotient and then the other, one unit at a time, and
exhausted any budget. Two changes end this:

- When one divisor divides the other, a law bounds the finer quotient by the
  coarser one: `0 <= x / 256 - 256 * (x / 65536) < 256` for a natural `x`.
- A split takes the fraction with the narrowest range, and not the first. The
  difference above has a range of 256, and each quotient has a huge one.

Two proofs of the backend that the solver had never seen are proven in 6 of 6
orders, and before in none. With the compiler of `e1391e367` merged, a full
comparison misses no query: 12,246 of the library and 18,671 of the compiler.

The law has a price. The subtraction modulo a power of two is proven in 1 of 6
orders instead of 6, although its own order still succeeds. Rejected: to state
the law only before a split of a quotient, which proves it in none, and to
exempt from integrality the quotients that only their own laws mention, which
adds nothing to the law.
