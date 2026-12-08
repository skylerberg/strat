# Divergences from stage0

The stage1 tests are ported from stage0's suites. A stage0 test whose claim
stage1 does not meet is not ported. It is listed here with the behavior that
differs and a verdict:

| Verdict | Meaning |
|---|---|
| Regression | stage1 is worse: it rejects valid code, accepts invalid code, crashes, or reports less or worse than stage0 |
| Neutral | stage1 differs, and neither behavior is better |
| Enhancement | stage1 is better than stage0 |

A regression is fixed in stage1, and its test is ported with the fix.

Some tests that were not ported are omitted here because we have deemed that we
do not want to pot them.

## Parser

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a definition records where its syntax errors are" | stage1 stops after parsing a file with a syntax error, so a definition's positions record no syntax errors. | Neutral |
| "a missing body's syntax error is where the body starts" | As above. | Neutral |
| "moving a broken definition changes nothing in its tree" | As above. | Neutral |
| "an example's diagnostics include those of the methods declared inside it" | stage1 has no parse of one definition apart from its file. | Neutral |
| "a definition whose header did not parse keeps its keyword and name" | stage1's parser returns no tree for a file with a syntax error, so its tree holds no error nodes and records no broken parts. The pipeline stops after parsing, and no later pass reads a broken definition. | Neutral |
| "a failed const keeps its name" | As above. | Neutral |
| "a failed definition keeps its visibility" | As above. | Neutral |
| "a function without a body keeps its signature" | As above. | Neutral |
| "a definition whose header was read again has an id of its own" | As above. | Neutral |
| "a lexer error in a method is recorded in the method alone" | As above. | Neutral |
| "a syntax error at the end of a body lies in the body" | As above. | Neutral |
| "a failed clause at the end lies in the signature" | As above. | Neutral |
| "a field and an update that do not parse are errors in the tree" | As above. stage1 tests that each is one error. | Neutral |
| "indenting a method changes neither its tree nor its diagnostics" | As above. stage1 tests that indenting moves no diagnostic within the method. | Neutral |
| "a trailing lambda followed by more of its line" | stage0 reports `parser.trailing_lambda` and then `parser.unexpected_token` at the rest of the line. stage1 drops the statement at the trailing lambda and reports only `parser.trailing_lambda`. The rest of the line is valid once the lambda is passed as an argument. | Enhancement |

## Patterns

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a match on a type whose field failed to resolve reports nothing more" | A field of `Broken`'s variant `B` names an unknown type. stage1 then has no interface for `Broken`, and reports the arm `A` as `types.unknown_variant` after the resolver's `resolve.unknown_name`. stage0 reports only the unknown name. | Regression |
| "a let whose type reaches an unresolved field type still reports that it can fail" | stage1 stops after resolution reports `resolve.unknown_name` and does not check the binding for `patterns.refutable`. | Regression |

## Core forms

| stage0 test | Divergence | Verdict |
|---|---|---|
| "every derived method of a record and of a sum type satisfies the invariants" | stage0 verifies every core form against its invariants with a core lint: each expression's type agrees with its operands, each place names a declared local, and each call's arguments match its callee's parameters. stage1 has no core lint, so a malformed core form reaches the later passes undetected. | Regression |
| "a method of a derived impl has the generated core form" | stage1 fails to check the derived `not_equal` of an `Equal` impl. | Regression |

## Capabilities

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a capability's name alone grants only one of the prelude" | stage1 reports the call as `capabilities.not_granted`, as stage0 does, but reports no problem with the grant itself: a grant of `Ledger` names no capability of the prelude, and stage0 reports it as `Not_a_capability`. | Regression |
| "a call that a `for` loop makes is named by the loop" | stage1 names the loop's call as "this call" and does not say that the `for` loop makes it. | Regression |
| "an impl cannot swap the capability parameters of its trait's callbacks" | stage1 reports `types.impl_uses` instead of `types.signature_mismatch`. | Regression |

## Logic

| stage0 test | Divergence | Verdict |
|---|---|---|
| "exponential DAG in goal aborts at the 2 MB query limit" | stage1's `show_query` crashes with `Panic.crash` at the same 2 MB limit, where stage0 raises `Compiler_bug.Bug`, which its test catches. A Truss test cannot observe a crash, so the test has no stage1 counterpart. | Neutral |
| "exponential DAG in definition body aborts at the 2 MB query limit" | As above. | Neutral |
| "many small facts exceeding 2 MB abort at the query limit" | As above. | Neutral |

