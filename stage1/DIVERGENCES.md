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
| "a definition records where its syntax errors are" | stage0 parses each definition apart and stores its tree with spans relative to the definition's base, so that a moved definition keeps an equal tree and the database reuses what was computed from it. stage1 parses a file whole, with spans from the start of the file, and records no positions per definition. Without an incremental database nothing reads the relative positions. | Neutral |
| "a missing body's syntax error is where the body starts" | As above. | Neutral |
| "spans are relative to the definition" | As above. | Neutral |
| "moving a definition changes nothing in its tree" | As above. | Neutral |
| "interpolations are parsed with the definition's base" | As above. | Neutral |
| "a definition's diagnostics are placed in the file by its base" | As above. | Neutral |
| "moving a broken definition changes nothing in its tree" | As above. | Neutral |
| "an example's diagnostics include those of the methods declared inside it" | As above: stage1 has no parse of one definition apart from its file. | Neutral |

## Documents

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a signature without a body in an example is checked" | stage0 parses a document's examples with a snippet grammar that accepts a signature without a body, so `fn f(x: Int64)` followed by a clause reports only `parser.needs_parentheses`. stage1 has no snippet parser; it parses an example as a file and also reports `parser.missing_body`. | Neutral |
| "Menhir resolves the grammar's three known conflicts by precedence, and no other" | stage0 holds a reference grammar in Menhir beside its parser; stage1 has only its parser, so it has no grammar whose conflicts a test can count. | Neutral |
| "<document> block <n> parses cleanly, and the grammar accepts it" | stage1's document tests check that every block parses with stage1's parser. The second half, that the Menhir reference grammar accepts the block's tokens, has no stage1 counterpart. | Neutral |
| "GUIDE.md blocks 11 to 20 check, and prove unless they are excerpts" | stage1 rejects the guide's `provide` of an implementation such as `MemoryFiles` or `CapturedConsole` with `capabilities.not_an_implementation` and `capabilities.provide_mode`. | Regression |
| "GUIDE.md blocks 21 to 30 check, and prove unless they are excerpts" | As above. | Regression |
| "GUIDE.md blocks 31 to 38 check, and prove unless they are excerpts" | As above. | Regression |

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
| "a trait whose header did not parse satisfies every bound that names it" | stage1 reports `types.unsatisfied_bound` at a bound that names a trait whose header did not parse. | Regression |

## Core forms

| stage0 test | Divergence | Verdict |
|---|---|---|
| "every derived method of a record and of a sum type satisfies the invariants" | stage0 verifies every core form against its invariants with a core lint: each expression's type agrees with its operands, each place names a declared local, and each call's arguments match its callee's parameters. stage1 has no core lint, so a malformed core form reaches the later passes undetected. | Regression |
| "a method of a derived impl has the generated core form" | stage1 fails to check the derived `not_equal` of an `Equal` impl. | Regression |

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
| "a call that a `for` loop makes is named by the loop" | stage1 names the loop's call as "this call" and does not say that the `for` loop makes it. | Regression |
| "a capability's implementation cannot take only the callbacks that terminate" | stage1 reports `types.signature_mismatch` at the impl and also the errors that follow from the wrong signature in its body. | Regression |
| "an impl cannot swap the capability parameters of its trait's callbacks" | As above. | Regression |
| "an impl cannot take only the callbacks that terminate where its trait takes any" | As above. | Regression |
| "an impl cannot take only the callbacks that use no capability" | As above. | Regression |
| "providing a dependency's type checks the grants for the capabilities of its impls" | stage1 reports `capabilities.not_an_implementation` and `capabilities.not_available` where stage0 reports `capabilities.not_granted`. | Regression |

## Manifests

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a dependency is added after a manifest's other entries, granted nothing" | stage1 has no `truss add`, and its `manifest` package has no function that adds a dependency to a manifest's text. | Regression |
| "a dependency is added to a manifest with no dependencies, in a table of its own" | As above. | Regression |
| "a dependency a manifest already lists is not added again" | As above. | Regression |

## Logic

| stage0 test | Divergence | Verdict |
|---|---|---|
| "exponential DAG in goal aborts at the 2 MB query limit" | stage1's `show_query` crashes with `Panic.crash` at the same 2 MB limit, where stage0 raises `Compiler_bug.Bug`, which its test catches. A Truss test cannot observe a crash, so the test has no stage1 counterpart. | Neutral |
| "exponential DAG in definition body aborts at the 2 MB query limit" | As above. | Neutral |
| "many small facts exceeding 2 MB abort at the query limit" | As above. | Neutral |

