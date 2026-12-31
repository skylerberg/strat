::: hero
![Strat: Code for Utopia](/logo.svg){width=1708 height=1812}

<p class="hero-tagline">A <em>performant</em> language with a <em>lightning-fast development loop</em> and statically <em>verified correctness</em> for building projects that last.</p>

<p class="hero-actions"><a class="button" href="#get-started">Get Started</a><a class="button secondary" href="/guide.html">Read the Guide</a></p>

<p class="project-links"><a href="https://github.com/skylerberg/strat"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 .297c-6.63 0-12 5.373-12 12 0 5.303 3.438 9.8 8.205 11.385.6.113.82-.258.82-.577 0-.285-.01-1.04-.015-2.04-3.338.724-4.042-1.61-4.042-1.61C4.422 18.07 3.633 17.7 3.633 17.7c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.07 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.76-1.605-2.665-.3-5.466-1.332-5.466-5.93 0-1.31.465-2.38 1.235-3.22-.135-.303-.54-1.523.105-3.176 0 0 1.005-.322 3.3 1.23.96-.267 1.98-.399 3-.405 1.02.006 2.04.138 3 .405 2.28-1.552 3.285-1.23 3.285-1.23.645 1.653.24 2.873.12 3.176.765.84 1.23 1.91 1.23 3.22 0 4.61-2.805 5.625-5.475 5.92.42.36.81 1.096.81 2.22 0 1.606-.015 2.896-.015 3.286 0 .315.21.69.825.57C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12"/></svg>GitHub</a><a href="https://discord.gg/V8ZJsn4AVB"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M20.317 4.3698a19.7913 19.7913 0 00-4.8851-1.5152.0741.0741 0 00-.0785.0371c-.211.3753-.4447.8648-.6083 1.2495-1.8447-.2762-3.68-.2762-5.4868 0-.1636-.3933-.4058-.8742-.6177-1.2495a.077.077 0 00-.0785-.037 19.7363 19.7363 0 00-4.8852 1.515.0699.0699 0 00-.0321.0277C.5334 9.0458-.319 13.5799.0992 18.0578a.0824.0824 0 00.0312.0561c2.0528 1.5076 4.0413 2.4228 5.9929 3.0294a.0777.0777 0 00.0842-.0276c.4616-.6304.8731-1.2952 1.226-1.9942a.076.076 0 00-.0416-.1057c-.6528-.2476-1.2743-.5495-1.8722-.8923a.077.077 0 01-.0076-.1277c.1258-.0943.2517-.1923.3718-.2914a.0743.0743 0 01.0776-.0105c3.9278 1.7933 8.18 1.7933 12.0614 0a.0739.0739 0 01.0785.0095c.1202.099.246.1981.3728.2924a.077.077 0 01-.0066.1276 12.2986 12.2986 0 01-1.873.8914.0766.0766 0 00-.0407.1067c.3604.698.7719 1.3628 1.225 1.9932a.076.076 0 00.0842.0286c1.961-.6067 3.9495-1.5219 6.0023-3.0294a.077.077 0 00.0313-.0552c.5004-5.177-.8382-9.6739-3.5485-13.6604a.061.061 0 00-.0312-.0286zM8.02 15.3312c-1.1825 0-2.1569-1.0857-2.1569-2.419 0-1.3332.9555-2.4189 2.157-2.4189 1.2108 0 2.1757 1.0952 2.1568 2.419 0 1.3332-.9555 2.4189-2.1569 2.4189zm7.9748 0c-1.1825 0-2.1569-1.0857-2.1569-2.419 0-1.3332.9554-2.4189 2.1569-2.4189 1.2108 0 2.1757 1.0952 2.1568 2.419 0 1.3332-.946 2.4189-2.1568 2.4189Z"/></svg>Discord</a><a href="https://bsky.app/profile/skylerberg.bsky.social"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5.202 2.857C7.954 4.922 10.913 9.11 12 11.358c1.087-2.247 4.046-6.436 6.798-8.501C20.783 1.366 24 .213 24 3.883c0 .732-.42 6.156-.667 7.037-.856 3.061-3.978 3.842-6.755 3.37 4.854.826 6.089 3.562 3.422 6.299-5.065 5.196-7.28-1.304-7.847-2.97-.104-.305-.152-.448-.153-.327 0-.121-.05.022-.153.327-.568 1.666-2.782 8.166-7.847 2.97-2.667-2.737-1.432-5.473 3.422-6.3-2.777.473-5.899-.308-6.755-3.369C.42 10.04 0 4.615 0 3.883c0-3.67 3.217-2.517 5.202-1.026"/></svg>Bluesky</a></p>
:::