## Compiler bugs

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a bug carries its stage and its message" | stage1 reports a compiler bug with `Panic.crash`, which gives a message and a trace but no stage and none of the compiler's context, and a Truss test cannot observe it. | Regression |
| "a bug gathers the compiler's context, innermost first" | As above. | Regression |
| "a broken invariant the standard library finds is a bug of the stage that ran" | As above. | Regression |
| "a failed assert is a bug of the stage that ran" | As above. | Regression |
| "a bug reads as its stage, its message, and each step of its context" | As above. | Regression |
| "a contract's clauses are formulas that take the function's parameters" | The test process ends with signal 6, an abort, while stage1 checks the probe. | Regression |
| "a loop holds its clauses as formulas, and a `proof` block's statement its body" | As above. | Regression |
| "a law proven by induction is proven once for each constructor of its first value" | stage1 overflows the stack while it checks the probe. | Regression |
| "the laws of derived `Hash` over mutually recursive types are proven" | As above. | Regression |
| "a query's triggers hold no connective and no conditional" | stage1 runs past the test time limit of 600 seconds while it checks the probe. | Regression |

## Tests of stage0's internal forms

These stage0 tests read a form that only stage0 exposes to its tests. stage1
keeps the behavior that the form records, but exposes no counterpart to a
probe, so the test has nothing to read.

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a call that passes fewer arguments than its target takes is a bug" | stage1's emitter makes the same check and reports it with `Panic.crash`, which ends the process. stage0 raises an exception that its test catches; a Truss test cannot observe a panic of the code it calls. | Neutral |
| "a return of nothing from a function with a result is a bug" | As above. | Neutral |
| "a value built with a field its type does not have is a bug" | As above. | Neutral |
| "a call that writes its result to a place it is also given is a bug" | As above. | Neutral |
| "a move out of a constant's static data is a bug" | As above. | Neutral |
| "a compiler bug says which item was being lowered" | stage1's lowering reports a compiler bug with the message of the check alone. Nothing adds the item that was being lowered, so a report of a stage1 compiler bug does not name the definition that triggered it. | Regression |
| "the evaluations of a check share one program for each layer of constants that read each other" | stage0 counts the programs its backend builds; stage1's backend keeps no such count, so a test cannot see how many programs one check builds. | Neutral |
| "the query of a template states the result of running its check" | The test compares a query built before the evaluation pass with one built after it. stage1 builds every query after its evaluation pass and exposes no query without the runs. | Neutral |
| "a constant drawn from the seed is computed when the program starts" | The test sets `TRUSS_SEED` in the process that runs the tests. A Truss test cannot set a variable of its own process, and stage1's `Backend.run_tests` passes no variables to the tests it starts. | Neutral |
| "a program reads the seed that TRUSS_SEED states" | As above. | Neutral |
| "the test runner reports each test's outcome, message, and echo output, a leak, and a worker that ends without a word" | The test builds a test program from fragments it writes by hand, among them one that leaks a block and one that calls `exit`. stage1's backend builds a test program only from the tests it lowers itself, so a test cannot give it such fragments. | Neutral |