## Incremental database

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a client whose background process exits without serving gets an error at once" | stage1 has no incremental database: every command recomputes each pass from the sources, so nothing records, reuses, or invalidates a result. | Regression |
| "a background process does not listen in a cache that other users can write, where they could replace its socket" | As above. | Regression |
| "the files of a background process that ended without removing them are removed, and a running process keeps its own" | As above. | Regression |
| "a test executable given an argument exits at once instead of running its tests" | As above. | Regression |
| "the background process answers each request and sends its progress" | As above. | Regression |
| "a drain reports each stage from zero units to its total, and nothing at its end" | As above. | Regression |
| "a caller's checked body reads the callee's interface and not its body" | As above. | Regression |
| "a contract reads no resolved names of its body" | As above. | Regression |
| "a checked body reads its callee's signature check" | As above. | Regression |
| "a checked body records one read of its callee's interface and signature check" | As above. | Regression |
| "an edit that fails a callee's signature check, and leaves its interface as it was, checks the caller's body again" | As above. | Regression |
| "a type's facts read interfaces and type facts, and no signature check" | As above. | Regression |
| "a caller's checked body and proof read no place or text of the callee" | As above. | Regression |
| "an import check reads no text of its file" | As above. | Regression |
| "a package check reads no place" | As above. | Regression |
| "a reformat inside a definition recomputes no proof" | As above. | Regression |
| "a reformat inside a definition with a type error recomputes no check of it" | As above. | Regression |
| "moving a definition to another file of its module recomputes no definition's part" | As above. | Regression |
| "an edit to a body recomputes no part of a caller" | As above. | Regression |
| "an edit to a signature recomputes the callers" | As above. | Regression |
| "an edit to an ensures recomputes the callers' proofs and not their checks" | As above. | Regression |
| "an edit to a constant recomputes the contracts whose patterns name it" | As above. | Regression |
| "adding the definition that a call names fixes the call" | As above. | Regression |
| "saving between an edit and its proofs keeps the call graph whole" | As above. | Regression |
| "removing a definition deletes its parts and fails its callers" | As above. | Regression |
| "a field that makes a type not plain recomputes the types that hold it" | As above. | Regression |
| "a body that compares a type reads the impls of the trait for the type" | As above. | Regression |
| "an impl of another trait for a type leaves the bodies that compare the type" | As above. | Regression |
| "a checked body reads its contract and not the interfaces that its contract calls" | As above. | Regression |
| "a call that closes a cycle recomputes the proofs of the cycle's members and no other" | As above. | Regression |
| "removing the call that closes a cycle splits its recursion group" | As above. | Regression |
| "a function's call edges read the dependencies of no package" | As above. | Regression |
| "a construction that runs a field default that fails adds no call edge to the default's callee" | As above. | Regression |
| "a type whose invariant calls a function that builds the type is one proof group with it, and no recursion group" | As above. | Regression |
| "a function that uses a type whose invariant does not reach it has no proof group" | As above. | Regression |
| "a function whose contract calls it is its own proof group" | As above. | Regression |
| "a derived method's call edges read its body MIR" | As above. | Regression |
| "a function that passes a derived impl where a bound needs one has a proof" | As above. | Regression |
| "a definition may abort where it or a callee allocates" | As above. | Regression |
| "a caller whose call edges failed may abort, whatever the order of the units" | As above. | Regression |
| "a caller is run after a callee that an edit to its own callee made stale" | As above. | Regression |
| "a caller is run after a callee that another of its callees made stale, whatever the order of the units" | As above. | Regression |
| "a definition does not abort through code that never runs" | As above. | Regression |
| "a call through a bound or of a function value is an abort site unless it states no allocation" | As above. | Regression |
| "a recursion group may abort where one member allocates" | As above. | Regression |
| "a field's type whose impl calls back joins the recursion group of a function that passes the derived impl where a bound needs one" | As above. | Regression |
| "a trait leaving a type's `derives` list takes the derived method out of the call graph" | As above. | Regression |
| "an inherited method's call edges read the MIR of its trait's provided body" | As above. | Regression |
| "an impl's method that calls the caller of a method the impl inherits joins their recursion group" | As above. | Regression |
| "removing a function that a function of its package calls matches a cold build" | As above. | Regression |
| "removing a function that another package calls matches a cold build" | As above. | Regression |
| "removing an impl that a provided method reaches through `Self` matches a cold build" | As above. | Regression |
| "removing a provided method that another package's call graph reaches through an impl matches a cold build" | As above. | Regression |
| "a dependency's body that fails reports its error and hides a recursion through it only until the body is fixed" | As above. | Regression |
| "adding a file and then removing it recomputes no part of the other file's definitions" | As above. | Regression |
| "reformatting a callee recomputes no caller's proof" | As above. | Regression |
| "an edit to a callee's body recomputes its lowered code and not its caller's" | As above. | Regression |
| "an edit to a callee's body renders the callee's development unit and not its caller's" | As above. | Regression |
| "an edit to a file renders the release units of that file's items and of no other" | As above. | Regression |
| "listing the linked items of a program again renders no unit" | As above. | Regression |
| "a field added to a type renders the development units that define the type" | As above. | Regression |
| "a callee that leaves a program leaves the development units of the items that stay" | As above. | Regression |
| "a call that is removed with its callee collects the callee's lowered code" | As above. | Regression |
| "a removed reference collects exactly the items that only it reached" | As above. | Regression |
| "a recursive call that stops passing a part recomputes the calls of its group without a decrease" | As above. | Regression |
| "removing a computed constant collects the item of its evaluation" | As above. | Regression |
| "removing a test collects the items that only it reached" | As above. | Regression |
| "lowering a package lowers its own tests and not another package's" | As above. | Regression |
| "removing a type collects the items at that type without computing them" | As above. | Regression |
| "the key of an item names every type defined as todo that the item reaches" | As above. | Regression |
| "an edit to a function and to one that it reaches through an unchanged function lowers both" | As above. | Regression |
| "lowering the code that the tests of one package reach lowers no code of a package that it does not depend on" | As above. | Regression |
| "keying the tests of one package after an edit to a package that it depends on and to a third package keys no item of the third" | As above. | Regression |
| "defining a type that was todo lowers the code that reaches it again" | As above. | Regression |
| "a type that comes to contain itself in place fails the lowered code that lays it out" | As above. | Regression |
| "an edit to a constant recomputes the constants that fold it, which lower no copy of it" | As above. | Regression |
| "adding a dependency to a manifest fixes the dependent's use of it" | As above. | Regression |
| "adding a package and then removing it matches a cold build each time" | As above. | Regression |
| "a new version of a loaded package recomputes only the readers of what changed" | As above. | Regression |
| "a database saved after a cold build and reopened recomputes nothing" | As above. | Regression |
| "a database reopened with a changed file recomputes what propagating the change does" | As above. | Regression |
| "a database reopened without a file it saved removes the file's definitions" | As above. | Regression |
| "a database saved after a change set reopens as the propagated database" | As above. | Regression |
| "a database saved after a partial drain reopens with its stale parts" | As above. | Regression |
| "a database saved before the call graph drops removed definitions reopens without their recursion groups" | As above. | Regression |
| "a database saved after a package is removed reopens without the package" | As above. | Regression |
| "a database closed before a change set commits reopens as it was before the change set" | As above. | Regression |
| "a database written by another compiler is rebuilt" | As above. | Regression |
| "a database file that SQLite cannot read is rebuilt" | As above. | Regression |
| "a database written to .truss and reopened recomputes nothing" | As above. | Regression |
| "a copy of a project with a changed file recomputes what propagating the change does" | As above. | Regression |
| "a second overlay keeps the proofs that the first computed" | As above. | Regression |
| "a database that holds an overlay is closed without a commit" | As above. | Regression |
| "an overlay whose files equal the saved files is committed as the saved files" | As above. | Regression |
| "a propagation with no stale part counts no work" | As above. | Regression |
| "a computed part whose value comes out unchanged is counted as unchanged, not written" | As above. | Regression |
| "a lookup that a computation repeats is a read and not another distinct read" | As above. | Regression |
| "removing a definition counts the removal of its checked body as a write" | As above. | Regression |
| "counting an operation counts the work of a database that the operation copies" | As above. | Regression |
| "a module whose declarations come out unchanged is counted as unchanged, not written" | As above. | Regression |
| "adding a file to a module recomputes the namespace, which reads the files" | As above. | Regression |
| "adding the module that a use names matches a cold build" | As above. | Regression |
| "adding a module re-resolves no definition that does not name it" | As above. | Regression |
| "removing a module re-resolves no definition that does not name it" | As above. | Regression |
| "removing the module that a use names re-resolves the user" | As above. | Regression |
| "a line added above the use items moves their diagnostics and resolves no definition again" | As above. | Regression |
| "a read of a part whose computation raised a compiler bug raises that bug" | As above. | Regression |
| "a part whose computation raised a compiler bug is computed at the next input" | As above. | Regression |
| "a part whose computation raised an exception that is no compiler bug is computed at the next input" | As above. | Regression |
| "a request that reads a fact computes nothing" | As above. | Regression |
| "listing a file's diagnostics runs as many statements for twenty definitions as for one" | As above. | Regression |
| "no statement of a build from nothing grows faster than the project" | As above. | Regression |
| "listing the linked items of a program after an edit to one body runs as many statements for forty modules as for four, and renders the edited unit in as many steps" | As above. | Regression |
| "the readers of a module are the definitions and the files that name it" | As above. | Regression |
| "listing a file's diagnostics reads no part" | As above. | Regression |
| "a dependency is reported while no body of its package uses it" | As above. | Regression |
| "an edit inside a reference cycle keys the cycle and the code that reaches it again" | As above. | Regression |
| "a test key records no read, in a reference cycle or out of one" | As above. | Regression |
| "a blocked proof in a package with no error is a compiler bug" | As above. | Regression |
| "every kind of written definition has a proof" | As above. | Regression |
| "a package build writes no edge that only records a read" | As above. | Regression |
| "a package database records the diagnostics of its package, and none when it checks" | As above. | Regression |
| "a package build runs its check on the package's diagnostics before it saves the file" | As above. | Regression |
| "two databases built from different files differ in their rows" | As above. | Regression |
| "a verdict says whether the solver proved its obligation" | As above. | Regression |
| "deciding a file again without a change decides no definition" | As above. | Regression |
| "an edit to one body decides that definition and no other" | As above. | Regression |
| "a database decided again after an edit equals one decided from nothing" | As above. | Regression |
| "an edit above a definition decides it no further, and its states move with it" | As above. | Regression |
| "draining Check_imports executes a constant number of SQL statements" | As above. | Regression |
| "Check_imports reports duplicate, missing, shadowed, and unused imports across files" | As above. | Regression |
| "a compiler bug in Check_imports isolates only the failing file" | As above. | Regression |
| "a non-bug exception in Check_imports leaves every file stale for retry" | As above. | Regression |
| "listing manifest problems reports unused dependencies across many packages" | As above. | Regression |
| "exporting a package from a proven database strips proofs and matches a cold build" | As above. | Regression |
| "TRUSS_TEST accepts a comma-separated list of substrings" | As above. | Regression |
| "a passing test's pass is recorded, and only a changed test runs again" | stage1 records no test result, so every run builds and runs each test again, and no record is ever `cached`. | Regression |
| "renaming a definition that a test reaches changes its key" | stage1 records no test result, so it derives no key for a test from the code the test reaches, and groups no items into components to derive one. | Regression |
| "changing the code a test reaches changes its key" | As above. | Regression |
| "a caller's key reads its callee's code only through the callee's key" | As above. | Regression |
| "items that call each other are one component, after the ones they reach" | As above. | Regression |
| "an item that calls only itself is a component of its own" | As above. | Regression |
| "a test that reaches items that call each other has a key" | As above. | Regression |
| "the items of a group have keys of their own" | As above. | Regression |
| "a development build of a program that was built before reads no unit's text" | stage1 keeps no unit text between builds, so a second build renders and compiles every unit again. | Regression |
| "a release build of a program that was built before reads no unit's text" | As above. | Regression |
| "a release build reads the value that a development build evaluated" | stage1 stores no evaluated value, so each build evaluates its computed constants again. | Regression |
| "a command reads the result that an earlier command recorded, and builds no program" | As above. | Regression |
| "a stored run is read by its input hash, and Z3 is not run" | stage1 stores no solver run, so every check runs Z3 again for each query. `solve_all` reports each run and its input hash, but nothing reads a run back. | Regression |
| "an unknown answer's reason is read back from its stored runs" | As above. | Regression |
| "a falsifiable answer is read back from its stored runs" | As above. | Regression |
| "deciding an edited body runs Z3 only for the queries that changed" | As above. | Regression |
| "code that reads a dependency's computed constant knows its value, and trusts compiled code" | stage1 loads a dependency from its sources and builds no package database, so a dependency's constant is evaluated with the dependent's own program, not read from the dependency's stored evaluation. | Regression |
| "a project evaluates no assertion by evaluation of a package that it loads" | `run_evaluation_pass` collects the evaluations of every definition in the program, so a check evaluates each `by evaluation` assertion and computed constant of every dependency, the standard library included, again. | Regression |

