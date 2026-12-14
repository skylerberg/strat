:::::: hero
::::: hero-title
# Reliable software, as fast as models can write it

<p class="tagline">The Strat programming language</p>
:::::

::::: hero-copy
Strat is a statically verified programming language. Its compiler proves
every function against its signature, and after an edit it re-checks only what
the edit invalidates.

[Get started](#get-started){.button} [Read the guide](/guide.html){.button .secondary}

:::::

::::: hero-demo
:::: {.file file="main.strat"}
``` {.strat .rejected}
fn midpoint(low: Int32, high: Int32) -> Int32 {
  (low + high) / 2
}
```
::::

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[prover.overflow]</span>: possible arithmetic overflow in `low + high` for `Int32`; check with `if` or use a checked operation</span>
<span class="gutter"> --&gt;</span> main.strat:2:4
<span class="gutter">  |</span>
<span class="gutter">2 |</span>   (low + high) / 2
<span class="gutter">  |</span>    <span class="caret">^^^^^^^^^^</span></code></pre>

This overflow broke the JDK's binary search, [as Joshua Bloch wrote in
2006](https://research.google/blog/extra-extra-read-all-about-it-nearly-all-binary-searches-and-mergesorts-are-broken/).
Strat rejects it before the program runs.
:::::
::::::

::: {#why .thesis}
## Fast models move the bottleneck

When a model writes code in seconds, development time goes to the work after
the writing: finding bugs, reviewing changes, running tests, building, and
securing dependencies. Strat is designed to take each of these off the
critical path. [Read the goals](https://github.com/skylerberg/strat/blob/main/GOALS.md).

<ol class="bottlenecks">
<li><a href="#bugs"><span>01</span> Bugs</a></li>
<li><a href="#review"><span>02</span> Review</a></li>
<li><a href="#tests"><span>03</span> Tests</a></li>
<li><a href="#builds"><span>04</span> Builds</a></li>
<li><a href="#security"><span>05</span> Security</a></li>
</ol>
:::

:::::: {#bugs .feature .stacked}
::::: feature-text
<p class="kicker"><span>01</span> Bugs</p>

## Rejected before the program runs

`strat check` proves that no integer overflows, no index is out of bounds, no
value is used after it moves, no two concurrent branches race, every call
meets its callee's precondition, and every function terminates. Each program
below is one that it rejects.
:::::

::::: gallery
:::: case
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

:::: case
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

:::: case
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

:::: case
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

:::: case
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

:::::: {#review .feature}
::::: feature-text
<p class="kicker"><span>02</span> Review</p>

## Review the signature, not the body

A signature states a function's types, effects, contract, and cost, and
`strat check` proves the body against it. Callers rely on the signature alone,
so an edit to a body never breaks a caller, and two agents that edit different
bodies cannot break each other's proofs.

- `requires` is proven at every call site.
- `ensures` is proven from the body and its loop invariant.
- `cost time O(values.length())` bounds the running time by the length of the
  list.
- `cost allocations == 0` proves that the body never allocates on the heap.
:::::

::::: feature-demo
:::: {.file file="main.strat"}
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
::::
:::::
::::::

:::::: {#tests .feature .flip}
::::: feature-text
<p class="kicker"><span>03</span> Tests</p>

## Deterministic tests, cached until their code changes

A signature declares every effect of its function with `uses`. Here `archive`
may read files, write files, and print, and nothing else. A test provides
in-memory implementations with `provide`, so it runs without a disk, a
network, or a clock, and it gives the same result every time.

`strat test` caches a test that receives no real capability, and it runs the
test again only when the code that the test reaches changes.
`simulation.World` extends the same idea to whole programs: it simulates
files, networking, processes, and clocks from a seed.
:::::

::::: feature-demo
:::: {.file file="main.strat"}
```strat
use standard.console
use standard.files

fn archive(name: String) -> Result[UInt64, SystemError]
  uses FileRead, FileWrite, Console
{
  let text = FileRead.read_text(files.Path.new(name))?
  FileWrite.write_text(files.Path.new("${name}.bak"), contents: text)?
  Console.print_line("archived ${name}")
  Ok(text.length())
}

test "archive copies the file and reports it" {
  var disk = files.MemoryFiles.new()
    .with_text(files.Path.new("notes.txt"), contents: "hello")
  var screen = console.CapturedConsole.new()
  let size = provide mut disk, mut screen {
    archive("notes.txt")
  }
  assert size == Ok(5)
  assert disk.text(files.Path.new("notes.txt.bak")) == Some("hello")
  assert screen.captured_output() == "archived notes.txt\n"
}
```
::::
:::::
::::::

:::::: {#builds .feature}
::::: feature-text
<p class="kicker"><span>04</span> Builds</p>

## Checking a change costs O(change)

Strat stores parses, interfaces, checked bodies, and proofs in a code
database that every checkout of a project shares. Callers depend only on
signatures, so an edit to a body leaves the checks and proofs of every other
definition valid.

`strat-lint`, a linter written in Strat, and the packages that it depends on
hold 17,007 definitions. After a variable is renamed in one function,
`strat check` re-checks and re-proves that function alone and finishes in
under a second.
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
│ checking bodies                        │           <span class="computed">1</span> │    <span class="stored">17006</span> │    500µs │
│ building MIR                           │           <span class="computed">1</span> │    <span class="stored">17006</span> │     67µs │
│ checking ownership                     │           <span class="computed">1</span> │    <span class="stored">17006</span> │    126µs │
│ storing MIR                            │             │          │     33ms │
│ loading proofs                         │             │          │    163ms │
│ grouping recursion and deciding termin │             │          │     13ms │
│ proving                                │           <span class="computed">1</span> │    <span class="stored">17006</span> │      8ms │
│ storing proofs                         │             │          │    444µs │
└────────────────────────────────────────┴─────────────┴──────────┴──────────┘
finished in 716ms</code></pre>
:::::
::::::

:::::: {#security .feature .flip}
::::: feature-text
<p class="kicker"><span>05</span> Security</p>

## Every effect declared, every dependency fenced

A function can perform only the effects that its `uses` clause lists, so code
cannot reach the file system or the network unannounced. A package manifest
grants each dependency the exact capabilities that it may use, and no tool
widens a grant automatically.

Here the program uses the network itself, but its manifest grants the
formatting package `pretty` nothing. A call that would let `pretty` reach the
network does not compile.
:::::

::::: feature-demo
:::: {.file file="app/strat.toml"}
```toml
[package]
name = "app"
strat = "0.1"

[dependencies]
pretty = []
```
::::

:::: {.file file="app/main.strat"}
``` {.strat .rejected}
use pretty

fn main(arguments: List[String]) -> ExitCode
  uses Console, NetworkClient
{
  Console.print_line(pretty.indent("hello"))
  ExitCode.success
}
```
::::

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[capabilities.not_granted]</span>: package `pretty` is not granted capability `NetworkClient` required by `pretty.indent`; add "NetworkClient" to `pretty` in `strat.toml`</span>
<span class="gutter"> --&gt;</span> app/main.strat:6:22
<span class="gutter">  |</span>
<span class="gutter">6 |</span>   Console.print_line(pretty.indent("hello"))
<span class="gutter">  |</span>                      <span class="caret">^^^^^^^^^^^^^^^^^^^^^^</span></code></pre>
:::::
::::::

::::: {#written-in-strat .proof}
## Strat is written in Strat

The compiler compiles itself, and the standard library ships what most
programs need, so fewer third-party packages enter the supply chain. CI proves
both on every change.

<dl class="stats">
<div><dt>180,000+</dt><dd>lines in the compiler</dd></div>
<div><dt>85,000+</dt><dd>lines in the standard library</dd></div>
<div><dt>5,700+</dt><dd>tests</dd></div>
</dl>

<ul class="modules" aria-label="Modules of the standard library">
<li>http</li>
<li>tls</li>
<li>x509</li>
<li>cryptography</li>
<li>password</li>
<li>jwt</li>
<li>json</li>
<li>toml</li>
<li>csv</li>
<li>regex</li>
<li>html</li>
<li>url</li>
<li>network</li>
<li>processes</li>
<li>tasks</li>
<li>time</li>
<li>unicode</li>
<li>compression</li>
<li>collections</li>
<li>math</li>
<li>graph</li>
<li>log</li>
<li>metrics</li>
<li>trace</li>
<li>simulation</li>
</ul>
:::::

::::: {#get-started .start}
## Get started

``` {.sh .command}
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh
```

`install.sh` downloads the latest release, checks the archive against the
release's `SHA256SUMS`, and installs the compiler as `~/.strat/bin/strat`.
Releases are built for Linux on x86-64 and macOS on ARM64. The compiler builds
programs with `clang` or `cc` and proves them with Z3 5.3.3.

``` {.sh .commands}
strat new hello
cd hello
strat run
```

Strat is young. The language and its standard library still change between
releases, which ship often.

[Read the guide](/guide.html){.button} [Browse the releases](https://github.com/skylerberg/strat/releases){.button .secondary}
:::::