## Type inference

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a part with a syntax error is not checked, and the other definitions are" | stage1 stops after parsing a program with a syntax error, so it checks none of its definitions until the syntax errors are fixed. A later layer never handles a definition that the parser could not read. | Neutral |
| "a bound that a literal local's default type fails and several of its types meet is one error that says to declare the local with a type" | stage1 reports the mismatch without the note that says where the literal local took its default type and that it should be declared with a type. | Regression |
| "a bound that a literal local's default type fails is one error that says to declare the local with a type" | As above. | Regression |
| "a literal local given its default type by a member read is one error, with a note, that says to declare the local with a type" | As above. | Regression |
| "a local given its default type by a method call and expected as a type that is no number is not told to declare a type" | As above. | Regression |
| "a local's method of a trait that is not sealed gives the local its default type at the call, and the error says to declare the local with a type" | As above. | Regression |
| "a local's method that two sealed traits declare gives the local its default type at the call, and the error says to declare the local with a type" | As above. | Regression |
| "a loop variable given its default type by a method call says to declare the variable with a type" | As above. | Regression |
| "a statement whose types depend on a literal local gives the local its default type, and the error says to declare the local with a type" | As above. | Regression |
| "a default inside a type argument is explained at the mismatch" | As above. | Regression |
| "a bound's trait argument that two impls could give is not inferred" | stage1 reports `types.cannot_infer` with its generic message, and does not name the undecided type parameter, element type, or value parameter. | Regression |
| "a comparison of empty lists names the first list" | As above. | Regression |
| "a function value whose type argument nothing decides is reported at its name" | As above. | Regression |
| "a method of an empty list names the list, not the method's type parameter" | As above. | Regression |
| "a method of an empty map names the map" | As above. | Regression |
| "a type argument that nothing decides is an error at its call" | As above. | Regression |
| "an array length nothing decides is an error at its call" | As above. | Regression |
| "a later statement that excludes the types of a local's method of a sealed trait is one error, at the call" | stage1 decides a literal local by its default type before a later statement narrows the set of types it may take, so it reports a mismatch where stage0 reports the narrowing. | Regression |
| "a narrowing by an impl's condition reports the condition when a later use excludes it" | As above. | Regression |
| "a negated local of literals compared with a parameter that may be unsigned is an error" | As above. | Regression |
| "a negated local of literals decided unsigned is reported as a negated unsigned value" | As above. | Regression |
| "a loop over a range of literals in a local takes their type from an operand in the body" | As above, and the valid loop is rejected with `types.mismatched_integers`. | Regression |
| "an integer pattern excludes the types its value does not fit from the scrutinee" | As above: stage1 reports `types.mismatched_integers` where stage0 reports `types.literal_out_of_range`. | Regression |
| "a capability parameter takes no written type argument" | stage1 stops with a compiler bug in inference instead of reporting the error. | Regression |
| "a variant that its type does not have is one error" | As above. | Regression |
| "explicit type arguments give exactly the function's own" | As above. | Regression |
| "a goal whose output cannot be inferred reports no later failure" | stage1 reports `types.unknown_member` before `types.cannot_infer`, in the other order. | Neutral |
| "a local used as two types is one error, at the second use" | stage1 reports a mismatch at every later use. | Regression |
| "an `own` loop over an `IntoCursor` impl whose `Cursor` is no cursor reports only the impl" | stage1 also reports `types.not_iterable` at the loop. | Regression |
| "an operator chooses the impl by both operands" | stage1's core form holds no call at the operator's node, so the impl that both operands choose is not recorded there. | Regression |
| "an ordering on Self in a trait's law is its compare" | stage1's core form of `<` on `Self` calls another method than the trait's `compare`. | Regression |
| "a redefined type's derives clause derives nothing for the first definition" | stage1 stops at `resolve.duplicate_definition` and does not report `types.no_impl` in the body. | Regression |
| "a view passed `own` where its owning type is expected is a mismatch and redundant" | stage1 reports only `types.mismatch` and omits `types.redundant_mode`. | Regression |
| "a complete positional list reports missing labels" | stage1 reports one `types.missing_label` instead of one for each unlabeled argument. | Regression |
| "a partial positional list reports missing labels" | As above. | Regression |
| "a trait's written arguments are the ones its call uses" | stage1 ignores the explicit type argument written on the trait call. | Regression |
| "an argument without a parameter is still checked" | stage1 reports `types.positional_after_labeled` and stops checking the extra argument, omitting `types.string_addition`. | Regression |
| "a variable named like another field of a tuple type is an error" | stage1 reports one `types.out_of_order` instead of two. | Regression |
| "a bound goal of a clause is decided with the clause's condition" | stage1 crashes in grant checking with missing bound evidence for an accepted conditional bound goal. | Regression |
| "a field of an index whose output is a view is not assignable" | stage1 accepts the assignment instead of reporting `types.not_assignable`. | Regression |
| "an impl's method has its trait's bounds and parameter types under its own names" | stage1 stops at `types.signature_mismatch` instead of elaborating the method under its trait's adapted signature. | Regression |
| "the body of an impl's method is checked under its trait's bounds" | As above. | Regression |
| "an impl's method names its capability parameters as the trait's method does" | stage1 accepts a renamed capability parameter on an impl method instead of reporting `types.signature_mismatch`. | Regression |
| "an impl's callback types name the capability parameters that its trait's name" | stage1 accepts a renamed capability parameter in a callback type of an impl method instead of reporting `types.signature_mismatch`. | Regression |
| "only the built-in integer and float types implement the sealed number traits" | stage1 stops at interface errors (`types.unsatisfied_bound` and `types.missing_required_impl`) before running package checks for `package.sealed_trait_impl`. | Regression |