## Standard library loading

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a standard library database that cannot be loaded is loaded by the next caller, not refused for the rest of the process" | The test covers loading the standard library into stage0's incremental database. stage1 reads the standard library's sources for each command and has no database to load. | Neutral |

## Registry

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a version is three numbers" | stage1 has no package registry client: its driver has no `add`, `upgrade`, or `publish`, and nothing reads versions, lock files, or a store. | Regression |
| "versions compare by their numbers, not as text" | As above. | Regression |
| "a package's versions start with the number at the end of its name, or 1" | As above. | Regression |
| "a package's hash does not depend on the order its files are given in" | As above. | Regression |
| "a package's hash is the BLAKE3 hash of a line for each path and its bytes' hash" | As above. | Regression |
| "a package's hash changes with a file's bytes, and with its path" | As above. | Regression |
| "a lock file is read, and is written back as it is" | As above. | Regression |
| "a lock file with nothing in it has no package" | As above. | Regression |
| "a lock file without its first line is malformed" | As above. | Regression |
| "a line that is not a name, a version, and a hash is malformed, at its line" | As above. | Regression |
| "a prelude capability that a lock file holds by its full path is written by its name" | As above. | Regression |
| "a capability that a lock file holds is a name or a full path" | As above. | Regression |
| "a lock file's lines are in order of owner, and then of name" | As above. | Regression |
| "a version must start with the number its package's name ends in" | As above. | Regression |
| "a registry lists a package's versions in the order they were added" | As above. | Regression |
| "a version is fetched into a directory named by its hash, with every file" | As above. | Regression |
| "files that do not have the hash asked for are not kept" | As above. | Regression |
| "a version the registry does not hold is not fetched" | As above. | Regression |
| "a build uses the version its lock file names, and nothing newer" | As above. | Regression |
| "a build uses the highest version any of its packages was published with" | As above. | Regression |
| "a version the lock file names above every record's is kept" | As above. | Regression |
| "a package no dependency reaches is not in the build, whatever the lock file names" | As above. | Regression |
| "a dependency that nothing gives a version is a problem that names who wants it" | As above. | Regression |
| "a version whose files cannot be had is a problem" | As above. | Regression |
| "a record that names a version under another hash than the build's is a problem" | As above. | Regression |
| "a project's package is used whatever the registry has by its name" | As above. | Regression |
| "a package holds the capabilities the project grants it" | As above. | Regression |
| "a package holds only the granted capabilities that its user holds itself" | As above. | Regression |
| "a package holds every capability any of its users grants it" | As above. | Regression |
| "a package holds a capability that its user holds, whether each manifest writes it by its name or by its full path" | As above. | Regression |
| "where a lock file differs from the one a build gives is told for each package" | As above. | Regression |

