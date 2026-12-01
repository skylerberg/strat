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

## Core forms

| stage0 test | Divergence | Verdict |
|---|---|---|
| "every derived method of a record and of a sum type satisfies the invariants" | stage0 verifies every core form against its invariants with a core lint: each expression's type agrees with its operands, each place names a declared local, and each call's arguments match its callee's parameters. stage1 has no core lint, so a malformed core form reaches the later passes undetected. | Regression |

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
