::::::: hero
:::::: hero-lead
<p class="eyebrow">The Strat programming language</p>

# Verify the signature. Trust the code.

Strat is a statically verified, native programming language with no garbage
collector and no lifetime annotations. Its compiler proves contracts,
invariants, effects, and cost bounds against each signature in isolation, and
it re-checks only the definitions an edit invalidates.

[Get started](#get-started){.button} [Read the guide](/guide.html){.button .secondary}
::::::

:::::: hero-demo
::::: {.tabset .hero-tabs label="Midpoint example"}
:::: {.tab-panel #hero-rejected}
### Rejected

::: {.file .file-rejected file="main.strat" status="Rejected"}
``` {.strat .rejected}
fn midpoint(low: Int32, high: Int32) -> Int32 {
  (low + high) / 2
}
```
:::

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[prover.overflow]</span>: possible arithmetic overflow in `low + high` for `Int32`; check with `if` or use a checked operation</span>
<span class="gutter"> --&gt;</span> main.strat:2:4
<span class="gutter">  |</span>
<span class="gutter">2 |</span>   (low + high) / 2
<span class="gutter">  |</span>    <span class="caret">^^^^^^^^^^</span></code></pre>

<p class="demo-note">This overflow broke the JDK's binary search, <a href="https://research.google/blog/extra-extra-read-all-about-it-nearly-all-binary-searches-and-mergesorts-are-broken/">as Joshua Bloch wrote in 2006</a>. Strat rejects it before the program runs.</p>
::::

:::: {.tab-panel #hero-verified}
### Verified

::: {.file .file-verified file="main.strat" status="Proven"}
```strat
fn midpoint(low: Int32, high: Int32) -> Int32
  requires 0 <= low && low <= high
  ensures low <= result && result <= high
  cost time O(1)
  cost allocations == 0
{
  low + (high - low) / 2
}

test "midpoint handles the upper half of Int32" {
  assert midpoint(1_500_000_000, high: 2_000_000_000) == 1_750_000_000
}
```
:::

<pre class="terminal"><code><span class="prompt">strat test</span>
<span class="pass">pass</span> midpoint.test "midpoint handles the upper half of Int32"
<span class="pass">1 passed</span>, 0 failed · contracts, termination, and cost bounds proven</code></pre>

<p class="demo-note">One signature rules out overflow, proves the result lies in range, bounds running time to O(1), and guarantees zero heap allocations.</p>
::::
:::::
::::::
:::::::

::::: pillars
:::: pillar
<p class="pillar-label">Native, no GC, no lifetimes</p>

Compiles through C to native binaries. Single ownership, `view` borrows, and
call-site `mut` and `own` eliminate use-after-free and data races without
lifetime annotations.
::::

:::: pillar
<p class="pillar-label">Signature-isolated proofs</p>

Z3 verifies overflow, bounds, invariants, contracts, termination, and `cost`
clauses against each signature alone. Callers never depend on a callee's body.
::::

:::: pillar
<p class="pillar-label">Explicit capabilities</p>

Every effect lives in `uses`. Tests substitute in-memory fakes with `provide`,
and each manifest fences the exact capabilities a dependency may use.
::::

:::: pillar
<p class="pillar-label">O(change) database</p>

Parses, interfaces, MIR, proofs, and deterministic test results live in one
code database shared across checkouts, keeping edits fast at scale.
::::
:::::

::: {#why .thesis}
## Fast models move the bottleneck

When models write code in seconds, engineering time moves to the work after
the writing: catching bugs, reviewing changes, managing memory and concurrency,
running tests, rebuilding, and securing dependencies. Strat puts the full
contract in the signature and verifies every change incrementally, so humans
and agents can ship reliable software at full speed.
[Read the goals](https://github.com/skylerberg/strat/blob/main/GOALS.md).

<ol class="bottlenecks">
<li><a href="#bugs"><span>01</span><strong>Bugs</strong><em>Rejected before the program runs</em></a></li>
<li><a href="#signatures"><span>02</span><strong>Signatures</strong><em>Contracts, invariants, and cost bounds</em></a></li>
<li><a href="#ownership"><span>03</span><strong>Ownership</strong><em>Native speed and race-free concurrency</em></a></li>
<li><a href="#tests"><span>04</span><strong>Tests</strong><em>Deterministic, in-memory, and cached</em></a></li>
<li><a href="#builds"><span>05</span><strong>Builds</strong><em>Incremental checks in O(change)</em></a></li>
<li><a href="#security"><span>06</span><strong>Security</strong><em>Fenced dependencies and safe boundaries</em></a></li>
</ol>
:::

:::::: {#bugs .feature .stacked}
::::: feature-text
<p class="kicker"><span>01</span> Bugs</p>

## Rejected before the program runs

`strat check` proves that no integer overflows, no index is out of bounds, no
type invariant breaks, no value is used after a move, no concurrent branches
race, every call meets its callee's precondition, and every function
terminates. Each program below is one that `strat check` rejects.

Verification is gradual when you want speed over proof: add `uses Panic` to
defer bounds and overflow proofs while prototyping, and the signature still
records every possible crash explicitly.
:::::

::::: {.tabset .gallery label="Programs that strat check rejects"}
:::: {.tab-panel .case #bug-bounds}
### Out of bounds

``` {.strat .rejected}
fn last(values: List[Int64]) -> Int64
  requires !values.is_empty()
{
  values[values.length()]
}
```

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[prover.out_of_bounds]</span>: index `values[values.length()]` may be out of bounds; always fails when reached; check bounds with `if` or use `get`</span>
<span class="gutter"> --&gt;</span> main.strat:4:3
<span class="gutter">  |</span>
<span class="gutter">4 |</span>   values[values.length()]
<span class="gutter">  |</span>   <span class="caret">^^^^^^^^^^^^^^^^^^^^^^^</span></code></pre>
::::

:::: {.tab-panel .case #bug-invariant}
### Broken invariant

``` {.strat .rejected}
type Percent(value: UInt8)
  invariant value <= 100

fn discount(rate: UInt8) -> Percent {
  Percent(rate)
}
```

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[prover.invariant]</span>: invariant of `Percent` may not hold for constructed value</span>
<span class="gutter"> --&gt;</span> main.strat:5:3
<span class="gutter">  |</span>
<span class="gutter">5 |</span>   Percent(rate)
<span class="gutter">  |</span>   <span class="caret">^^^^^^^^^^^^^</span></code></pre>
::::

:::: {.tab-panel .case #bug-requires}
### Unmet precondition

``` {.strat .rejected}
fn average(total: UInt64, count: UInt64) -> UInt64
  requires count > 0
{
  total / count
}

fn mean_score(total: UInt64, players: UInt64) -> UInt64 {
  average(total, count: players)
}
```

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[prover.requires]</span>: precondition `count > 0` may not hold for this call to `average`</span>
<span class="gutter"> --&gt;</span> main.strat:8:3
<span class="gutter">  |</span>
<span class="gutter">8 |</span>   average(total, count: players)
<span class="gutter">  |</span>   <span class="caret">^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^</span></code></pre>
::::

:::: {.tab-panel .case #bug-move}
### Use after move

``` {.strat .rejected}
fn record(log: mut List[String], entry: own String) -> UInt64 {
  mut log.push(own entry)
  entry.length()
}
```

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[ownership.use_after_move]</span>: use of moved value `entry`</span>
<span class="gutter"> --&gt;</span> main.strat:3:3
<span class="gutter">  |</span>
<span class="gutter">3 |</span>   entry.length()
<span class="gutter">  |</span>   <span class="caret">^^^^^</span>
<span class="message"><span class="note">note</span>: value moved here</span>
<span class="gutter"> --&gt;</span> main.strat:2:20
<span class="gutter">  |</span>
<span class="gutter">2 |</span>   mut log.push(own entry)
<span class="gutter">  |</span>                    <span class="secondary">-----</span></code></pre>
::::

:::: {.tab-panel .case #bug-race}
### Data race

``` {.strat .rejected}
fn tally(counts: mut List[Int64])
  uses Tasks
{
  concurrent {
    mut counts.push(1)
    mut counts.push(2)
  }
}
```

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[ownership.data_race]</span>: data race on `counts` in `concurrent` block; mutated in one branch and accessed in another</span>
<span class="gutter"> --&gt;</span> main.strat:5:9
<span class="gutter">  |</span>
<span class="gutter">5 |</span>     mut counts.push(1)
<span class="gutter">  |</span>         <span class="caret">^^^^^^</span></code></pre>
::::

:::: {.tab-panel .case #bug-effect}
### Undeclared effect

``` {.strat .rejected}
fn greeting(name: String) -> String {
  Console.print_line("greeting ${name}")
  "Hello, ${name}"
}
```

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[capabilities.not_available]</span>: this call uses `Console`, which is not available here; add `uses Console`, or `provide` an implementation</span>
<span class="gutter"> --&gt;</span> main.strat:2:3
<span class="gutter">  |</span>
<span class="gutter">2 |</span>   Console.print_line("greeting ${name}")
<span class="gutter">  |</span>   <span class="caret">^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^</span></code></pre>
::::
:::::
::::::

::::::: {#signatures .feature}
:::::: feature-text
<p class="kicker"><span>02</span> Signatures</p>

## Review the signature, not the body

A signature states a function's types, effects, contract, and resource bounds,
and `strat check` proves the body against it. Callers rely on the signature
alone, so editing a body never breaks a caller, and two agents editing
different bodies cannot break each other's proofs.

- `requires` is proven at every call site; `ensures` is proven at every return.
- `cost time O(...)` and `cost allocations == 0` check complexity and heap
  allocations statically.
- Type `invariant` clauses hold at zero run-time cost in verified code, and
  derived JSON and binary decoders check them automatically on untrusted input.
::::::

:::::: feature-demo
::::: {.tabset .code-tabs label="Signature verification examples"}
:::: {.tab-panel #sig-contracts}
### Contracts and cost bounds

::: {.file .file-verified file="largest.strat" status="Proven"}
```strat
fn largest(values: List[Int64]) -> Int64
  requires !values.is_empty()
  ensures forall index in 0..values.length() => values[index] <= result
  cost time O(values.length())
  cost allocations == 0
{
  var best = values[0]
  for index in 0..values.length()
    invariant forall earlier in 0..index => values[earlier] <= best
  {
    if values[index] > best {
      best = values[index]
    }
  }
  best
}

test "largest finds the maximum" {
  assert largest([3, 9, 4]) == 9
}
```
:::
::::

:::: {.tab-panel #sig-invariants}
### Invariants at the boundary

::: {.file .file-verified file="account.strat" status="Proven"}
```strat
use standard.json
use standard.serialization

type Account(owner: String, balance: Int64)
  invariant balance >= 0
  derives Equal, serialization.Serialize, serialization.Deserialize

test "derived decoders reject invalid input" {
  let account = Account(owner: "Ada", balance: 10)
  let roundtrip: Result[Account, json.Error] = json.decode(json.encode(account))
  assert roundtrip == Ok(own account)

  let overdrawn: Result[Account, json.Error] = json.decode(
    """{"owner": "Ada", "balance": -5}""",
  )
  assert overdrawn.is_err()
}
```
:::
::::
:::::
::::::
:::::::

::::::: {#ownership .feature .flip}
:::::: feature-text
<p class="kicker"><span>03</span> Ownership &amp; Concurrency</p>

## Native speed, without GC or lifetimes

Every value has a single owner and is freed deterministically at scope exit.
Call sites repeat parameter modes—`items` for a read-only `view`, `mut items`
for exclusive in-place mutation, and `own items` for a move—so hidden copies
and surprise mutations cannot exist.

`concurrent` blocks run branches in parallel and enforce the exact same
ownership rules to prevent data races. An early `?` or `return` cancels sibling
tasks and waits for them to stop, and `tasks.SeededTasks` runs concurrent tests
deterministically from a seed.
::::::

:::::: feature-demo
::::: {.tabset .code-tabs label="Ownership and concurrency examples"}
:::: {.tab-panel #own-views}
### Views and modes

::: {.file .file-verified file="slices.strat" status="Proven"}
```strat
fn tail(items: List[Int64]) -> view List[Int64]
  requires !items.is_empty()
{
  items[1..]
}

fn clamp_negative(numbers: mut List[Int64]) {
  for number in mut numbers {
    if number < 0 {
      number = 0
    }
  }
}

test "views borrow without lifetime syntax" {
  var numbers = [3, -4, 5]
  assert tail(numbers) == [-4, 5]
  clamp_negative(mut numbers)
  assert numbers == [3, 0, 5]
}
```
:::
::::

:::: {.tab-panel #own-concurrency}
### Race-free concurrency

::: {.file .file-verified file="compare.strat" status="Proven"}
```strat
use standard.files
use standard.tasks

fn same_contents(first: String, second: String) -> Result[Bool, SystemError]
  uses Tasks, FileRead
{
  concurrent {
    let one = FileRead.read_text(files.Path.new(first))?
    let two = FileRead.read_text(files.Path.new(second))?
  }
  Ok(one == two)
}

test "concurrent reads run deterministically" uses Panic, RunForever {
  var disk = files.MemoryFiles.new()
    .with_text(files.Path.new("a.txt"), contents: "strat")
    .with_text(files.Path.new("b.txt"), contents: "strat")
  let equal = provide mut disk, tasks.SeededTasks.new(1) {
    same_contents("a.txt", second: "b.txt")
  }
  assert equal == Ok(true)
}
```
:::
::::
:::::
::::::
:::::::

:::::: {#tests .feature}
::::: feature-text
<p class="kicker"><span>04</span> Tests</p>

## Deterministic tests, cached until their code changes

A function declares every side effect in `uses`, and a function with no `uses`
clause is pure and terminating. Here `archive` may read files, write files,
print to the console, and read the clock—and nothing else.

A test supplies in-memory implementations with `provide`, running without a
disk, a network, or a wall clock. `strat test` caches every test that receives
no real capability and re-runs it only when code reachable from that test
changes. `simulation.World` extends the same model to whole systems, simulating
files, networking, processes, and clocks from a seed.
:::::

::::: feature-demo
:::: {.file .file-verified file="archive.strat" status="Proven"}
```strat
use standard.console
use standard.files
use standard.time

fn archive(name: String) -> Result[UInt64, SystemError]
  uses FileRead, FileWrite, Console, Clock
{
  let text = FileRead.read_text(files.Path.new(name))?
  FileWrite.write_text(files.Path.new("${name}.bak"), contents: text)?
  Console.print_line("${Clock.now().unix_seconds()} archived ${name}")
  Ok(text.length())
}

test "archive copies the file and logs a timestamp" {
  var disk = files.MemoryFiles.new()
    .with_text(files.Path.new("notes.txt"), contents: "hello")
  var screen = console.CapturedConsole.new()
  let clock = time.FixedClock(
    time: Instant.from_unix_nanoseconds(1_700_000_000_000_000_000),
  )
  let size = provide mut disk, mut screen, clock {
    archive("notes.txt")
  }
  assert size == Ok(5)
  assert disk.text(files.Path.new("notes.txt.bak")) == Some("hello")
  assert screen.captured_output() == "1700000000 archived notes.txt\n"
}
```
::::
:::::
::::::

:::::: {#builds .feature .flip}
::::: feature-text
<p class="kicker"><span>05</span> Builds</p>

## Checking a change costs O(change)

Strat stores parses, interfaces, checked bodies, MIR, and proofs in a SQLite
code database shared across checkouts and worktrees, alongside a content-addressed
C object cache. Because callers depend only on signatures, editing a function
body leaves every other definition's checks and proofs intact.

`strat-lint`, a linter written in Strat, and its dependencies hold 17,007
definitions. After renaming a variable in one function, `strat check` re-checks
and re-proves that single definition in 8ms and finishes in under a second.
:::::

::::: feature-demo
<pre class="terminal table"><code><span class="prompt">git diff --stat</span>
 tools/strat-lint/lints/large_type.strat | 6 +++---
 1 file changed, 3 insertions(+), 3 deletions(-)
<span class="prompt">strat check -C tools/strat-lint</span>
┌────────────────────────────────────────┬─────────────┬──────────┬──────────┐
│ step                                   │    computed │   stored │     time │
├────────────────────────────────────────┼─────────────┼──────────┼──────────┤
│ parsing                                │          <span class="computed">66</span> │      <span class="stored">522</span> │    104ms │
│ syncing code database                  │             │          │    102ms │
│ loading interfaces                     │             │          │     19ms │
│ resolving names                        │           <span class="computed">1</span> │    <span class="stored">17698</span> │     28µs │
│ storing resolutions                    │             │          │    328µs │
│ elaborating interfaces                 │           0 │    <span class="stored">17699</span> │      0µs │
│ listing unchecked definitions          │             │          │    182ms │
<span class="row-highlight">│ checking bodies                        │           <span class="computed">1</span> │    <span class="stored">17006</span> │    500µs │</span>
<span class="row-highlight">│ building MIR                           │           <span class="computed">1</span> │    <span class="stored">17006</span> │     67µs │</span>
<span class="row-highlight">│ checking ownership                     │           <span class="computed">1</span> │    <span class="stored">17006</span> │    126µs │</span>
│ storing MIR                            │             │          │     33ms │
│ loading proofs                         │             │          │    163ms │
│ grouping recursion and deciding termin │             │          │     13ms │
<span class="row-highlight">│ proving                                │           <span class="computed">1</span> │    <span class="stored">17006</span> │      8ms │</span>
│ storing proofs                         │             │          │    444µs │
└────────────────────────────────────────┴─────────────┴──────────┴──────────┘
<span class="pass">finished in 716ms</span></code></pre>
:::::
::::::

::::::: {#security .feature}
:::::: feature-text
<p class="kicker"><span>06</span> Security</p>

## Every dependency fenced, every boundary checked

A function can perform only the effects listed in its `uses` clause, so code
cannot touch the file system or network unannounced. Each `strat.toml` manifest
grants every dependency the exact capabilities it may use, and no tool widens a
grant automatically.

Compile-time validated tagged templates harden text boundaries too:
`html.Html` auto-escapes interpolations, and `regex.Regex`, `url.Url`, and
`http.Route` validate syntax during `strat check`.
::::::

:::::: feature-demo
::::: {.tabset .code-tabs label="Security examples"}
:::: {.tab-panel #sec-grants}
### Fenced dependency

::: {.file file="app/strat.toml"}
```toml
[package]
name = "app"
strat = "0.1"

[dependencies]
pretty = []
```
:::

::: {.file .file-rejected file="app/main.strat" status="Rejected"}
``` {.strat .rejected}
use pretty

fn main(arguments: List[String]) -> ExitCode
  uses Console, NetworkClient
{
  Console.print_line(pretty.indent("hello"))
  ExitCode.success
}
```
:::

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[capabilities.not_granted]</span>: package `pretty` is not granted capability `NetworkClient` required by `pretty.indent`; add "NetworkClient" to `pretty` in `strat.toml`</span>
<span class="gutter"> --&gt;</span> app/main.strat:6:22
<span class="gutter">  |</span>
<span class="gutter">6 |</span>   Console.print_line(pretty.indent("hello"))
<span class="gutter">  |</span>                      <span class="caret">^^^^^^^^^^^^^^^^^^^^^^</span></code></pre>
::::

:::: {.tab-panel #sec-templates}
### Validated templates

::: {.file .file-verified file="templates.strat" status="Proven"}
```strat
use standard.html
use standard.regex

fn greeting_page(name: own String) -> html.Html {
  html.Html"<p>Hello, ${own name}</p>"
}

test "templates validate and escape at compile time" {
  let identifier = regex.Regex"[a-z][a-z0-9_]*"
  assert identifier.is_full_match("strat_01")
  assert !identifier.is_full_match("01_bad")
  assert greeting_page("<script>").text() == "<p>Hello, &lt;script&gt;</p>"
}
```
:::
::::
:::::
::::::
:::::::

::::: {#written-in-strat .proof}
<p class="kicker"><span>Self-hosted</span> Batteries included</p>

## Strat is written in Strat

The compiler compiles itself and proves both itself and its standard library in
CI on every change. A comprehensive standard library covers networking,
cryptography, serialization, and simulation out of the box, keeping the
third-party supply chain small.

<dl class="stats">
<div><dt>180,000+</dt><dd>lines in the compiler</dd></div>
<div><dt>85,000+</dt><dd>lines in the standard library</dd></div>
<div><dt>5,900+</dt><dd>automated tests</dd></div>
<div><dt>40+</dt><dd>standard modules</dd></div>
</dl>

<div class="stdlib-grid" aria-label="Standard library domains">
<div class="stdlib-group">
<h3>Web &amp; Network</h3>
<ul><li>http</li><li>tls</li><li>network</li><li>url</li><li>html</li><li>mail</li></ul>
</div>
<div class="stdlib-group">
<h3>Data &amp; Formats</h3>
<ul><li>json</li><li>toml</li><li>csv</li><li>binary</li><li>regex</li><li>unicode</li><li>compression</li></ul>
</div>
<div class="stdlib-group">
<h3>Security &amp; Auth</h3>
<ul><li>cryptography</li><li>x509</li><li>der</li><li>jwk</li><li>jwt</li><li>password</li><li>otp</li></ul>
</div>
<div class="stdlib-group">
<h3>Concurrency &amp; Testing</h3>
<ul><li>tasks</li><li>simulation</li><li>files</li><li>processes</li><li>time</li><li>random</li></ul>
</div>
<div class="stdlib-group">
<h3>Algorithms &amp; Ops</h3>
<ul><li>collections</li><li>graph</li><li>math</li><li>log</li><li>metrics</li><li>trace</li><li>cron</li><li>uuid</li></ul>
</div>
</div>

<div class="toolchain-strip" aria-label="Built-in toolchain">
<span class="toolchain-label">Included toolchain</span>
<ul>
<li><code>strat check</code></li>
<li><code>strat test</code></li>
<li><code>strat build</code></li>
<li><code>strat-show</code></li>
<li><code>strat-lint</code></li>
<li><code>strat-format</code></li>
<li><code>strat-diff</code></li>
<li><code>strat-doc</code></li>
</ul>
</div>
:::::

:::::: {#get-started .start}
::::: start-lead
<p class="kicker"><span>Start</span> Try Strat</p>

## Get started in a minute

``` {.sh .command}
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh
```

`install.sh` downloads the latest release, verifies the archive against
`SHA256SUMS`, and installs the compiler as `~/.strat/bin/strat`. Releases ship
for Linux on x86-64 and macOS on ARM64. Programs compile with `clang` or `cc`
and prove with Z3 5.3.3.

``` {.sh .commands}
strat new hello
cd hello
strat run
```

Strat is pre-1.0. The language and its standard library still change between
releases, which ship often.

[Read the guide](/guide.html){.button} [Browse the releases](https://github.com/skylerberg/strat/releases){.button .secondary}
:::::

::::: start-preview
:::: {.file file="hello/strat.toml"}
```toml
[package]
name = "hello"
strat = "0.1"
```
::::

:::: {.file .file-verified file="hello/main.strat" status="Generated"}
```strat
fn main(arguments: List[String]) -> ExitCode
  uses Console
{
  Console.print_line("Hello, world!")
  ExitCode.success
}
```
::::
:::::
::::::