## Lock files

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a lock file exists while it is held, and its release removes it" | stage0 serializes its background processes with lock files. stage1 has no background process, so it takes no lock. | Neutral |
| "another process cannot take a held lock until its holder releases it" | As above. | Neutral |
| "a lock this process holds reads as held, and checking does not release it" | As above. | Neutral |
| "another process's lock reads as held" | As above. | Neutral |
| "taking a lock this process already holds is a compiler bug" | As above. | Neutral |
| "a process waiting for a lock takes the file that replaces the released one" | As above. | Neutral |

## Object cache

| stage0 test | Divergence | Verdict |
|---|---|---|
| "collecting past the budget removes the cache file used least recently" | stage1 keeps no cache of compiled objects, so each build compiles every unit again. | Regression |
| "collecting within the budget keeps an unused cache file" | As above. | Regression |
| "a new cache's directory can be read and written by its user alone" | As above. | Regression |
| "a cache is refused in a directory that its group or other users can write, where they could plant compiled objects" | As above. | Regression |
| "a cache is refused at a path that is not a directory" | As above. | Regression |
| "with HOME unset, the default cache is in the home directory of the user's account, not in the shared temporary directory" | As above. | Regression |
| "an object that a build finds again is as new as that build" | As above: stage1 finds no object again. | Regression |
| "a release object names its Truss file and no directory it was built in" | stage1 writes each unit's C source into the objects directory and compiles it there, and maps only the working directory with `-fdebug-prefix-map`. A release object therefore names the objects directory of the machine that built it, so two builds in different directories give different objects. | Regression |

## File-system paths

| stage0 test | Divergence | Verdict |
|---|---|---|
| "joining the empty relative path gives the directory itself" | The test covers stage0's own path functions. stage1 uses the standard library's `files.Path`, whose tests belong to the standard library, which stage1 does not test. | Neutral |
| "joining to the empty directory gives the relative path itself" | As above. | Neutral |
| "joining writes one separator, whatever the directory ends with" | As above. | Neutral |
| "the root's relative path is empty, with or without a trailing slash" | As above. | Neutral |
| "a path below the root has its relative path, without a trailing slash" | As above. | Neutral |
| "a path that extends the root's last name is not under the root" | As above. | Neutral |
| "every absolute path is under the file-system root" | As above. | Neutral |
| "every relative path is under the empty directory, and no absolute path is" | As above. | Neutral |
| "a directory is inside itself and its ancestors, not its siblings" | As above. | Neutral |
| "the parent of a top-level path is the empty directory or the file-system root" | As above. | Neutral |
| "the parent of a nested path ignores a trailing slash" | As above. | Neutral |
| "the empty directory and the file-system root have no parent" | As above. | Neutral |
| "normalizing removes . and a name followed by .., and keeps the .. that leave a relative path" | As above. | Neutral |

## Database encoding

| stage0 test | Divergence | Verdict |
|---|---|---|
| "zero is one byte" | The test covers the CBOR encoding of stage0's database records. stage1 has no database, so it encodes no records. | Neutral |
| "23 is the largest one-byte integer" | As above. | Neutral |
| "24 takes a one-byte argument" | As above. | Neutral |
| "1000 takes a two-byte argument" | As above. | Neutral |
| "1000000 takes a four-byte argument" | As above. | Neutral |
| "a trillion takes an eight-byte argument" | As above. | Neutral |
| "the largest 64-bit integer is not a bignum" | As above. | Neutral |
| "2^64 is a positive bignum" | As above. | Neutral |
| "-1 is major type 1" | As above. | Neutral |
| "-1000" | As above. | Neutral |
| "-2^64 is not a bignum" | As above. | Neutral |
| "-2^64 - 1 is a negative bignum" | As above. | Neutral |
| "0.0 is a half float" | As above. | Neutral |
| "-0.0 keeps its sign" | As above. | Neutral |
| "1.5 is a half float" | As above. | Neutral |
| "65504.0 is the largest half float" | As above. | Neutral |
| "the smallest half subnormal" | As above. | Neutral |
| "the smallest normal half float" | As above. | Neutral |
| "the largest half subnormal" | As above. | Neutral |
| "2^-25 is below every half float, so a single" | As above. | Neutral |
| "65520.0 rounds to infinity as a half, so a single" | As above. | Neutral |
| "the smallest single subnormal" | As above. | Neutral |
| "2^-150 is below every single float, so a double" | As above. | Neutral |
| "100000.0 is a single float" | As above. | Neutral |
| "1.1 needs a double" | As above. | Neutral |
| "infinity is a half float" | As above. | Neutral |
| "every NaN is one encoding" | As above. | Neutral |
| "false" | As above. | Neutral |
| "null" | As above. | Neutral |
| "text is major type 3" | As above. | Neutral |
| "bytes are major type 2" | As above. | Neutral |
| "arrays nest" | As above. | Neutral |
| "a tag" | As above. | Neutral |
| "map keys are sorted by their encoding, whatever order they are given in" | As above. | Neutral |
| "a negative tag has no encoding" | As above. | Neutral |
| "a map that repeats a key has no encoding" | As above. | Neutral |
| "decoding an encoding gives back its value" | As above. | Neutral |
| "-0.0 keeps its sign through decoding" | As above. | Neutral |
| "a NaN decodes to a NaN" | As above. | Neutral |
| "a list is found only when every item decodes" | As above. | Neutral |
| "an integer is found only when it fits an int" | As above. | Neutral |

