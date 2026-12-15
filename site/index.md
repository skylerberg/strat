:::::::: {#prevent-bugs .section .section-top}
::::::: section-head
<p class="kicker">Compile-time verification</p>

# Prevent Bugs

Strat proves resource bounds, arithmetic and memory safety, termination,
capability isolation, and contracts before a binary runs.
:::::::

::::::: {.tabset .bug-tabs label="Bugs prevented at compile time"}
:::::: {.tab-panel .bug-case #bug-n-plus-one}
### N+1 Queries

<p class="case-lead">Bound external calls in the signature. A loop that queries on every iteration violates <code>cost calls(Sql) &lt;= 1</code> and fails to compile.</p>

::::: bug-grid
:::: {.file .file-rejected file="orders.strat" status="Rejected"}
``` {.strat .rejected}
fn sum_order_totals(order_count: UInt64) -> UInt64
  uses Sql
  cost calls(Sql) <= 1
{
  var total: UInt64 = 0
  var id: UInt64 = 0
  while id < order_count {
    total = total.wrapping_add(Sql.order_total(id))
    id += 1
  }
  total
}
```
::::

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[prover.cost]</span>: cannot prove cost bound: cost may exceed `cost calls(Sql) &lt;= 1` at return</span>
<span class="gutter"> --&gt;</span> orders.strat:3:3
<span class="gutter">  |</span>
<span class="gutter">3 |</span>   cost calls(Sql) &lt;= 1
<span class="gutter">  |</span>   <span class="caret">^^^^^^^^^^^^^^^^^^^^</span></code></pre>
:::::
::::::

:::::: {.tab-panel .bug-case #bug-crashes}
### Crashes

<p class="case-lead">Functions without <code>uses Panic</code> cannot divide by zero, overflow, or index out of bounds. Add <code>uses Panic</code> while prototyping to defer proofs without hiding possible crashes.</p>

::::: bug-grid
:::: {.file .file-rejected file="math.strat" status="Rejected"}
``` {.strat .rejected}
fn average(total: Int64, count: Int64) -> Int64 {
  total / count
}
```
::::

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[prover.division]</span>: possible division by zero in `total / count`; check with `if` or use a checked operation</span>
<span class="gutter"> --&gt;</span> math.strat:2:3
<span class="gutter">  |</span>
<span class="gutter">2 |</span>   total / count
<span class="gutter">  |</span>   <span class="caret">^^^^^^^^^^^^^</span>

<span class="message"><span class="error">error[prover.overflow]</span>: possible arithmetic overflow in `total / count` for `Int64` (minimum value divided by -1); check with `if` or use a checked operation</span>
<span class="gutter"> --&gt;</span> math.strat:2:3
<span class="gutter">  |</span>
<span class="gutter">2 |</span>   total / count
<span class="gutter">  |</span>   <span class="caret">^^^^^^^^^^^^^</span></code></pre>
:::::
::::::

:::::: {.tab-panel .bug-case #bug-hangs}
### Hangs

<p class="case-lead">Loops and recursion prove termination by default. Any loop that might not terminate must declare <code>uses RunForever</code>, so accidental infinite loops fail at compile time.</p>

::::: bug-grid
:::: {.file .file-rejected file="drain.strat" status="Rejected"}
``` {.strat .rejected}
fn drain(limit: UInt64) -> UInt64 {
  var remaining = limit
  while remaining != 0 {
    remaining = remaining / 2 + 1
  }
  remaining
}
```
::::

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[capabilities.not_available]</span>: loop without a `decreases` clause uses `RunForever`, which is not available here; add `uses RunForever`, or add a `decreases` clause</span>
<span class="gutter"> --&gt;</span> drain.strat:3:3
<span class="gutter">  |</span>
<span class="gutter">3 |</span>   while remaining != 0 {
<span class="gutter">  |</span>   <span class="caret">^^^^^^^^^^^^^^^^^^^^^^</span>
<span class="gutter">4 |</span>     remaining = remaining / 2 + 1
<span class="gutter">5 |</span>   }
<span class="gutter">  |</span>   <span class="caret">^</span></code></pre>
:::::
::::::

:::::: {.tab-panel .bug-case #bug-supply-chain}
### Supply Chain Attacks

<p class="case-lead">Dependencies receive only the capabilities granted in <code>strat.toml</code>. Even when your application uses <code>NetworkClient</code>, a dependency granted <code>[]</code> cannot open a socket.</p>

::::: bug-grid
:::: bug-stack
::: {.file file="app/strat.toml"}
```toml
[dependencies]
pretty = []
```
:::

::: {.file .file-rejected file="app/main.strat" status="Rejected"}
``` {.strat .rejected}
fn render(name: String) -> String
  uses NetworkClient
{
  pretty.format(name)
}
```
:::
::::

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[capabilities.not_granted]</span>: package `pretty` is not granted capability `NetworkClient` required by `pretty.format`; add "NetworkClient" to `pretty` in `strat.toml`</span>
<span class="gutter"> --&gt;</span> app/main.strat:4:3
<span class="gutter">  |</span>
<span class="gutter">4 |</span>   pretty.format(name)
<span class="gutter">  |</span>   <span class="caret">^^^^^^^^^^^^^^^^^^^</span></code></pre>
:::::
::::::

:::::: {.tab-panel .bug-case #bug-contracts}
### Pre &amp; Postconditions

<p class="case-lead">Callees prove their <code>ensures</code> postconditions on every exit path, and callers must prove each callee's <code>requires</code> preconditions before the call.</p>

::::: bug-grid
:::: {.file .file-rejected file="billing.strat" status="Rejected"}
``` {.strat .rejected}
fn withdraw(balance: Int64, amount: Int64) -> Int64
  requires balance >= 0 && amount >= 0 && amount <= balance
  ensures result == balance - amount
{
  balance - amount
}

fn charge(balance: Int64, total: Int64) -> Int64
  requires balance >= 0 && total >= 0
{
  withdraw(balance, amount: total)
}
```
::::

<pre class="terminal"><code><span class="prompt">strat check</span>
<span class="message"><span class="error">error[prover.requires]</span>: precondition `balance &gt;= 0 &amp;&amp; amount &gt;= 0 &amp;&amp; amount &lt;= balance` may not hold for this call to `withdraw`</span>
<span class="gutter"> --&gt;</span> billing.strat:11:3
<span class="gutter">  |</span>
<span class="gutter">11 |</span>   withdraw(balance, amount: total)
<span class="gutter">  |</span>   <span class="caret">^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^</span></code></pre>
:::::
::::::
:::::::
::::::::

::::::: {#develop-fast .section .split}
:::::: section-copy
<p class="kicker">Code database &amp; cached tests</p>

## Develop Fast

Strat stores parses, interfaces, MIR, proofs, and deterministic test results in
one SQLite code database shared across checkouts and worktrees, beside a shared
C object cache.

Callers depend only on signatures, never bodies. Editing a function body
re-checks and re-proves only that single definition, leaving the rest of the
project intact.

Tests replace OS capabilities with in-memory fakes via `provide`. Because
deterministic tests cannot observe external state, `strat test` caches their
results and re-runs only tests reachable from your edit.
::::::

:::::: section-demo
::::: {.tabset .code-tabs label="Incremental build and cached testing"}
:::: {.tab-panel #dev-database}
### Incremental Proofs

<div class="db-report">
<div class="db-command"><span class="prompt">strat check -C tools/strat-lint</span><span class="db-meta">1 function body edited</span></div>
<table class="db-table">
<thead>
<tr><th>Step</th><th>Computed</th><th>Reused</th><th>Time</th></tr>
</thead>
<tbody>
<tr><td>Resolving names</td><td class="num computed">1</td><td class="num stored">17,698</td><td class="num">28µs</td></tr>
<tr><td>Elaborating interfaces</td><td class="num">0</td><td class="num stored">17,699</td><td class="num">0µs</td></tr>
<tr class="row-highlight"><td>Checking bodies</td><td class="num computed">1</td><td class="num stored">17,006</td><td class="num">500µs</td></tr>
<tr class="row-highlight"><td>Building MIR</td><td class="num computed">1</td><td class="num stored">17,006</td><td class="num">67µs</td></tr>
<tr class="row-highlight"><td>Checking ownership</td><td class="num computed">1</td><td class="num stored">17,006</td><td class="num">126µs</td></tr>
<tr class="row-highlight"><td>Proving</td><td class="num computed">1</td><td class="num stored">17,006</td><td class="num">8ms</td></tr>
</tbody>
</table>
<div class="db-footer"><span class="pass">finished in 716ms</span><span class="db-note">1 definition re-proved · 17,006 loaded from database</span></div>
</div>
::::

:::: {.tab-panel #dev-test-cache}
### Cached Deterministic Tests

::: {.file .file-verified file="stamp.strat" status="Cached"}
```strat
use standard.files
use standard.time

fn write_stamp(name: String) -> Result[Unit, SystemError]
  uses FileWrite, Clock
{
  let body = "${Clock.now().unix_seconds()}"
  FileWrite.write_text(files.Path.new(name), contents: body)
}

test "write_stamp runs in memory and caches until code changes" {
  var disk = files.MemoryFiles.new()
  let clock = time.FixedClock(
    time: Instant.from_unix_nanoseconds(1_700_000_000_000_000_000),
  )
  let written = provide mut disk, clock {
    write_stamp("stamp.txt")
  }
  assert written == Ok(Unit)
  assert disk.text(files.Path.new("stamp.txt")) == Some("1700000000")
}
```
:::

<pre class="terminal"><code><span class="prompt">strat test</span>
<span class="pass">pass</span> stamp.test "write_stamp runs in memory and caches until code changes" (150µs)
<span class="prompt">strat test</span>
<span class="stored">cached</span> stamp.test "write_stamp runs in memory and caches until code changes" (0µs)</code></pre>
::::
:::::
::::::
:::::::

::::::: {#run-fast .section .split .flip}
:::::: section-copy
<p class="kicker">Native codegen</p>

## Run Fast

Strat compiles through C to native binaries with deterministic deallocation,
`view` borrows, no garbage collector, and no lifetime annotations.

When `strat check` proves that every index is in bounds and every operation is
free of overflow, release builds erase those runtime checks completely. Hot
loops emit direct memory loads without guard branches.
::::::

:::::: section-demo
:::: {.file .file-verified file="max_value.strat" status="Checks Erased"}
```strat
fn max_value(values: List[Int64]) -> Int64
  requires !values.is_empty()
{
  var best = values[0]
  var index: UInt64 = 1
  while index < values.length() {
    if values[index] > best {
      best = values[index]
    }
    index += 1
  }
  best
}

test "max_value proves every index in bounds" {
  assert max_value([3, 9, 2, 7]) == 9
}
```
::::

<div class="proof-bar" aria-label="Erased checks in release build">
<span class="proof-heading">Erased in release build</span>
<ul>
<li>No bounds check on <code>values[0]</code></li>
<li>No bounds check on <code>values[index]</code></li>
<li>No overflow check on <code>index += 1</code></li>
<li>No garbage collector pauses</li>
</ul>
</div>

<div class="benchmark-placeholder">
<div class="benchmark-head">
<span class="benchmark-title">Benchmarks</span>
<span class="badge-soon">Placeholder</span>
</div>
<p>Reproducible benchmarks comparing Strat, Rust, Go, and C across parsing, JSON decoding, and tight array loops will appear here.</p>
<div class="benchmark-bars" aria-hidden="true">
<div class="bench-row"><span>Strat</span><div class="bench-track"><div class="bench-fill bench-strat"></div></div><span>TBD</span></div>
<div class="bench-row"><span>Rust / C</span><div class="bench-track"><div class="bench-fill bench-ref"></div></div><span>TBD</span></div>
<div class="bench-row"><span>Go</span><div class="bench-track"><div class="bench-fill bench-mid"></div></div><span>TBD</span></div>
</div>
</div>
::::::
:::::::

::::::: {#review-it .section}
:::::: section-head
<p class="kicker">Signature-based development</p>

## Review It

Read a package's manifest and public signatures to verify what it can and cannot
do, without auditing the implementation body.
::::::

:::::: review-layout
::::: review-boundary
:::: {.file file="parser/strat.toml"}
```toml
[dependencies]
lexer = []
syntax = []
token = []
```
::::

:::: {.file .file-verified file="parser/interface.strat" status="Public Boundary"}
``` {.strat .signature}
public type ParseDiagnostic(span: Span, message: String)

public type ParsedSource =
  | Parsed(file: syntax.File)
  | Rejected(diagnostics: List[ParseDiagnostic])
    invariant !diagnostics.is_empty()

public fn parse_source(input: String) -> ParsedSource
  ensures match result {
    Parsed(_) => true
    Rejected(diagnostics) =>
      diagnostics.is_sorted_by_start()
        && diagnostics.all(fn(item) { item.span.stop <= input.length() })
  }
  cost time O(input.length())
```
::::
:::::

::::: review-notes
<dl class="guarantee-list">
<div>
<dt>No <code>uses</code> clause</dt>
<dd>Pure, terminating, and panic-free. Calling <code>parse_source</code> cannot hang, crash, or perform I/O.</dd>
</div>
<div>
<dt><code>lexer = []</code>, <code>syntax = []</code>, <code>token = []</code></dt>
<dd>No dependency holds filesystem, network, process, or clock capabilities.</dd>
</div>
<div>
<dt><code>cost time O(input.length())</code></dt>
<dd>Guaranteed linear time in the input length. Cannot exhibit quadratic or exponential backtracking.</dd>
</div>
<div>
<dt><code>Parsed | Rejected</code> &amp; <code>ensures</code></dt>
<dd>Every failure returns at least one diagnostic, sorted by source offset with every span within <code>input</code>.</dd>
</div>
</dl>
:::::
::::::
:::::::

::::::: {#compare .section}
:::::: section-head
<p class="kicker">Trade-offs</p>

## Compare Languages

Pick any two dimensions to compare languages across safety, speed, and
developer workflow. Rankings are our subjective assessment.
::::::

<div class="compare-widget" id="language-comparison">
<div class="compare-toolbar">
<div class="compare-presets" role="group" aria-label="Comparison presets">
<button type="button" data-x="runtimeSpeed" data-y="bugPrevention" aria-pressed="true">Safety vs Speed</button>
<button type="button" data-x="buildSpeed" data-y="runtimeSpeed" aria-pressed="false">Build vs Runtime</button>
<button type="button" data-x="reviewability" data-y="bugPrevention" aria-pressed="false">Reviewability vs Safety</button>
<button type="button" data-x="supplyChain" data-y="testDeterminism" aria-pressed="false">Supply Chain vs Tests</button>
</div>
<div class="compare-axes">
<label>
<span>X axis</span>
<select id="compare-x" aria-label="Horizontal axis"></select>
</label>
<label>
<span>Y axis</span>
<select id="compare-y" aria-label="Vertical axis"></select>
</label>
</div>
</div>
<div class="compare-stage">
<svg class="compare-svg" id="compare-svg" viewBox="0 0 640 420" role="img" aria-label="Interactive scatter chart comparing programming languages"></svg>
</div>
<div class="compare-detail" id="compare-detail" aria-live="polite">
<p class="compare-hint">Select a language on the chart to inspect its scores.</p>
</div>
</div>
:::::::

::::::: {#get-started .start}
:::::: start-lead
<p class="kicker">Get started</p>

## Install Strat

``` {.sh .command}
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh
```

`install.sh` verifies the release archive against `SHA256SUMS` and installs
`~/.strat/bin/strat` for Linux (x86-64) and macOS (ARM64). Requires `clang` or
`cc` and Z3 5.3.3.

``` {.sh .commands}
strat new hello
cd hello
strat run
```

[Read the guide](/guide.html){.button} [View on GitHub](https://github.com/skylerberg/strat){.button .secondary}
::::::

:::::: start-preview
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
::::::
:::::::
