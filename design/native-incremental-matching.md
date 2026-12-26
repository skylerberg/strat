# Incremental matching for the native solver

Status: all three steps are implemented.

## Purpose

Matching finds the terms at which a quantified fact can be instantiated. The
solver matches each trigger again whenever something may have changed. That
prevents the search from drawing instances between decisions, which two proofs
need (`native-remaining-failures.md`).

Measured on one run of each query. "Eager" is the prototype that draws every
match before each decision.

| Query | Search | Decisions | Triggers visited | Triggers matched again | Matches already known |
|---|---|---|---|---|---|
| bitwise operators | eager | 183 | 6,107 | 226 | 83% |
| product of two ranges | today | 237 | 13,649 | 1,030 | 89% |
| product of two ranges | eager | 347 | 33,160 | 1,575 | 95% |

A visit computes the classes of every operand of every candidate, to learn that
nothing changed. In two queries that eager instances make too slow, matching
takes 84% and 98% of the time.

Today's search spends about 13% of its time on matching, by an older
measurement. Incremental matching alone will not make it much faster. Its value
is that it makes the second change possible.

## The model

`Congruence.changes` is a log. Every term that enters and every merge of two
classes appends a change, and a retreat from a decision removes the changes made
since. `Propagation` already reads the log with two cursors, `implied` and
`linked`, and restores them from the `Moment` of the decision. The matcher is a
third reader.

```text
type Site(quantifier: Term, trigger: UInt64, pattern: UInt64)

type Edge(head: Symbol, position: UInt64)

type Index(
  by_head: Map[Symbol, List[Site]],
  by_edge: Map[Edge, List[Site]],
)

type Match(quantifier: Term, substitution: Substitution, depth: UInt64)

type Matcher(index: Index, cursor: UInt64, matches: List[Match])
```

- A site is the place of one pattern in one trigger.
- An edge is an operand position of a function inside a pattern. The index names
  the sites whose matches can depend on the class at that position.
- The matcher holds the matches found since the root of the search that no
  instance has used.

The index says where to look. `match_operands` already says what matches there,
and it stays as it is.

## What a change can complete

| Change | New matches are at |
|---|---|
| The term `f(…)` enters | that term, at each site of `f` |
| Two classes merge | the applications above either class, found through `uses`, at each site of an edge that leads to them |
| A quantifier becomes true | every candidate of its triggers |

A merge matters to a pattern in four ways: an operand is a compound pattern and
the class gains an application with its head; it is a ground term and joins the
class of that term; it is a variable that occurs twice; or it is a shifted
variable and the class gains a literal. An edge covers all four. For a pattern
nested deeper than one level, the matcher climbs from the class through `uses` to
the root of the pattern.

A trigger of several patterns takes the new match of one pattern and joins it
with every candidate of the others.

The set of places may be too large, which costs time. It must never be too small,
which loses a proof without a message.

## Laws

1. **Completeness.** After the matcher reads the log, the matches that it has
   found are those that matching every candidate finds, up to congruence.
2. **Retreat.** A retreat to a decision restores the cursor and the matches of
   that decision.
3. **Independence.** The matcher reads classes and terms. It never reads a truth
   value except that of a quantifier, and never draws an instance.

Law 2 needs a rule. Suppose that a merge happens at level 2 and the matcher reads
it at level 5. A retreat to level 3 drops the match and keeps the merge, and the
cursor has passed it. The match is lost. **The matcher therefore reads the whole
log before each decision.** `Propagation.decide` can state that as a
precondition: the cursor equals the length of the log.

An instance that was drawn outlives a retreat, because it follows from its
quantifier alone. Only a match that nobody used is withdrawn.

## What it replaces

| Removed | Why |
|---|---|
| `Dependencies`, `Matches`, `Source` | The log says what changed |
| `list_operand_classes`, `list_depths`, `count_candidates` | Used only to decide whether to match again |
| `Instantiation.survey`, `propose`, `match_source` | The matches are already there |

`find_next_depth` becomes the minimum depth of the matches. `match_trigger` stays
for a quantifier that becomes true, and it is the reference for law 1. The two
systems never exist side by side in a commit.

## When to draw an instance

This is a separate change, after the matcher. The rule to try is: between two
decisions, draw the matches of least depth whose terms the assignment uses.