## Processes

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a program that fills standard error before it reads its input does not deadlock" | The test covers stage0's process and coprocess functions. stage1 runs programs and the solver through the standard library's `processes`, whose tests belong to the standard library. | Neutral |
| "a program that exits without reading its input does not end this process by SIGPIPE" | As above. | Neutral |
| "a process that has run a program can still fork" | As above. | Neutral |
| "a coprocess answers each text up to the line that ends its answer" | As above. | Neutral |
| "a coprocess that exits before its answer ends gives what it wrote" | As above. | Neutral |
| "a coprocess that writes before it has read its whole input does not deadlock" | As above. | Neutral |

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

## Command-line interface

| stage0 test | Divergence | Verdict |
|---|---|---|
| "--no-server before the command is read as an option of the command" | stage1 has no background process: every command runs in its own process, recomputes everything, and holds no database for another command to take, stop, or report. | Regression |
| "a synchronization reports a file written in a watched directory and no skipped directory, or asks for a rescan where events can arrive late" | As above. | Regression |
| "a watcher reports that its cookie directory was removed" | As above. | Regression |
| "a second process reports that the project's database is open elsewhere" | As above. | Regression |
| "a command takes the project's database from a background process of another build" | As above. | Regression |
| "stop ends the background process of another build" | As above. | Regression |
| "stop leaves the background processes of other projects running, and --all ends them" | As above. | Regression |
| "status lists the package databases that the background processes hold" | As above. | Regression |
| "stop outside any project asks for --all, and exits with 2" | As above. | Regression |
| "a background process that stops leaves none of its files in the cache" | As above. | Regression |
| "a command outside any project runs without a background process" | As above. | Regression |
| "help and usage errors inside a project start no background process" | As above. | Regression |
| "--no-server after -- is an argument of the program" | As above. | Regression |
| "a background process whose project is deleted ends, and does not make the project again" | As above. | Regression |
| "a background process that has answered a command removes the files of an ended one" | As above. | Regression |
| "a background process does its periodic work while its project keeps changing" | As above. | Regression |
| "a background process sees an edit to a path package, outside the directory it watches" | As above. | Regression |
| "TRUSS_DATABASE_COUNTS=1 writes the database's work during the command, by stage" | As above. | Regression |
| "a second release build of an unchanged package computes no body, proof obligations, or code" | As above. | Regression |
| "a command line is parsed and run as the client would run it" | As above. | Regression |
| "the help lists clean and lsp" | stage1 keeps no cache directory, so its driver has no `clean` command and no check of who can write the cache. | Regression |
| "clean --help shows the cache directory and deletes nothing" | As above. | Regression |
| "clean ends the background processes and deletes the cache directory" | As above. | Regression |
| "a command refuses a cache that other users can write, and exits with 2" | As above. | Regression |
| "lsp --help shows the command's help" | stage1 has no language server: its driver has no `lsp` command, reads no JSON-RPC, and checks no open file in place of the file on disk. | Regression |
| "an open file of a path package is checked in place of the file on disk" | As above. | Regression |
| "JSON with escapes and a surrogate pair is read" | As above. | Regression |
| "a position counts UTF-16 code units, and an offset is its inverse" | As above. | Regression |
| "an open file's text is checked in place of the file on disk" | As above. | Regression |
| "the server answers initialize, an unsupported request, and shutdown" | As above. | Regression |
| "an open file's check is published, and cleared once it is closed" | As above. | Regression |
| "show finds a definition of a package with an owner by its full path" | stage1's driver has no `show` command, so nothing lists a definition, a type's methods and impls, or a module. | Regression |
| "show lists the public definitions of a package with an owner" | As above. | Regression |
| "show finds a public definition of another package where the directory has no valid package" | As above. | Regression |
| "a function's signature is its text without its body" | As above. | Regression |
| "a type is shown with its methods" | As above. | Regression |
| "a standard library type is shown with its file" | As above. | Regression |
| "a type is shown with an impl that names it by its module's path" | As above. | Regression |
| "a type is shown without the impls of another module's type of the same name" | As above. | Regression |
| "a built-in type is shown by its name with its methods and its impls" | As above. | Regression |
| "a dependency's type is shown with its impls of public traits only" | As above. | Regression |
| "a dependency's opaque type is shown with its derives and without its representation" | As above. | Regression |
| "a dependency's module is shown with its law proofs and without its tests" | As above. | Regression |
| "a built-in type is shown with an impl that the project writes for it" | As above. | Regression |
| "a prelude type and a prelude trait are shown by their names" | As above. | Regression |
| "a method written in an impl is shown through the implementing type" | As above. | Regression |
| "a method of `List` is shown through `List` and through `Array`" | As above. | Regression |
| "methods are shown by their exact name" | As above. | Regression |
| "a type is shown with its methods and its impls" | As above. | Regression |
| "a module is shown without repeating the methods written in its traits and impls" | As above. | Regression |
| "a trait's method is shown through a type that implements the trait" | As above. | Regression |
| "a derived trait's method is shown through the type that derives it" | As above. | Regression |
| "a missing member is reported with the type's listing" | As above. | Regression |
| "a built-in type that no definition names is shown as having nothing to show" | As above. | Regression |
| "renaming a function rewrites every reference in the package" | stage1's driver has no `rename` command. | Regression |
| "a rename that would cause a diagnostic changes nothing" | As above. | Regression |
| "renaming a module moves its files and rewrites its uses and full paths" | As above. | Regression |
| "renaming a module reached through its parent's import rewrites the names after the import" | As above. | Regression |
| "renaming a module writes the full path of a submodule reached through its import" | As above. | Regression |
| "renaming in a package with an owner rewrites a full path into it" | As above. | Regression |
| "renaming a module of a package with an owner rewrites its uses and full paths" | As above. | Regression |
| "renaming a method rewrites its calls" | As above. | Regression |
| "renaming a member constant rewrites its uses" | As above. | Regression |
| "a method is renamed by a suffix of its path" | As above. | Regression |
| "a new name with a full path is checked against the renamed definition's module" | As above. | Regression |
| "a suffix that names two definitions renames neither" | As above. | Regression |
| "a position's line and column count characters, as diagnostics do" | As above. | Regression |
| "explaining a name gives its meaning and the signature it refers to" | stage1's driver has no `explain`, `dependents`, `dependencies`, or `hole` command, so nothing answers what a name means, what reads a definition, or what a hole must be. | Regression |
| "explaining a definition's declared name gives the definition" | As above. | Regression |
| "explaining a method call's callee gives the method" | As above. | Regression |
| "explaining a variable where it is bound gives its type" | As above. | Regression |
| "dependents say which definitions read a definition's interface, and which its contract" | As above. | Regression |
| "dependencies list the parts of other definitions that a definition reads" | As above. | Regression |
| "a mut self method's dependents are found by its name without the receiver" | As above. | Regression |
| "a definition is found by its full path and by every suffix of its path" | As above. | Regression |
| "a suffix that ends inside a name finds nothing" | As above. | Regression |
| "a built-in type has no definition whose dependents could be listed" | As above. | Regression |
| "a name that is not a path is refused" | As above. | Regression |
| "a method of an impl is found through the implementing type" | As above. | Regression |
| "a hole has the type it must have and the names in scope with theirs" | As above. | Regression |
| "a hole whose type nothing fixes, such as one interpolated, is not decided yet" | As above. | Regression |
| "adding a package writes its entry, and a line for it and for each package it brings" | stage1's driver has no `add`, `upgrade`, or `publish` command, and reads no registry, store, or lock file. | Regression |
| "a package is added at the version it was published with, and nothing newer" | As above. | Regression |
| "a package is added at the version written after @" | As above. | Regression |
| "a package the registry does not hold is not added, and the manifest is left as it was" | As above. | Regression |
| "a dependency with no line in the lock file is reported once, by the lock file" | As above. | Regression |
| "registry packages that depend on each other in a cycle are a problem, and none is built" | As above. | Regression |
| "a project's package and a registry package that depend on each other form a cycle" | As above. | Regression |
| "a lock file that is not the one the manifests give is a problem" | As above. | Regression |
| "a line that no package uses is a problem" | As above. | Regression |
| "files in the registry that do not have the lock file's hash are not used" | As above. | Regression |
| "a package that is not in the store cannot be had without a registry" | As above. | Regression |
| "a project's package takes the place of the registry's package of its name" | As above. | Regression |
| "a registry package that does not check with this toolchain is a problem that names it" | As above. | Regression |
| "upgrading moves a package to its newest version and says so" | As above. | Regression |
| "upgrading a package that is at its newest version changes nothing" | As above. | Regression |
| "an upgrade says which signatures the project reads change, and which code breaks" | As above. | Regression |
| "an upgrade says which packages would hold a capability they did not" | As above. | Regression |
| "a package is published at the version it is given, and holds its files" | As above. | Regression |
| "a version that is not three numbers is not published" | As above. | Regression |
| "a version whose first number is not the one at the end of the name is not published" | As above. | Regression |
| "the name suggested for the next major version replaces the number at the end of the name" | As above. | Regression |
| "a release needs a version higher than the newest release's" | As above. | Regression |
| "a package with no owner in its name is not published" | As above. | Regression |
| "a package with an error is not published" | As above. | Regression |
| "a package with a todo or an echo is not published, and each is listed" | As above. | Regression |
| "a package whose test fails is not published" | As above. | Regression |
| "a package whose tests pass is published" | As above. | Regression |
| "a package is published with the versions of the packages its code uses" | As above. | Regression |
| "a published package is used by another project, with its dependencies at publication" | As above. | Regression |
| "a dependency that only a package's tests use is left out of its published lock file" | As above. | Regression |
| "a package that depends on one of its project's that is not published is refused" | As above. | Regression |
| "a name that is not a package's makes nothing" | stage1's driver has no `new` or `install` command. | Regression |
| "a new package with an owner is made in a directory named without it" | As above. | Regression |
| "a new package checks cleanly" | As above. | Regression |
| "install builds the package's program into --root/bin and runs it" | As above. | Regression |
| "a path is shown relative to the directory it is read from" | stage1 shows every file by its path from the project's root, so it has no path relative to the working directory to show. | Neutral |
| "build refuses a program that can reach a hole in a proof" | stage1 refuses a release build only where `main`'s code reaches a `todo`, an `echo`, or a type defined as todo. A `todo` in a proof, a contract, a theorem, a law's proof, or the body of a function that a proof relies on leaves the proof unfinished, and stage1 builds the program anyway. | Regression |
| "build refuses a program that can reach a hole in a contract" | As above. | Regression |
| "build refuses a program whose proof relies on a theorem that relies on a hole" | As above. | Regression |
| "build refuses a program whose proof relies on a function whose body is a todo" | As above. | Regression |
| "build refuses a program that gives generic code an impl whose law proof is a hole" | As above. | Regression |
| "build refuses a program that gives generic code an unfinished impl of a trait with a law" | As above. | Regression |
| "a hole blocks the tests that can reach it, and only those" | stage1 lists no holes, so nothing says which tests and which `main` a hole blocks, and the type that a hole must have. | Regression |
| "a hole in a capability's method blocks the tests and main that call the method" | As above. | Regression |
| "a hole in a theorem that main's proofs rely on blocks main" | As above. | Regression |
| "a hole blocks a test that also reaches a type defined as todo" | As above. | Regression |
| "a hole blocks the tests that can reach it while other code has errors" | As above. | Regression |
| "a type defined as todo is a hole" | As above. | Regression |
| "a type defined as todo blocks main and the tests that reach it, and only those" | As above. | Regression |
| "a file narrows the tests to those defined in it" | stage1's `test` command matches each path it is given against the file's path from the project's root, so a path written from elsewhere, such as an absolute path, selects no test. | Regression |
| "the file-system root as a path keeps every test" | As above: `/` is no prefix of any path from the project's root, so it selects no test. | Regression |
| "the status line is cut by characters, never inside one" | stage1's status line hands its text to the terminal whole and cuts nothing to the terminal's width, so a status longer than the terminal wraps, and erasing it with `\r` leaves its first rows on the screen. | Regression |

