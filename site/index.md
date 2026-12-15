:::::: hero
::::: hero-lead
<p class="eyebrow">The Strat programming language</p>

# Verify the signature. Trust the code.

Strat is a statically verified, native programming language with no garbage
collector and no lifetime annotations. Its compiler proves types, ownership,
effects, invariants, and resource bounds against each signature in isolation, so
humans and models can change code fast without auditing every body.

[Get started](#get-started){.button} [Read the guide](/guide.html){.button .secondary}

<p class="hero-meta">Native via C <span>·</span> Z3 proofs <span>·</span> Self-hosted <span>·</span> Linux &amp; macOS</p>
:::::

::::: hero-demo
:::: {.file .file-verified file="account.strat" status="Proven"}
```strat
use standard.json
use standard.serialization

type Account(owner: String, balance: Int64)
  invariant balance >= 0
  derives Equal, serialization.Deserialize

type ChargeError =
  | InsufficientFunds
  derives Equal

fn charge(account: mut Account, amount: Int64) -> Result[Unit, ChargeError]
  requires amount >= 0
  ensures match result {
    Ok(_) => account.balance == old(account.balance) - amount
    Err(_) => account.balance == old(account.balance)
  }
  cost time O(1)
  cost allocations == 0
{
  if amount > account.balance {
    return Err(ChargeError.InsufficientFunds)
  }
  account.balance -= amount
  Ok(Unit)
}

test "charge and json.decode preserve the invariant" {
  var account = Account(owner: "Ada", balance: 100)
  assert charge(mut account, amount: 40) == Ok(Unit) && account.balance == 60
  let invalid: Result[Account, json.Error] = json.decode("""{"owner": "Ada", "balance": -5}""")
  assert invalid.is_err()
}
```
::::

<div class="proof-bar" aria-label="Properties proved by strat check">
<span class="proof-heading">Proved by strat check</span>
<ul>
<li>No underflow</li>
<li>Balance ≥ 0 in code &amp; JSON</li>
<li>O(1) time</li>
<li>0 heap allocations</li>
<li>Pure &amp; terminating</li>
</ul>
</div>
:::::
::::::

::::::: {#capabilities .feature}
:::::: feature-text
<p class="kicker">Capabilities</p>

## Every side effect is explicit, swappable, and fenced

Functions declare every effect in `uses`—files, networking, clocks, randomness,
concurrency, panicking, and non-termination. A function without `uses` is pure
and terminating.

Tests swap real OS capabilities for in-memory fakes with `provide`, running
concurrent I/O deterministically without disk, network, or wall clocks.
`strat test` caches every test that receives no real capability and re-runs it
only when reachable code changes. Dependencies follow the same rule: each
`strat.toml` grants exact capabilities, and no tool widens a grant
automatically.
::::::

:::::: feature-demo
::::: {.tabset .code-tabs label="Capability examples"}
:::: {.tab-panel #cap-io}
### Deterministic I/O

::: {.file .file-verified file="archive.strat" status="Proven"}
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

test "archive runs in memory and caches until its code changes" {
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
:::
::::

:::: {.tab-panel #cap-concurrency}
### Concurrent tasks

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

test "concurrent reads schedule deterministically from a seed" uses Panic, RunForever {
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

:::: {.tab-panel #cap-fence}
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
:::::
::::::
:::::::

:::::: {#incremental .feature .flip}
::::: feature-text
<p class="kicker">Incremental verification</p>

## Edit one function. Re-prove one function.

Callers depend only on signatures, never bodies. Editing a body leaves every
other definition's checks and proofs intact, so two developers or agents editing
different bodies cannot break each other's proofs.

Strat keeps parses, interfaces, MIR, proofs, and deterministic test results in
one SQLite code database shared across checkouts, beside a shared C object
cache. In `strat-lint` and its dependencies (17,007 definitions), renaming a
variable in one function re-proves that single definition in 8ms and finishes in
716ms.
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

:::::: {#diagnostics .feature .stacked}
::::: feature-text
<p class="kicker">Compile-time diagnostics</p>

## Entire classes of bugs become compiler errors

`strat check` rules out overflow, out-of-bounds indexing, broken invariants,
use-after-move, data races, unmet preconditions, undeclared effects, and
non-termination before a binary ever runs. Prototyping or scripting? Add
`uses Panic` to defer bounds and overflow proofs—the signature still makes every
possible crash explicit.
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

::::: {#written-in-strat .proof}
<p class="kicker">Self-hosted</p>

## Built to ship real software

Strat compiles through C to native binaries with deterministic deallocation,
`view` borrows, and call-site `mut` and `own`—no garbage collector and no
lifetime annotations. The compiler is written in Strat, compiles itself, and
proves both itself and its standard library in CI on every change.

<dl class="stats">
<div><dt>180,000+</dt><dd>lines in the compiler</dd></div>
<div><dt>85,000+</dt><dd>lines in the standard library</dd></div>
<div><dt>5,900+</dt><dd>automated tests</dd></div>
</dl>

<dl class="stdlib-list" aria-label="Standard library highlights">
<div><dt>Web &amp; Network</dt><dd><code>http</code> <code>tls</code> <code>network</code> <code>url</code> <code>html</code> <code>mail</code></dd></div>
<div><dt>Data &amp; Text</dt><dd><code>json</code> <code>toml</code> <code>csv</code> <code>binary</code> <code>regex</code> <code>unicode</code> <code>compression</code></dd></div>
<div><dt>Security</dt><dd><code>cryptography</code> <code>x509</code> <code>jwk</code> <code>jwt</code> <code>password</code> <code>otp</code></dd></div>
<div><dt>Concurrency &amp; Systems</dt><dd><code>tasks</code> <code>simulation</code> <code>files</code> <code>processes</code> <code>time</code> <code>random</code></dd></div>
<div><dt>Toolchain</dt><dd><code>strat check</code> <code>strat test</code> <code>strat build</code> <code>strat-show</code> <code>strat-lint</code> <code>strat-format</code> <code>strat-diff</code></dd></div>
</dl>
:::::

:::::: {#get-started .start}
::::: start-lead
<p class="kicker">Get started</p>

## Run your first verified program

``` {.sh .command}
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh
```

`install.sh` downloads the latest release, verifies the archive against
`SHA256SUMS`, and installs `~/.strat/bin/strat` for Linux on x86-64 and macOS on
ARM64. Programs compile with `clang` or `cc` and prove with Z3 5.3.3.

``` {.sh .commands}
strat new hello
cd hello
strat run
```

Strat is pre-1.0. The language and standard library still change between
releases, which ship often.

[Read the guide](/guide.html){.button} [Read the goals](https://github.com/skylerberg/strat/blob/main/GOALS.md){.button .secondary}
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
