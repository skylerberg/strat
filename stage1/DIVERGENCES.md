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

## Documents

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a signature without a body in an example is checked" | stage0 parses a document's examples with a snippet grammar that accepts a signature without a body, so `fn f(x: Int64)` followed by a clause reports only `parser.needs_parentheses`. stage1 has no snippet parser; it parses an example as a file and also reports `parser.missing_body`. | Neutral |
| "Menhir resolves the grammar's three known conflicts by precedence, and no other" | stage0 holds a reference grammar in Menhir beside its parser; stage1 has only its parser, so it has no grammar whose conflicts a test can count. | Neutral |
| "<document> block <n> parses cleanly, and the grammar accepts it" | stage1's document tests check that every block parses with stage1's parser. The second half, that the Menhir reference grammar accepts the block's tokens, has no stage1 counterpart. | Neutral |

## Patterns

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a match on a type whose field failed to resolve reports nothing more" | A field of `Broken`'s variant `B` names an unknown type. stage1 then has no interface for `Broken`, and reports the arm `A` as `types.unknown_variant` after the resolver's `resolve.unknown_name`. stage0 reports only the unknown name. | Regression |
| "code that builds a type that failed to parse reports nothing more" | `type Entry = { name: String }` does not parse. stage1 reports `Entry(name: …)` as `types.not_a_record`; stage0 reports nothing beyond the syntax error. | Regression |