## Commands of the driver

These stage0 tests run a command of the compiler and read what it prints or
the status it exits with. stage1's driver has the command, but the probes
cannot run it: AGENTS.md keeps the stage1 driver from being built for
routine testing, and the driver writes to the console, which a test cannot
capture in its own process. The behavior is tested where it has a function
of its own, as listed in the other suites; the command around it is not.

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a diagnostic and a failed test name a file the same way from any working directory" | The test runs the driver and reads its output or exit status. | Neutral |
| "a dependency nothing uses is a warning" | As above. | Neutral |
| "check proves, and reports each unproven obligation" | As above. | Neutral |
| "check --skip-proofs skips proving" | As above. | Neutral |
| "test --skip-proofs skips proving and runs tests" | As above. | Neutral |
| "build --dev builds with the development profile without a dSYM bundle" | As above. | Neutral |
| "build --dev --skip-proofs skips proving and builds" | As above. | Neutral |
| "test runs no test while a proof fails" | As above. | Neutral |
| "run runs no program while a proof fails" | As above. | Neutral |
| "test runs the tests of a proof left todo, and stops one at the operation it covers" | As above. | Neutral |
| "check does not prove code that has a type error" | As above. | Neutral |
| "check proves code whose only diagnostics are warnings" | As above. | Neutral |
| "printing erases the status line first, and a terminal alone shows one" | As above. | Neutral |
| "a timed command leaves each stage's last status and duration when the next one begins" | As above. | Neutral |
| "a timed command leaves no stage on a standard error that is no terminal, or with JSON" | As above. | Neutral |
| "truss test shows the echo output of a passing test" | As above. | Neutral |
| "truss test shows a failed test's output, and --json gives each test's output" | As above. | Neutral |
| "check separates its diagnostics and its summary with blank lines, uncolored" | As above. | Neutral |
| "check colors the severities and their counts when its output is colored" | As above. | Neutral |

