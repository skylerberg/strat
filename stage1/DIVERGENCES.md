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

## Lexer

| stage0 test | Divergence | Verdict |
|---|---|---|
| "bytes that are not UTF-8 are one error" | stage1 reads a source file as a `String`. A file that is not valid UTF-8 fails to load, and the project fails to load with it, so stage1 reports no position and lexes nothing. stage0 reports the bytes where they are and lexes the rest. | Regression |
| "JSON output is valid UTF-8 when a message is about a bad byte" | As above: stage1 produces no diagnostic about a byte that is not UTF-8. | Regression |
| "a Rust raw string reports invalid UTF-8 in its text" | As above. | Regression |
| "two sources of the same text are equal" | stage1's `source.Source` has no `Equal`, and no stage compares sources. | Neutral |
| "at most 200 diagnostics are shown, then a count" | stage1's driver shows every diagnostic and never produces `too_many_diagnostics`. | Regression |

## Parser

| stage0 test | Divergence | Verdict |
|---|---|---|
| "lends own" | stage0 accepts only `lends mut T` and reports `parser.lends_without_mut` at any other mode. stage1 still accepts read-only `lends T`, reports `parser.lends_own` at `lends own T`, and has no `lends_without_mut` code. A method that lends a read-only part lets the caller hold a view that stage0's ownership rules do not check, so stage1 accepts a program that stage0 rejects. | Regression |

## Patterns

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a match on a type whose field failed to resolve reports nothing more" | A field of `Broken`'s variant `B` names an unknown type. stage1 then has no interface for `Broken`, and reports the arm `A` as `types.unknown_variant` after the resolver's `resolve.unknown_name`. stage0 reports only the unknown name. | Regression |
| "code that builds a type that failed to parse reports nothing more" | `type Entry = { name: String }` does not parse. stage1 reports `Entry(name: …)` as `types.not_a_record`; stage0 reports nothing beyond the syntax error. | Regression |

## Interfaces

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a substitution returns the type itself where it replaces no parameter" | The test checks that OCaml returns the same physical value, a property of stage0's sharing. A Truss value has no identity apart from its contents, so the claim has no stage1 counterpart. | Neutral |
| "erasing views returns each part that holds no view itself" | As above: the test checks physical sharing. | Neutral |
| "a test declares Panic or RunForever, which leaves it deterministic" | stage1 does not tell a deterministic test from an external one, so its `truss test` cannot cache a test's result. | Regression |

## Capabilities

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a capability's name alone grants only one of the prelude" | stage1 reports the call as `capabilities.not_granted`, as stage0 does, but reports no problem with the grant itself: a grant of `Ledger` names no capability of the prelude, and stage0 reports it as `Not_a_capability`. | Regression |
| "a dependency that nothing in the package names is reported" | stage1 never reports an unused dependency. `project_catalog.UnusedDependency` exists, but nothing constructs it. | Regression |
| "a dependency named in a path is used" | As above: the test checks that a used dependency is not reported unused, which stage1 cannot get wrong while it reports none. | Regression |
| "a dependency whose trait's method is called with a dot is used" | As above. | Regression |
| "an unused dependency is reported for every kind of definition in the package" | As above. | Regression |
| "an unused dependency is not reported for a package with an error" | As above. | Regression |
| "a dependency that only a test uses is left out of the code's packages" | stage1 does not compute the packages that a package's code, apart from its tests, depends on. | Regression |