## Prover

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a call's requires that may not hold has a note at the clause" | stage1 reports the failed `requires` with no note at the clause. | Regression |
| "a failing bit-vector assertion in a law's proof is cited by its impl's diagnostic" | stage1's diagnostic at the impl has no note that cites the failed assertion. | Regression |
| "a callee's clause in another file is named by its file and line" | stage1 does not say at which file and line the callee's clause is written. | Regression |
| "a failed obligation names a call whose contract a specification did not learn" | stage1 does not say that the specification learned nothing from the contract of a call that may not return. | Regression |
| "a callback with a requires that a condition chooses accepts every argument" | stage1 reports the `requires` twice. | Regression |
| "the same failure on another path is reported once" | stage1 reports the failure once for each path. | Regression |
| "a method's contract depends on the methods that a restated clause of it names" | stage1 reports one `prover.circular_proof` more than stage0. | Regression |
| "a law and a recursion that reach an impl through an associated type's bound are found" | stage1 does not find that the proof of a law assumes that law, so it reports no `prover.circular_proof`. | Regression |
| "a law is not proven through a derived impl that assumes its argument's laws" | As above. | Regression |
| "a law is not proven through a generic function named as a value" | As above. | Regression |
| "a law is not proven through a generic impl that assumes its bound's laws" | As above. | Regression |
| "a law proof that assumes laws proven from its own law is an error" | As above. | Regression |
| "a lambda whose body may not return gives no fact where it is not called" | stage1 learns the contract of a call that may not return, and proves the assertion that stage0 reports. | Regression |
| "a specification learns nothing from a function that never returns" | As above. | Regression |
| "a specification learns nothing from a function value that may abort" | As above. | Regression |
| "a specification learns nothing from a result past the allocation limit" | As above. | Regression |
| "a specification-only function learns nothing from a function that may abort" | As above. | Regression |
| "an ensures that an early return breaks is reported at the `?` that returns" | stage1 reports the failed `ensures` without citing the clause. | Regression |
| "an ensures that the `else` of a `let ... else` breaks is reported at its `return`" | stage1 also reports a failure at the binding, and cites no clause. | Regression |
| "concurrent early exits preserve invariants of disjoint fields and allow sibling races" | stage1 reports the `ensures` at two returns where stage0 reports it at one. | Regression |
| "a loop's cost with a condition counts the loop only where the condition holds" | stage1 reports the loop's cost twice at the same loop, each time after the solver reaches its step limit. | Regression |
| "a template check whose code has errors is not run" | stage1 runs a template check whose code has errors. | Regression |
| "a constant whose evaluation uses too much CPU time is an error of its own check, and is evaluated again on the next check" | stage1 stops with the compiler bug "a value written out while compiling has bytes left over". | Regression |
| "derived methods of constant-time fields are constant time and allocate nothing" | stage1 reports `patterns.unreachable_arm` in the derived methods of a recursive type. | Regression |
| "recursive functions over a recursive type without bounded scalars prove" | As above. | Regression |
| "the derived laws of a type that holds itself in a field are proven from that field's validity" | As above. | Regression |
| "a type error in a callee's body blocks no caller's proof" | stage1's frontend stops on `resolve.unknown_name` before proving unaffected callers. | Regression |
| "a body that calls a broken signature blocks no caller's proof" | stage1's frontend stops on `types.private_in_public` before proving unaffected callers. | Regression |
| "a broken method of a trait blocks no call of its other methods" | stage1's frontend stops on `resolve.unknown_name` before proving unaffected callers. | Regression |
| "a proof blocked by an error in a package its package depends on is not a bug" | stage1's frontend stops on `types.no_impl` in the dependency before proving. | Regression |
| "a branch adds nothing to the query of a quantified obligation in its other branch" | stage1 emits 1 and 2 obligations for the two assertions instead of equal counts. | Regression |
| "a value built on each branch of an `if` poses no query after the `if`" | stage1 poses 1 obligation after the `if` instead of 0. | Regression |
| "a state says whether its proof trusts compiled code" | stage1 records 0 ensures proof states instead of 1. | Regression |
| "a generic type that holds itself with its type arguments swapped depends on the impls of both arguments" | stage1 reports `prover.circular_proof` on the valid mutually parameterized invariant. | Regression |
| "a caller's mutation of a part lent `mut` is its `final(result)`" | stage1 fails to prove `cell.value == 7` after mutating a returned `mut` borrow. | Regression |
| "a clause that names `final(result)` holds when the lend ends and may name `result`" | stage1 fails to prove `counter.count == 4` from `final(result)`. | Regression |
| "an impl of a lending trait method proves the trait's `ensures`, and a caller through a bound assumes them" | stage1 withholds `Slotted.count`'s contract for lacking `cost allocations == 0` and fails to prove `holder.count() == 4`. | Regression |
| "a method that lends `mut` a part with an invariant assumes the caller left it valid" | stage1 hits the solver step limit proving `holder.first.value == 9`. | Regression |
| "a later arm sees an earlier arm's guard's mutations" | stage1 fails to prove `value == 1 ==> result == 1` after a mutating match guard. | Regression |
| "a string literal copied for its owner is one allocation" | stage1 fails `cost allocations == 1` on a copied string literal. | Regression |
| "a string literal copied for its owner is not free" | stage1 accepts `cost allocations == 0` on a copied string literal. | Regression |
| "a template copies its literal text once, as a string literal is copied" | stage1 fails `cost allocations == 1` on a template's literal text. | Regression |
| "an ensures on a `mut` parameter that one branch of a final `if` breaks is refuted at that branch's end" | stage1 reports the failed `ensures` without `"always fails when reached"`. | Regression |
| "concurrent branches with early exits may both run" | stage1 reports two `prover.ensures` diagnostics instead of one. | Regression |
| "an amortized allocation bound spends stored potential" | stage1 fails `cost allocations == 1` after spending stored potential. | Regression |
| "a loop havocs a variable mutably borrowed in its body" | stage1 unsoundly proves `result == 0` when the loop mutates `x` through `match mut x`. | Regression |
| "size-change preserves pattern bindings inside loops" | stage1 reports a non-decreasing recursive call in `bound_condition`. | Regression |