## Type inference

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a Float32 literal is rounded once, from its decimal" | stage1 rounds a `Float32` literal through `Float64`, so a literal halfway between two `Float32` values can round to the wrong one. | Regression |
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
| "a call to a function whose parameter type is unknown reports nothing" | stage1 stops with a compiler bug in inference instead of reporting the error. | Regression |
| "a capability parameter takes no written type argument" | As above. | Regression |
| "a variant that its type does not have is one error" | As above. | Regression |
| "explicit type arguments give exactly the function's own" | As above. | Regression |
| "a call to a function whose signature fails a check reports nothing" | stage1 checks a call of a function whose signature has an error, and reports a mismatch at the call besides the error in the signature. | Regression |
| "the body of an impl's method whose signature is not its trait's is not checked" | As above: stage1 checks the method's body against its wrong signature and reports errors there. | Regression |
| "a constant of another type is not a type argument in an expression" | stage1 reports `types.cannot_infer` besides the mismatch of the constant. | Regression |
| "a constant whose value calls a function is one error as a type argument" | stage1 also reports `types.cannot_infer` at the type argument. | Regression |
| "a goal whose output cannot be inferred reports no later failure" | stage1 reports `types.unknown_member` before `types.cannot_infer`, in the other order. | Neutral |
| "a local used as two types is one error, at the second use" | stage1 reports a mismatch at every later use. | Regression |
| "a lending method lends a place in each branch, and a diverging branch lends nothing" | stage1 rejects the lend of a diverging branch with `types.lent_value`. | Regression |
| "an `own` loop over an `IntoCursor` impl whose `Cursor` is no cursor reports only the impl" | stage1 also reports `types.not_iterable` at the loop. | Regression |
| "an associated type in a cost operand that two traits declare is ambiguous" | stage1 reports the ambiguity twice at the same operand. | Regression |
| "an operator chooses the impl by both operands" | stage1's core form holds no call at the operator's node, so the impl that both operands choose is not recorded there. | Regression |
| "an ordering on Self in a trait's law is its compare" | stage1's core form of `<` on `Self` calls another method than the trait's `compare`. | Regression |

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
| "a law is not proven through a generic function that assumes its bound's laws" | As above. | Regression |
| "a law is not proven through a generic impl that assumes its bound's laws" | As above. | Regression |
| "a law proof that assumes laws proven from its own law is an error" | As above. | Regression |
| "a lambda whose body may not return gives no fact where it is not called" | stage1 learns the contract of a call that may not return, and proves the assertion that stage0 reports. | Regression |
| "a specification learns nothing from a function that never returns" | As above. | Regression |
| "a specification learns nothing from a function value that may abort" | As above. | Regression |
| "a specification learns nothing from a result past the allocation limit" | As above. | Regression |
| "a specification-only function learns nothing from a function that may abort" | As above. | Regression |
| "a var changed through a field passed mut must meet its invariant" | stage1 does not check a type's invariant after a field of a `var` is changed through a `mut` argument. | Regression |
| "an ensures that an early return breaks is reported at the `?` that returns" | stage1 reports the failed `ensures` without citing the clause. | Regression |
| "an ensures that the `else` of a `let ... else` breaks is reported at its `return`" | stage1 also reports a failure at the binding, and cites no clause. | Regression |
| "concurrent early exits preserve invariants of disjoint fields and allow sibling races" | stage1 reports the `ensures` at two returns where stage0 reports it at one. | Regression |
| "a loop's cost with a condition counts the loop only where the condition holds" | stage1 reports the loop's cost twice at the same loop, each time after the solver reaches its step limit. | Regression |
| "a template check whose code has errors is not run" | stage1 runs a template check whose code has errors. | Regression |
| "a constant whose evaluation uses too much CPU time is an error of its own check, and is evaluated again on the next check" | stage1 stops with the compiler bug "a value written out while compiling has bytes left over". | Regression |
| "derived methods of constant-time fields are constant time and allocate nothing" | stage1 reports `patterns.unreachable_arm` in the derived methods of a recursive type. | Regression |
| "recursive functions over a recursive type without bounded scalars prove" | As above. | Regression |
| "the derived laws of a type that holds itself in a field are proven from that field's validity" | As above. | Regression |
| "lending from inside `concurrent` or `provide mut` forgets concurrent and provided mutations" | stage1 rejects the lend with `types.lent_value` before the prover runs. | Regression |