::::::: {#safe-and-correct .band .band-top}
:::::: band-head
# Safe and Correct {#safe-and-correct-heading}

A signature states what a function guarantees, what it can touch, and what it
costs. The compiler proves all three.
::::::

:::::: tour-stage
::::: {.file .file-verified file="ledger.strat" status="Proven"}
```strat
import standard.console

fun debit(balance: UInt64, amount: UInt64) -> UInt64
  requires amount <= balance
  ensures result + amount == balance
  cost time O(1)
  cost allocations == 0
{
  balance - amount
}

fun receipt(balance: UInt64, amount: UInt64)
  requires amount <= balance
  can console.print_line
{
  console.print_line("left: ${debit(balance, amount)}")
}
```
:::::

::::: tour-notes
::: {.tour-note code="requires amount <= balance" through="ensures result + amount == balance"}
### Proven contracts

Preconditions and postconditions are proven for every input. Underflow in `balance - amount` is ruled out at compile time.
:::

::: {.tour-note code="cost time" through="cost allocations"}
### Bounded costs

Time complexity and allocations live in the signature. An accidental quadratic loop or hidden allocation is a compile error.
:::

::: {.tour-note code="can console.print_line"}
### Declared capabilities

Every effect must be declared. `debit` has no `can` clause, so it cannot print, touch files, or even panic.
:::
:::::
::::::
:::::::

::::::: {#runs-fast .band}
:::::: band-head
## Runs Fast {#runs-fast-heading}

Proofs replace work that other languages do while your program runs.
::::::

:::::: tour-stage
::::: {.file .file-verified file="mix.strat" status="Checks erased"}
```strat
fun add_track(
  mix: ref List[Float64],
  track: move List[Float64],
)
  requires track.length() == mix.length()
{
  for i in 0..track.length() {
    mix[i] += track[i]
  }
}
```
:::::

::::: tour-notes
::: {.tour-note code="mix: ref List"}
### No hidden aliasing

Nothing else can refer to a `ref` argument. The optimizer knows it, with no annotations or `unsafe`.
:::

::: {.tour-note code="track: move List"}
### No garbage collector

Default parameters borrow without copying; `move` transfers ownership so `track` is freed on return, with no GC pauses.
:::

::: {.tour-note code="mix[i] += track[i]"}
### No bounds checks

The lengths are proven equal, so both indexes are always valid. Release builds erase the checks.
:::
:::::
::::::
:::::::

:::::::: {#language-tour .band}
:::::: band-head
## Language Tour {#language-tour-heading}

Every definition is checked in isolation against the signatures it calls.
Explore the features that set Strat apart.
::::::

::::::: {.tour-browser id="tour-browser"}
<div class="tour-nav" role="tablist" aria-label="Strat language features" aria-orientation="vertical">
<span class="tour-group-label" aria-hidden="true">Verification</span>
<button type="button" class="tour-item" role="tab" id="tab-refinements" aria-selected="true" aria-controls="panel-refinements">Refinement Types</button>
<button type="button" class="tour-item" role="tab" id="tab-contracts" aria-selected="false" aria-controls="panel-contracts" tabindex="-1">Contracts</button>
<button type="button" class="tour-item" role="tab" id="tab-costs" aria-selected="false" aria-controls="panel-costs" tabindex="-1">Cost Bounds</button>
<span class="tour-group-label" aria-hidden="true">Execution</span>
<button type="button" class="tour-item" role="tab" id="tab-ownership" aria-selected="false" aria-controls="panel-ownership" tabindex="-1">Ownership</button>
<button type="button" class="tour-item" role="tab" id="tab-concurrency" aria-selected="false" aria-controls="panel-concurrency" tabindex="-1">Concurrency</button>
<span class="tour-group-label" aria-hidden="true">Capabilities</span>
<button type="button" class="tour-item" role="tab" id="tab-capabilities" aria-selected="false" aria-controls="panel-capabilities" tabindex="-1">Capabilities</button>
<button type="button" class="tour-item" role="tab" id="tab-testing" aria-selected="false" aria-controls="panel-testing" tabindex="-1">Deterministic Testing</button>
<button type="button" class="tour-item" role="tab" id="tab-supply-chain" aria-selected="false" aria-controls="panel-supply-chain" tabindex="-1">Supply Chain</button>
<button type="button" class="tour-item" role="tab" id="tab-sinks" aria-selected="false" aria-controls="panel-sinks" tabindex="-1">Write-only Sinks</button>
</div>

:::::: tour-panels
:::: {.tour-panel id="panel-refinements" role="tabpanel" aria-labelledby="tab-refinements"}
::: tour-panel-head
Refine any type with an `invariant`. The compiler proves the invariant at construction and widens freely to the base type, with zero runtime overhead.

[Types & Invariants in the Guide](/guide.html#2-types-invariants-and-pattern-matching){.tour-link}
:::

::: {.file .file-verified file="refinements.strat" status="Proven"}
```strat
type NonEmpty[T]: List[T]
  invariant !self.is_empty()

fun first(items: NonEmpty[Int64]) -> Int64 {
  items[0]
}

fun first_or_zero(items: List[Int64]) -> Int64 {
  if items.is_empty() { return 0 }
  first(items)
}
```
:::
::::

::::: {.tour-panel id="panel-contracts" role="tabpanel" aria-labelledby="tab-contracts" hidden=""}
:::: tour-panel-head
Overflow, division by zero, and out-of-bounds indexing are compile errors unless proven impossible by `requires` and control flow.

[Contracts & Termination in the Guide](/guide.html#5-contracts-and-termination){.tour-link}
::::

:::: tour-pair
::: {.file .file-rejected file="ratio.strat" status="Rejected"}
``` {.strat .rejected}
fun ratio(total: UInt64, count: UInt64) -> UInt64 {
  total / count
}
```
```text
error[prover.division]: possible division by zero in `total / count`; add a `requires` precondition or use a checked operation
 --> ratio.strat:2:3
  |
2 |   total / count
  |   ^^^^^^^^^^^^^
```
:::

::: {.file .file-verified file="ratio.strat" status="Proven"}
```strat
fun ratio(total: UInt64, count: UInt64) -> UInt64
  requires count > 0
  ensures result <= total
{
  total / count
}
```
:::
::::
:::::

:::: {.tour-panel id="panel-costs" role="tabpanel" aria-labelledby="tab-costs" hidden=""}
::: tour-panel-head
Bound asymptotic time, heap allocations, and call counts in the signature—catching quadratic loops and N+1 queries at compile time.

[Proof Engineering & Cost Bounds in the Guide](/guide.html#11-proof-engineering-and-cost-bounds){.tour-link}
:::

::: {.file .file-verified file="costs.strat" status="Proven"}
```strat
fun reverse_in_place(items: ref List[Int64])
  cost time O(items.length())
  cost allocations == 0
{
  items.reverse()
}

fun load_scores(
  ids: List[UInt64],
  query: fun(List[UInt64]) -> List[UInt64],
) -> List[UInt64]
  cost calls(query) <= 1
{
  if ids.is_empty() { return [] }
  query(ids)
}
```
:::
::::

:::: {.tour-panel id="panel-ownership" role="tabpanel" aria-labelledby="tab-ownership" hidden=""}
::: tour-panel-head
Values have a single owner and are freed at scope exit—no garbage collector and no lifetime annotations. Parameters borrow by default, mutate via `ref`, or transfer via `move`.

[Ownership & Views in the Guide](/guide.html#3-ownership-and-views){.tour-link}
:::

::: {.file .file-verified file="ownership.strat" status="Proven"}
```strat
fun append_line(target: ref String, suffix: String) {
  target.push(suffix)
}

fun finish(buffer: move String) -> UInt64 {
  buffer.length()
}

test "single ownership" {
  var log = copy("ready")
  append_line(ref log, suffix: "!")
  assert finish(move log) == 6
}
```
:::
::::

:::: {.tour-panel id="panel-concurrency" role="tabpanel" aria-labelledby="tab-concurrency" hidden=""}
::: tour-panel-head
`concurrent` runs branches in parallel, joins at block exit, cancels sibling tasks automatically on `?`, and statically rules out data races.

[Concurrency in the Guide](/guide.html#10-concurrency){.tour-link}
:::

::: {.file .file-verified file="concurrency.strat" status="Proven"}
```strat
import standard.files
import standard.tasks

fun same_contents(first: String, second: String) -> Result[Bool, SystemError]
  can tasks.Run, files.read_text
{
  concurrent {
    val one = files.read_text(files.Path.new(first))?
    val two = files.read_text(files.Path.new(second))?
  }
  Ok(one == two)
}
```
:::
::::

:::: {.tour-panel id="panel-capabilities" role="tabpanel" aria-labelledby="tab-capabilities" hidden=""}
::: tour-panel-head
Every side effect—I/O, clocks, randomness, even panicking—is declared with `can`. A function without `can` is pure.

[Capabilities & Testing in the Guide](/guide.html#6-error-handling-capabilities-and-testing){.tour-link}
:::

::: {.file .file-verified file="backup.strat" status="Proven"}
```strat
import standard.files

fun backup(path: String) -> Result[UInt64, SystemError]
  can files.read_text, files.write_text
{
  val text = files.read_text(files.Path.new(path))?
  files.write_text(files.Path.new("${path}.bak"), contents: text)?
  Ok(text.length())
}
```
:::
::::

:::: {.tour-panel id="panel-testing" role="tabpanel" aria-labelledby="tab-testing" hidden=""}
::: tour-panel-head
Substitute in-memory fakes for clocks, files, or consoles with `provide`. Tests without real capabilities are deterministic and cached.

[Capabilities & Testing in the Guide](/guide.html#6-error-handling-capabilities-and-testing){.tour-link}
:::

::: {.file .file-verified file="stamp.strat" status="Tested"}
```strat
import standard.time

fun stamp(message: String) -> String
  can time.now
{
  "${time.now().unix_seconds()} ${message}"
}

test "deterministic clock" {
  val clock = time.FixedClock(time: Instant.from_unix_nanoseconds(1_700_000_000_000_000_000))
  assert (provide time.Clock from clock { stamp("ok") }) == "1700000000 ok"
}
```
:::
::::

:::: {.tour-panel id="panel-supply-chain" role="tabpanel" aria-labelledby="tab-supply-chain" hidden=""}
::: tour-panel-head
Every dependency receives an explicit capability list in `strat.toml`. A package granted `[]` cannot read files, open sockets, or spawn processes.

[Packages & Modules in the Guide](/guide.html#7-packages-and-modules){.tour-link}
:::

::: {.file file="strat.toml" status="Enforced"}
```toml
[package]
name = "service"
strat = "0.1"

[dependencies]
pretty = []
http_client = ["network.Client"]
```
:::
::::

:::: {.tour-panel id="panel-sinks" role="tabpanel" aria-labelledby="tab-sinks" hidden=""}
::: tour-panel-head
Write-only sinks let pure functions emit logs or progress without polluting signatures with `can`—only `main` can attach a provider, so no code can observe them.

[Sinks in the Guide](/guide.html#sinks){.tour-link}
:::

::: {.file .file-verified file="sinks.strat" status="Proven"}
```strat
import standard.log

fun normalize(text: String) -> String {
  val trimmed = text.trim()
  log.information("normalized", fields: [])
  copy(trimmed)
}
```
:::
::::
::::::
:::::::
::::::::

::::::: {#builds-fast .band}
:::::: band-head
## Builds Fast {#builds-fast-heading}

Strat keeps every proof, compiled function, and test result in one code
database. A build does only the work that your edit made necessary.
::::::

<figure class="tree" id="change-tree">
<svg viewBox="0 60 960 446" role="img" aria-label="A graph in the shape of an acacia tree. A change to one node reaches only the nodes that branch out from it, and every other node is reused.">
<path class="tree-shape" d="M466 497C469 486 469 484 469 472C468 466 468 450 467 438C466 412 466 413 456 395C435 360 390 324 338 301C309 288 304 286 276 279C242 269 244 270 212 265C197 262 180 259 174 257C168 256 160 253 157 252C150 251 149 250 141 242C131 233 129 232 119 233C106 235 99 236 93 239C81 244 73 244 66 237C50 223 58 200 81 198C92 197 96 194 102 183C109 169 112 167 125 164C128 163 134 161 138 159C145 156 146 155 161 155C179 154 181 154 189 146C199 136 200 135 215 136C229 136 232 135 240 129C250 121 258 120 272 126C281 131 284 131 295 127C300 125 305 124 308 124C313 124 318 122 325 117C332 111 338 110 347 111C351 111 354 111 358 110C371 106 374 106 381 107C390 110 392 109 400 106C409 102 417 103 425 106C434 111 435 111 444 108C453 106 457 105 465 108C472 109 473 109 481 101C487 95 493 93 500 94C516 96 531 98 532 99C533 99 538 100 545 100C554 101 558 102 564 105C581 112 593 114 606 111C614 108 617 109 627 113C632 115 637 116 643 117C653 118 654 118 661 124C673 132 671 132 712 131C757 131 757 131 767 146C770 152 773 154 780 154C783 154 789 155 793 156C800 157 802 157 808 156C819 154 822 155 832 160C848 168 860 173 868 175C881 177 885 180 891 192C893 195 896 201 898 204C912 226 898 248 873 241C867 239 861 238 857 238C853 238 847 237 844 236C836 234 834 235 827 241C820 248 816 250 801 255C795 257 788 260 786 261C780 264 773 266 744 271C698 278 666 290 640 309C614 326 616 325 569 388C558 402 543 421 535 430C515 454 513 465 520 487C526 504 529 502 494 502C464 502 464 502 466 497ZM516 395C520 394 525 388 541 367C549 356 561 340 568 331C586 308 588 305 585 286C583 267 569 258 557 266C538 279 532 287 527 308C523 325 522 327 514 340C502 361 500 367 504 384C507 395 510 397 516 395ZM457 334C458 332 458 326 457 321C456 319 454 307 452 295C446 264 444 258 434 258C421 258 419 275 430 307C435 323 451 339 457 334ZM500 318C503 314 505 309 509 293C511 284 514 274 515 271C520 257 516 252 502 250C488 249 477 263 480 279C483 301 488 317 491 319C494 321 498 320 500 318Z"/>
<path class="tree-edge" d="M494 486L490 446"/>
<path class="tree-edge" d="M490 446L487 408"/>
<path class="tree-edge" d="M487 408L458 366"/>
<path class="tree-edge" d="M458 366L418 328"/>
<path class="tree-edge" d="M418 328L368 296"/>
<path class="tree-edge" d="M368 296L310 272"/>
<path class="tree-edge is-rebuilt" d="M310 272L246 256"/>
<path class="tree-edge is-rebuilt" d="M246 256L182 247"/>
<path class="tree-edge" d="M487 408L484 358"/>
<path class="tree-edge" d="M484 358L470 312"/>
<path class="tree-edge" d="M470 312L462 268"/>
<path class="tree-edge" d="M484 358L512 322"/>
<path class="tree-edge" d="M512 322L522 280"/>
<path class="tree-edge" d="M490 446L534 404"/>
<path class="tree-edge" d="M534 404L570 356"/>
<path class="tree-edge" d="M570 356L604 312"/>
<path class="tree-edge" d="M604 312L652 280"/>
<path class="tree-edge" d="M652 280L712 262"/>
<path class="tree-edge" d="M712 262L776 252"/>
<path class="tree-edge" d="M418 328L412 284"/>
<path class="tree-edge" d="M368 296L346 254"/>
<path class="tree-edge" d="M604 312L596 268"/>
<path class="tree-edge" d="M652 280L662 244"/>
<path class="tree-edge" d="M662 244L690 253"/>
<path class="tree-edge" d="M346 254L369 244"/>
<path class="tree-edge is-rebuilt" d="M182 247L162 232"/>
<path class="tree-edge" d="M346 254L328 234"/>
<path class="tree-edge" d="M662 244L673 218"/>
<path class="tree-edge is-rebuilt" d="M182 247L184 217"/>
<path class="tree-edge" d="M662 244L639 224"/>
<path class="tree-edge" d="M346 254L350 224"/>
<path class="tree-edge is-rebuilt" d="M246 256L257 226"/>
<path class="tree-edge is-rebuilt" d="M310 272L303 240"/>
<path class="tree-edge" d="M596 268L629 246"/>
<path class="tree-edge is-rebuilt" d="M310 272L279 247"/>
<path class="tree-edge" d="M596 268L577 239"/>
<path class="tree-edge" d="M712 262L742 241"/>
<path class="tree-edge" d="M776 252L777 216"/>
<path class="tree-edge" d="M690 253L696 229"/>
<path class="tree-edge is-rebuilt" d="M246 256L213 227"/>
<path class="tree-edge" d="M462 268L449 233"/>
<path class="tree-edge" d="M596 268L607 232"/>
<path class="tree-edge" d="M776 252L807 229"/>
<path class="tree-edge" d="M462 268L476 231"/>
<path class="tree-edge is-rebuilt" d="M162 232L162 206"/>
<path class="tree-edge" d="M712 262L721 216"/>
<path class="tree-edge" d="M742 241L751 212"/>
<path class="tree-edge" d="M639 224L641 200"/>
<path class="tree-edge" d="M449 233L422 236"/>
<path class="tree-edge" d="M673 218L665 195"/>
<path class="tree-edge" d="M412 284L396 236"/>
<path class="tree-edge" d="M522 280L552 238"/>
<path class="tree-edge" d="M807 229L800 205"/>
<path class="tree-edge" d="M476 231L509 228"/>
<path class="tree-edge" d="M577 239L585 213"/>
<path class="tree-edge is-rebuilt" d="M303 240L290 219"/>
<path class="tree-edge" d="M350 224L332 199"/>
<path class="tree-edge is-rebuilt" d="M162 232L137 212"/>
<path class="tree-edge" d="M476 231L462 211"/>
<path class="tree-edge is-rebuilt" d="M257 226L249 198"/>
<path class="tree-edge" d="M673 218L697 197"/>
<path class="tree-edge" d="M396 236L390 212"/>
<path class="tree-edge is-rebuilt" d="M249 198L224 198"/>
<path class="tree-edge" d="M449 233L433 213"/>
<path class="tree-edge" d="M369 244L362 193"/>
<path class="tree-edge" d="M807 229L825 212"/>
<path class="tree-edge is-rebuilt" d="M213 227L201 184"/>
<path class="tree-edge is-rebuilt" d="M290 219L276 197"/>
<path class="tree-edge" d="M509 228L540 216"/>
<path class="tree-edge" d="M332 199L308 198"/>
<path class="tree-edge is-rebuilt" d="M184 217L177 177"/>
<path class="tree-edge" d="M665 195L682 176"/>
<path class="tree-edge" d="M751 212L759 183"/>
<path class="tree-edge" d="M641 200L653 173"/>
<path class="tree-edge" d="M476 231L496 204"/>
<path class="tree-edge" d="M585 213L601 193"/>
<path class="tree-edge" d="M777 216L784 177"/>
<path class="tree-edge is-rebuilt" d="M162 206L152 177"/>
<path class="tree-edge" d="M601 193L629 175"/>
<path class="tree-edge is-rebuilt" d="M137 212L110 212"/>
<path class="tree-edge" d="M697 197L719 180"/>
<path class="tree-edge is-rebuilt" d="M137 212L125 187"/>
<path class="tree-edge" d="M825 212L850 215"/>
<path class="tree-edge is-rebuilt" d="M276 197L259 173"/>
<path class="tree-edge" d="M577 239L574 187"/>
<path class="tree-edge" d="M462 211L455 184"/>
<path class="tree-edge" d="M800 205L817 177"/>
<path class="tree-edge" d="M496 204L519 193"/>
<path class="tree-edge" d="M825 212L840 189"/>
<path class="tree-edge" d="M653 173L669 154"/>
<path class="tree-edge" d="M308 198L304 173"/>
<path class="tree-edge" d="M433 213L413 190"/>
<path class="tree-edge is-rebuilt" d="M201 184L208 158"/>
<path class="tree-edge" d="M682 176L693 154"/>
<path class="tree-edge" d="M362 193L360 160"/>
<path class="tree-edge" d="M413 190L396 171"/>
<path class="tree-edge is-rebuilt" d="M249 198L237 158"/>
<path class="tree-edge" d="M332 199L331 156"/>
<path class="tree-edge" d="M496 204L478 168"/>
<path class="tree-edge" d="M601 193L596 167"/>
<path class="tree-edge" d="M719 180L744 153"/>
<path class="tree-edge is-rebuilt" d="M110 212L80 220"/>
<path class="tree-edge" d="M653 173L644 140"/>
<path class="tree-edge" d="M719 180L718 153"/>
<path class="tree-edge" d="M850 215L868 198"/>
<path class="tree-edge" d="M304 173L282 155"/>
<path class="tree-edge" d="M850 215L880 220"/>
<path class="tree-edge" d="M519 193L545 170"/>
<path class="tree-edge" d="M574 187L570 160"/>
<path class="tree-edge is-rebuilt" d="M259 173L257 144"/>
<path class="tree-edge" d="M455 184L445 156"/>
<path class="tree-edge" d="M519 193L512 166"/>
<path class="tree-edge" d="M331 156L306 147"/>
<path class="tree-edge" d="M396 171L392 144"/>
<path class="tree-edge" d="M331 156L340 133"/>
<path class="tree-edge" d="M596 167L613 132"/>
<path class="tree-edge" d="M445 156L418 149"/>
<path class="tree-edge" d="M392 144L373 129"/>
<path class="tree-edge" d="M512 166L533 149"/>
<path class="tree-edge" d="M478 168L483 137"/>
<path class="tree-edge" d="M512 166L509 141"/>
<path class="tree-edge" d="M570 160L575 133"/>
<path class="tree-edge" d="M483 137L456 128"/>
<path class="tree-edge" d="M418 149L412 126"/>
<path class="tree-edge" d="M533 149L549 123"/>
<path class="tree-edge" d="M483 137L497 116"/>
<path class="tree-edge" d="M509 141L522 120"/>
<circle class="tree-node" cx="494" cy="486" r="4.5"/>
<circle class="tree-node" cx="490" cy="446" r="4.5" data-parent="0"/>
<circle class="tree-node" cx="487" cy="408" r="4.5" data-parent="1"/>
<circle class="tree-node" cx="458" cy="366" r="4.5" data-parent="2"/>
<circle class="tree-node" cx="418" cy="328" r="4.5" data-parent="3"/>
<circle class="tree-node" cx="368" cy="296" r="4.5" data-parent="4"/>
<circle class="tree-node is-rebuilt is-changed" cx="310" cy="272" r="4.5" data-parent="5"/>
<circle class="tree-node is-rebuilt" cx="246" cy="256" r="4.5" data-parent="6"/>
<circle class="tree-node is-rebuilt" cx="182" cy="247" r="4.5" data-parent="7"/>
<circle class="tree-node" cx="484" cy="358" r="4.5" data-parent="2"/>
<circle class="tree-node" cx="470" cy="312" r="4.5" data-parent="9"/>
<circle class="tree-node" cx="462" cy="268" r="4.5" data-parent="10"/>
<circle class="tree-node" cx="512" cy="322" r="4.5" data-parent="9"/>
<circle class="tree-node" cx="522" cy="280" r="4.5" data-parent="12"/>
<circle class="tree-node" cx="534" cy="404" r="4.5" data-parent="1"/>
<circle class="tree-node" cx="570" cy="356" r="4.5" data-parent="14"/>
<circle class="tree-node" cx="604" cy="312" r="4.5" data-parent="15"/>
<circle class="tree-node" cx="652" cy="280" r="4.5" data-parent="16"/>
<circle class="tree-node" cx="712" cy="262" r="4.5" data-parent="17"/>
<circle class="tree-node" cx="776" cy="252" r="4.5" data-parent="18"/>
<circle class="tree-node" cx="412" cy="284" r="4.5" data-parent="4"/>
<circle class="tree-node" cx="346" cy="254" r="4.5" data-parent="5"/>
<circle class="tree-node" cx="596" cy="268" r="4.5" data-parent="16"/>
<circle class="tree-node" cx="662" cy="244" r="4.5" data-parent="17"/>
<circle class="tree-node" cx="690" cy="253" r="3.5" data-parent="23"/>
<circle class="tree-node" cx="369" cy="244" r="3.5" data-parent="21"/>
<circle class="tree-node is-rebuilt" cx="162" cy="232" r="3.5" data-parent="8"/>
<circle class="tree-node" cx="328" cy="234" r="3.5" data-parent="21"/>
<circle class="tree-node" cx="673" cy="218" r="3.5" data-parent="23"/>
<circle class="tree-node is-rebuilt" cx="184" cy="217" r="3.5" data-parent="8"/>
<circle class="tree-node" cx="639" cy="224" r="3.5" data-parent="23"/>
<circle class="tree-node" cx="350" cy="224" r="3.5" data-parent="21"/>
<circle class="tree-node is-rebuilt" cx="257" cy="226" r="3.5" data-parent="7"/>
<circle class="tree-node is-rebuilt" cx="303" cy="240" r="3.5" data-parent="6"/>
<circle class="tree-node" cx="629" cy="246" r="3.5" data-parent="22"/>
<circle class="tree-node is-rebuilt" cx="279" cy="247" r="3.5" data-parent="6"/>
<circle class="tree-node" cx="577" cy="239" r="3.5" data-parent="22"/>
<circle class="tree-node" cx="742" cy="241" r="3.5" data-parent="18"/>
<circle class="tree-node" cx="777" cy="216" r="3.5" data-parent="19"/>
<circle class="tree-node" cx="696" cy="229" r="3.5" data-parent="24"/>
<circle class="tree-node is-rebuilt" cx="213" cy="227" r="3.5" data-parent="7"/>
<circle class="tree-node" cx="449" cy="233" r="3.5" data-parent="11"/>
<circle class="tree-node" cx="607" cy="232" r="3.5" data-parent="22"/>
<circle class="tree-node" cx="807" cy="229" r="3.5" data-parent="19"/>
<circle class="tree-node" cx="476" cy="231" r="3.5" data-parent="11"/>
<circle class="tree-node is-rebuilt" cx="162" cy="206" r="3.5" data-parent="26"/>
<circle class="tree-node" cx="721" cy="216" r="3.5" data-parent="18"/>
<circle class="tree-node" cx="751" cy="212" r="3.5" data-parent="37"/>
<circle class="tree-node" cx="641" cy="200" r="3.5" data-parent="30"/>
<circle class="tree-node" cx="422" cy="236" r="3.5" data-parent="41"/>
<circle class="tree-node" cx="665" cy="195" r="3.5" data-parent="28"/>
<circle class="tree-node" cx="396" cy="236" r="3.5" data-parent="20"/>
<circle class="tree-node" cx="552" cy="238" r="3.5" data-parent="13"/>
<circle class="tree-node" cx="800" cy="205" r="3.5" data-parent="43"/>
<circle class="tree-node" cx="509" cy="228" r="3.5" data-parent="44"/>
<circle class="tree-node" cx="585" cy="213" r="3.5" data-parent="36"/>
<circle class="tree-node is-rebuilt" cx="290" cy="219" r="3.5" data-parent="33"/>
<circle class="tree-node" cx="332" cy="199" r="3.5" data-parent="31"/>
<circle class="tree-node is-rebuilt" cx="137" cy="212" r="3.5" data-parent="26"/>
<circle class="tree-node" cx="462" cy="211" r="3.5" data-parent="44"/>
<circle class="tree-node is-rebuilt" cx="249" cy="198" r="3.5" data-parent="32"/>
<circle class="tree-node" cx="697" cy="197" r="3.5" data-parent="28"/>
<circle class="tree-node" cx="390" cy="212" r="3.5" data-parent="51"/>
<circle class="tree-node is-rebuilt" cx="224" cy="198" r="3.5" data-parent="60"/>
<circle class="tree-node" cx="433" cy="213" r="3.5" data-parent="41"/>
<circle class="tree-node" cx="362" cy="193" r="3.5" data-parent="25"/>
<circle class="tree-node" cx="825" cy="212" r="3.5" data-parent="43"/>
<circle class="tree-node is-rebuilt" cx="201" cy="184" r="3.5" data-parent="40"/>
<circle class="tree-node is-rebuilt" cx="276" cy="197" r="3.5" data-parent="56"/>
<circle class="tree-node" cx="540" cy="216" r="3.5" data-parent="54"/>
<circle class="tree-node" cx="308" cy="198" r="3.5" data-parent="57"/>
<circle class="tree-node is-rebuilt" cx="177" cy="177" r="3.5" data-parent="29"/>
<circle class="tree-node" cx="682" cy="176" r="3.5" data-parent="50"/>
<circle class="tree-node" cx="759" cy="183" r="3.5" data-parent="47"/>
<circle class="tree-node" cx="653" cy="173" r="3.5" data-parent="48"/>
<circle class="tree-node" cx="496" cy="204" r="3.5" data-parent="44"/>
<circle class="tree-node" cx="601" cy="193" r="3.5" data-parent="55"/>
<circle class="tree-node" cx="784" cy="177" r="3.5" data-parent="38"/>
<circle class="tree-node is-rebuilt" cx="152" cy="177" r="3.5" data-parent="45"/>
<circle class="tree-node" cx="629" cy="175" r="3.5" data-parent="76"/>
<circle class="tree-node is-rebuilt" cx="110" cy="212" r="3.5" data-parent="58"/>
<circle class="tree-node" cx="719" cy="180" r="3.5" data-parent="61"/>
<circle class="tree-node is-rebuilt" cx="125" cy="187" r="3.5" data-parent="58"/>
<circle class="tree-node" cx="850" cy="215" r="3.5" data-parent="66"/>
<circle class="tree-node is-rebuilt" cx="259" cy="173" r="3.5" data-parent="68"/>
<circle class="tree-node" cx="574" cy="187" r="3.5" data-parent="36"/>
<circle class="tree-node" cx="455" cy="184" r="3.5" data-parent="59"/>
<circle class="tree-node" cx="817" cy="177" r="3.5" data-parent="53"/>
<circle class="tree-node" cx="519" cy="193" r="3.5" data-parent="75"/>
<circle class="tree-node" cx="840" cy="189" r="3.5" data-parent="66"/>
<circle class="tree-node" cx="669" cy="154" r="3.5" data-parent="74"/>
<circle class="tree-node" cx="304" cy="173" r="3.5" data-parent="70"/>
<circle class="tree-node" cx="413" cy="190" r="3.5" data-parent="64"/>
<circle class="tree-node is-rebuilt" cx="208" cy="158" r="3.5" data-parent="67"/>
<circle class="tree-node" cx="693" cy="154" r="3.5" data-parent="72"/>
<circle class="tree-node" cx="360" cy="160" r="3.5" data-parent="65"/>
<circle class="tree-node" cx="396" cy="171" r="3.5" data-parent="92"/>
<circle class="tree-node is-rebuilt" cx="237" cy="158" r="3.5" data-parent="60"/>
<circle class="tree-node" cx="331" cy="156" r="3.5" data-parent="57"/>
<circle class="tree-node" cx="478" cy="168" r="3.5" data-parent="75"/>
<circle class="tree-node" cx="596" cy="167" r="3.5" data-parent="76"/>
<circle class="tree-node" cx="744" cy="153" r="3.5" data-parent="81"/>
<circle class="tree-node is-rebuilt" cx="80" cy="220" r="3.5" data-parent="80"/>
<circle class="tree-node" cx="644" cy="140" r="3.5" data-parent="74"/>
<circle class="tree-node" cx="718" cy="153" r="3.5" data-parent="81"/>
<circle class="tree-node" cx="868" cy="198" r="3.5" data-parent="83"/>
<circle class="tree-node" cx="282" cy="155" r="3.5" data-parent="91"/>
<circle class="tree-node" cx="880" cy="220" r="3.5" data-parent="83"/>
<circle class="tree-node" cx="545" cy="170" r="3.5" data-parent="88"/>
<circle class="tree-node" cx="570" cy="160" r="3.5" data-parent="85"/>
<circle class="tree-node is-rebuilt" cx="257" cy="144" r="3.5" data-parent="84"/>
<circle class="tree-node" cx="445" cy="156" r="3.5" data-parent="86"/>
<circle class="tree-node" cx="512" cy="166" r="3.5" data-parent="88"/>
<circle class="tree-node" cx="306" cy="147" r="3.5" data-parent="98"/>
<circle class="tree-node" cx="392" cy="144" r="3.5" data-parent="96"/>
<circle class="tree-node" cx="340" cy="133" r="3.5" data-parent="98"/>
<circle class="tree-node" cx="613" cy="132" r="3.5" data-parent="100"/>
<circle class="tree-node" cx="418" cy="149" r="3.5" data-parent="111"/>
<circle class="tree-node" cx="373" cy="129" r="3.5" data-parent="114"/>
<circle class="tree-node" cx="533" cy="149" r="3.5" data-parent="112"/>
<circle class="tree-node" cx="483" cy="137" r="3.5" data-parent="99"/>
<circle class="tree-node" cx="509" cy="141" r="3.5" data-parent="112"/>
<circle class="tree-node" cx="575" cy="133" r="3.5" data-parent="109"/>
<circle class="tree-node" cx="456" cy="128" r="3.5" data-parent="120"/>
<circle class="tree-node" cx="412" cy="126" r="3.5" data-parent="117"/>
<circle class="tree-node" cx="549" cy="123" r="3.5" data-parent="119"/>
<circle class="tree-node" cx="497" cy="116" r="3.5" data-parent="120"/>
<circle class="tree-node" cx="522" cy="120" r="3.5" data-parent="121"/>
<g class="tree-count is-rebuilt"><text x="230" y="424" text-anchor="middle">25</text><text x="230" y="450" text-anchor="middle">rebuilt</text></g>
<g class="tree-count"><text x="760" y="424" text-anchor="middle">103</text><text x="760" y="450" text-anchor="middle">reused</text></g>
</svg>
</figure>

:::::: tree-notes
::: tree-note
### One code database

Proofs, compiled functions, and test results are stored together. A new worktree
starts from a copy, with everything already proven.
:::

::: tree-note
### Perfect caching

Change a function and only the tests that can reach it run again. Every other
result is still valid, so Strat reuses it.
:::

::: tree-note
### Native codegen

Strat compiles and links straight to native machine code and WebAssembly,
without waiting for a C compiler.
:::
::::::
:::::::

::::::: {#get-started .start}
:::::: start-lead
## Install Strat

``` {.sh .command}
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh
```

`install.sh` verifies the release archive against `SHA256SUMS` and installs
`~/.strat/bin/strat` for Linux (glibc on x86-64 or musl on x86-64 and ARM64) and macOS (ARM64).
On Windows (x86-64 and ARM64), use the [PowerShell installer](https://github.com/skylerberg/strat#windows-x86-64-and-arm64).
Proofs require Z3 5.3.3. The glibc release needs glibc 2.34 or later.

``` {.sh .commands}
strat new hello
cd hello
strat run
```

[Read the guide](/guide.html){.button} [View on GitHub](https://github.com/skylerberg/strat){.button .secondary}
::::::
:::::::