An earlier experiment limited matching to terms of atoms that hold, and nothing
changed, because after thousands of decisions nearly every term occurs in one.
That search drew instances late. Z3 proves both missed queries without its
relevancy, the product of ranges in 3 of 4 orders. So the first attempt is depth
alone, and relevancy is added only if a measurement asks for it.

If it works, these can go: the assessment of instances against a model, the depth
limits of the first round, `Binding`, and perhaps the second search.

## Order of work

1. The index and the matcher, with the instances drawn as today.
   - Tests: one small example for each row of the table of changes, for each of
     the four ways that a merge matters, and for a retreat. Each compares the
     matcher with matching every candidate.
   - Once, outside the repository: both matchers run on the library and the
     compiler, and any difference stops the run.
   - Done when no difference is found and the saved queries prove at least 85 of
     87 and 696 of 697. The order of instances can change, so single results may.
2. Instances between decisions.
   - Done when the bitwise operators are proven in 6 of 6 orders and no other
     query is lost in a full comparison.
3. Removal of what step 2 replaces.

## When to stop

- If the two matchers cannot be made to agree, the index is wrong in principle,
  and the cache of today stays.
- If step 2 needs more than depth and relevancy to choose instances, it repeats
  the tuning that it should replace, and the design is wrong.

## Alternatives

- **Better dependencies for the cache.** Each visit still compares the state of
  every candidate. The cost stays proportional to the query and not to the
  change.
- **A matching abstract machine,** as in Z3. It shares work between patterns with
  a common prefix. It answers what matches, and the measurements show that the
  cost is in where to look. It can replace `match_operands` later.
- **Relevancy inside the matcher.** Law 3 forbids it. The matcher would depend on
  the assignment, and law 1 could no longer be tested against a simple reference.

## Open questions

- After a retreat, `Propagation.restore` registers later terms again, and the
  matcher reads them again. The matches are known by then, but the reading has a
  cost, which step 1 measures.
- A trigger of several patterns can have many candidates to join. Z3 delays such
  triggers. Step 1 counts the joins before anything is delayed.

## Result

The matcher agrees with matching every candidate on 46 million matches of 212
queries.

| Full comparison | Library misses | Compiler misses | Compiler time |
|---|---|---|---|
| Before | 0 | 2 | 316 s |
| After | 0 | 1 | 260 s |

The associativity of the bitwise operators is proven in 6 of 6 orders. The
product of two ranges is the remaining miss.

- **Relevancy was necessary.** Depth alone lost two proofs. A term is now a
  candidate once a literal with a value mentions it, and a selection is one with
  its construction. Law 3 is weaker than proposed: the matcher reads the trail,
  through a cursor like the others. Before the search gives up, every term is a
  candidate.
- **An instance that the model satisfies is not drawn at once.** Drawing them
  loses queries to the size of the search.
- **The depth limit is 3, by measurement and not by a reason.** Of 89 sensitive
  queries it proves 77, and 4, 6, 8 and 10 prove 73, 76, 74 and 74. Z3 uses 10.
- **Walks of shared terms were the cost.** Three functions visited a shared
  subterm once for each path to it: `logic.mentions`, the choice of triggers, and
  `Congruence.find_representative`. Together they took a check of the compiler
  from minutes to a time limit. None of them stated a bound of its time.
- **The budget is 4,000,000, and 8,000,000 for the second search.** With half of
  that, proofs depended on the order of the facts. A larger budget did not help
  before this change.

Step 3 removed the two parts whose absence costs no proof:

- **The attempts before the main search**, on the ground facts alone and with
  products as numbers.
- **The preference for instances about a witness.**

The case analysis seemed as unnecessary when it alone was removed. Without the
attempts as well, 129 of 147 sensitive queries are proven instead of 134, so it
stays. The second search and the satisfied instances of facts also prove queries
that nothing else does.

The matcher has no `cost` clause. A clause needs one on each callee, and the join
of several patterns takes a product of their candidates. A test states instead
that reading a new term takes the same effort however many terms were read before.

One further defect was unrelated to matching. The product theory multiplied only
the bounds that were stated. `a <= h` and `h <= A` gave no bound of `a * b` by
`A * B`. `projection.strat` eliminates an unknown between two factors if no more
inequalities remain than before.