## Ownership

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a view of a `match` binding of a parameter can be returned" | stage1 takes a view of a binding of a parameter's part for a view of a temporary, and rejects returning it with `ownership.view_escapes`. | Regression |
| "a view of an `is` binding of a parameter can be returned" | As above. | Regression |
| "a view of a loop variable over a parameter can be returned" | As above. | Regression |
| "a method returns a wrapper of views of its places" | As above. | Regression |
| "a lending method can lend from a `return` inside a loop" | As above. | Regression |
| "a view of a `match` binding of a local cannot be returned" | stage1 reports a second escape, at another node. | Regression |
| "a lambda that captures a loop variable can be passed with a `mut` parameter whose functions take another number of inputs" | stage1 rejects storing the capturing lambda in the `mut` parameter with `ownership.view_escapes`. | Regression |
| "a loop over a call's view, such as `keys()`, views each element" | stage1 reports a plain mismatch of `String` and `view String`, without saying that the loop variable holds a view where an owned value is expected. | Regression |
| "a view that a call returns is not passed `own`" | stage1 reports a plain mismatch, without the advice to copy the value with `copy()`. | Regression |
| "a view that a call returns is not passed `mut`" | stage1 reports `types.wrong_mode` twice at the same argument. | Regression |
| "a view of a `mut` parameter stored in another `mut` parameter escapes, with no fix" | stage1 advises taking the stored part as a type such as `view List`, where stage0 advises taking it as a view parameter of its own. | Regression |
| "an associated type that grows a type reaches the recursion limit" | stage1 reports no `types.recursion_limit`. | Regression |
| "find_character, find_byte, push_byte, and ASCII byte methods prove without Panic" | stage1 takes a view of a binding of a parameter's part for a view of a temporary, and rejects returning it with `ownership.view_escapes`. | Regression |
| "starts_with, ends_with, strip_prefix, and strip_suffix expose boundaries and models" | As above. | Regression |
| "substring and split_at preserve boundaries and models for find" | As above. | Regression |

## Code generation

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a build checks each primitive operation that could fail, and evaluates no requires clause" | stage1 numbers a program's tests in the order they are written, and stage0 in the order of their names, so the records the test expects come under other numbers. | Neutral |
| "a test that reaches a constant whose evaluation reaches a todo is incomplete, and the others run" | As above. | Neutral |
| "a region nested in another reaches the enclosing function's locals through it, by address where the inner region writes them and by value where it only reads them" | stage1 numbers the outlined function's parameters after the enclosing function's locals, so the C text the test expects, such as `_NestedBody_0(int32_t l0, ...)`, names other locals. | Neutral |
| "a shared record that a region only reads arrives as a restrict pointer, not as a copy" | As above. | Neutral |
| "an outlined function's own local goes with it, a shared local it only reads arrives by value, and one it writes arrives as a restrict pointer" | As above. | Neutral |
| "a test that reaches a type defined as todo is incomplete, and the others run" | stage1 stops with the compiler bug "todo type" when it lowers a type defined as `todo`. | Regression |
| "build refuses a program whose main can reach a type defined as todo" | As above. | Regression |
| "build refuses a todo that main reaches beside a type defined as todo" | As above. | Regression |
| "a call of a function value in a copy that assumes its condition is unreachable" | stage1 does not compile a copy of the callee that assumes its condition, so the code a caller without `Panic` runs still panics. | Regression |
| "a caller without `Panic` calls a copy of a callee with a condition on values that panics nowhere" | As above. | Regression |
| "a release unit puts each call on the line of the Truss call" | stage1's release unit puts a call's `#line` on the line of the enclosing function, not the line of the Truss call. | Regression |
| "moving a definition changes only the line numbers of its release unit" | As above. | Regression |
| "every C line of an allocating assignment is on the line of its Truss call" | stage1 puts the allocation of an allocating assignment on the line before the Truss call's. | Regression |
| "a caller of a lending method receives a pointer, with no lend record and no zeroed declaration" | stage1 rejects the lending method with `types.lent_value`. | Regression |
| "a call of a lending method that never lends compiles, and the code after it is unreachable" | As above. | Regression |
| "a program whose capability method lends is not built yet" | stage1 stops with the compiler bug "capability method current cannot lend" instead of refusing the build. | Regression |
| "a panic prints the site of each call that led to it" | stage1 names a standard library file in a panic's call chain by its absolute path, and stage0 by its path from the repository's root. | Neutral |
| "a program waits for the signals it is sent" | stage1's program ends with the signal it is sent instead of waiting for it. | Regression |
| "Shared's operations need Tasks except directly in a method of a capability's impl, and its value must be Storable" | stage1 reports only the unmet `Storable` bound, and not the uses of `Tasks` outside a method of a capability's impl. | Regression |
| "the modules' tests build" | stage1 rejects the standard library's module tests with `types.not_a_value` at methods with type arguments, and with `types.lent_value`. | Regression |
| "branches use the enclosing capabilities and bind lets for the code after the block" | stage1's program runs out of memory. | Regression |
| "on threads, a task that leaves its thread in a coroutine resumes with any number of threads" | stage1 rejects the `provide` of `SeededTasks` with `capabilities.not_an_implementation`. | Regression |
| "build ignores an unreached todo in an impl of a trait without laws" | stage1 refuses no `todo` of the program, not even the one that `main` reaches through the impl. | Regression |
| "functions of one name in modules `a.b`, `a__b`, and `my-dir` build apart" | stage1 names a module by a path of identifiers, and `my-dir` is not one, so the probe cannot name the module. | Neutral |

## MIR

| stage0 test | Divergence | Verdict |
|---|---|---|
| "an integer's inherited `max` calls that integer's `compare` and no other type's" | stage1's MIR of the inherited `max` records no calls of `compare` or `equal`. | Regression |

## Resolution

| stage0 test | Divergence | Verdict |
|---|---|---|
| "a file with a syntax error reports no unused import" | stage1 reports `resolve.unused_import` in a file whose syntax error hides the import's use. | Regression |
| "an import used only in a part the parser could not read is not unused" | As above. | Regression |