## Ownership

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a loop over a call's view, such as `keys()`, views each element" | stage1 reports a plain mismatch of `String` and `view String`, without saying that the loop variable holds a view where an owned value is expected. | Regression |
| "a view that a call returns is not passed `own`" | stage1 reports a plain mismatch, without the advice to copy the value with `copy()`. | Regression |
| "a view of a `mut` parameter stored in another `mut` parameter escapes, with no fix" | stage1 advises taking the stored part as a type such as `view List`, where stage0 advises taking it as a view parameter of its own. | Regression |
| "an associated type that grows a type reaches the recursion limit" | stage1 reports no `types.recursion_limit`. | Regression |

## Code generation

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a test that reaches a type defined as todo is incomplete, and the others run" | stage1 stops with the compiler bug "todo type" when it lowers a type defined as `todo`. | Regression |
| "build refuses a program whose main can reach a type defined as todo" | As above. | Regression |
| "build refuses a todo that main reaches beside a type defined as todo" | As above. | Regression |
| "a call of a function value in a copy that assumes its condition is unreachable" | stage1 does not compile a copy of the callee that assumes its condition, so the code a caller without `Panic` runs still panics. | Regression |
| "a caller without `Panic` calls a copy of a callee with a condition on values that panics nowhere" | As above. | Regression |
| "a release unit puts each call on the line of the Truss call" | stage1's release unit puts a call's `#line` on the line of the enclosing function, not the line of the Truss call. | Regression |
| "moving a definition changes only the line numbers of its release unit" | As above. | Regression |
| "every C line of an allocating assignment is on the line of its Truss call" | stage1 puts the allocation of an allocating assignment on the line before the Truss call's. | Regression |
| "a program waits for the signals it is sent" | stage1's program ends with the signal it is sent instead of waiting for it. | Regression |
| "Shared's operations need Tasks except directly in a method of a capability's impl, and its value must be Storable" | stage1 reports only the unmet `Storable` bound, and not the uses of `Tasks` outside a method of a capability's impl. | Regression |
| "the modules' tests build" | stage1 rejects the standard library's module tests with `types.not_a_value` at methods with type arguments. | Regression |
| "branches use the enclosing capabilities and bind lets for the code after the block" | stage1's program runs out of memory. | Regression |
| "on threads, a task that leaves its thread in a coroutine resumes with any number of threads" | stage1 rejects the `provide` of `SeededTasks` with `capabilities.not_an_implementation`. | Regression |
| "functions of one name in modules `a.b`, `a__b`, and `my-dir` build apart" | stage1 names a module by a path of identifiers, and `my-dir` is not one, so the probe cannot name the module. | Neutral |
| "a test that reaches a constant whose evaluation reaches a todo is incomplete, and the others run" | stage1 does not report the expected incomplete outcome for a test reading a constant whose evaluation hits `todo`. | Regression |
| "a derived equal stops at the first field that differs" | stage1 emits two branches instead of one in derived `Equal.equal` for a two-field record. | Regression |

## MIR

| stage0 test | Divergence | Verdict |
|---|---|---|
| "an integer's inherited `max` calls that integer's `compare` and no other type's" | stage1's MIR of the inherited `max` records no calls of `compare` or `equal`. | Regression |
| "a derived impl assumes its own method, and its method assumes the fields' impls" | stage1's derived `Equal` impl records no assumed `Equal.equal` method. | Regression |

## Resolution

| stage0 test | Divergence | Verdict |
|---|---|---|
| "impls rejected for different function type arguments have distinct keys" | stage1 stops after parsing a program with a syntax error, so it declares no definition of the file, and no impl has a key. | Neutral |
