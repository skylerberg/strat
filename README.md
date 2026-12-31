# Strat

Strat is a statically verified programming language. This repository holds
its compiler, which is written in Strat, its standard library, and tools
written in Strat.

## Installing the compiler

```sh
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh
```

`install.sh` downloads the latest release from GitHub, checks the archive
against the release's `SHA256SUMS`, and installs the compiler as
`~/.strat/bin/strat` and its standard library under
`~/.strat/share/strat/standard`. Releases support Linux with glibc 2.34 or later on x86-64,
Linux with musl on x86-64 and ARM64, macOS on ARM64, and Windows on both CPUs. Put
`~/.strat/bin` on `PATH`.

| Option | Default |
|---|---|
| `--version TAG` | The latest release |
| `--archive FILE --sha256 HASH` | Install a local archive with its original release name and expected digest. |
| `--prefix DIRECTORY` | `STRAT_HOME`, else `~/.strat` |

Pass an option to the piped script after `sh -s --`:

```sh
curl -fsSL https://raw.githubusercontent.com/skylerberg/strat/main/install.sh | sh -s -- --version v0.0.11
```

Run the script again to upgrade. `strat install` installs a program into the
same `bin` directory, which `STRAT_HOME` also moves.

The compiler generates and links machine code itself, including the scheduler
and test runner. You can check, build, run, test, and install Strat programs
without a C compiler. Each release includes native bindings for
`standard.sqlite`. Programs that use them need the SQLite shared library.

Packages that supply C code or bind C headers need `clang` or `cc` on `PATH`,
or the compiler named by `STRAT_CC`. Strat builds its own compiler from source
without a C compiler. The compiler proves programs with Z3
5.3.3, `z3` on `PATH` or the one that `STRAT_Z3` names.

## Windows x86-64 and ARM64

Run the PowerShell installer from a checkout. The installer verifies the
archive against the release's `SHA256SUMS` before replacing the compiler
and standard library.

```powershell
.\install.ps1
$env:Path = "$HOME\.strat\bin;$env:Path"
strat build hello.strat
.\hello.exe
```

Use `-Version TAG` to select a release and `-Prefix DIRECTORY` to change
the installation directory. The default is `STRAT_HOME` or
`$HOME\.strat`. The installer selects `windows-x86_64` or `windows-arm64`
for the host CPU.
Install [Z3 5.3.3](https://github.com/Z3Prover/z3/releases/tag/z3-5.3.3)
and put its `bin` directory on `PATH` for proofs.

The Windows compiler emits PE32+ executables. The standard library uses
the system's `winsqlite3.dll`. To compile C companions, set `STRAT_CC` to the full path of
`x86_64-w64-mingw32-clang.exe` or `aarch64-w64-mingw32-clang.exe` from
the corresponding UCRT distribution of
[LLVM-MinGW](https://github.com/mstorsjo/llvm-mingw/releases).

To cross-compile from Linux or macOS, use `strat build --target windows-x86_64`
or `strat build --target windows-arm64`.
For packages with C code, run the build under `tools/release/windows.sh`
from the repository root. The script downloads the pinned LLVM-MinGW
toolchain, SQLite header and Windows import library into `_build`.

To check the standard library's Windows bindings from a cross-compilation
host, run these commands from the repository root.

```sh
strat build --skip-proofs -C tools/strat-declarations -o "$PWD/_build/strat-declarations"
tools/release/windows.sh _build/strat-declarations "$PWD" --windows
```

The check compares the selected declarations against the Windows headers
and import libraries for both architectures. LLVM-MinGW’s driver headers
support only x86-64 among these targets, so the check compares the shared
`RtlGetVersion` signature once and verifies both import libraries.
The manual benchmark in
`tools/socket_readiness_benchmark.strat` measures TCP round trips while
other tasks wait for connections on idle listeners. Set `STRAT_WORKERS=2`
to compare runs with the same worker count.

## Running WebAssembly

`strat run --target wasm32-wasi` and `strat test --target wasm32-wasi` use
Node.js with WASI Preview 1. A WASI build needs no C compiler. Set
`STRAT_WASM_RUNNER` to an executable to run programs with another host.
The test runner uses Node.js for test discovery, output capture and time limits.

```sh
strat test --target wasm32-wasi -o tests.wasm
strat test --target wasm32-wasi --run-binary tests.wasm
```

The Node.js host passes the environment and preopens the working directory
as `.` and the filesystem root as `/`. Run only trusted code. A different host
can supply a narrower set of preopened directories.

A WASI program cannot run tasks. A build refuses a program that reaches
`concurrent`, or that suspends under `tasks.SeededTasks`.

WASI Preview 1 omits Unix mode bits. For WASI filesystem metadata,
`permissions.is_synthetic()` returns true. The virtual mode is `0755` for
directories and `0644` otherwise. These modes convey no host access rights.
`files.copy` skips synthetic modes and `files.set_permissions` returns
`SystemError.Unsupported`.

### Browser libraries

See the [Web platform coverage and usage guide](design/web-platform.md) for supported APIs and remaining gaps.

Use `strat build --target wasm32-browser` in a package with a `[browser]`
table. For example, put this in `strat.toml`.

```toml
[package]
name = "image"
strat = "0.1"

[browser]
exports = ["invert"]
```

Define each export in `root.strat`. A library needs no `main`.

```strat
public fun invert(bytes: List[UInt8]) -> List[UInt8] {
  bytes.map(fun(byte) { 255 - byte })
}
```

Deploy `image.mjs` and `image.wasm` together. Serve Wasm as
`application/wasm` for streaming compilation. TypeScript resolves
`image.d.mts` beside the ES module. With `-o`, give the output a `.wasm`
extension. The other two files take the same base name. Use
`strat build --verbose --target wasm32-browser` to see the compiler,
standard library, build profile and paths of all three artifacts.

```js
import { instantiate } from './image.mjs'

const image = await instantiate(await fetch('./image.wasm'))
const pixels = image.invert(new Uint8Array([0, 128, 255]))
```

The factory also accepts an `ArrayBuffer` or a compiled
`WebAssembly.Module`. Each instance owns its memory. Use a worker for
computations that could block the UI. Load only matching, trusted files.
The raw module exposes memory and private runtime functions to its loader.

Export public monomorphic functions with no caller preconditions. Use a
Strat wrapper to validate inputs before calling a function with `requires`.
The loader checks arity, types and ranges. It copies byte arrays and
strings in both directions. Strings must contain valid Unicode scalar
values. Use `bigint` for 64-bit integers, `number` for narrower integers,
`boolean` for `Bool`, `string` for `String` and `Uint8Array` for
`List[UInt8]` and `Array[UInt8, N]`. The loader checks that a fixed array
argument has exactly `N` bytes before entering Wasm. A `Unit` result
returns `undefined`.

A browser export can return an `Option`, a `Result`, or a public
monomorphic sum with no payloads. The loader returns an object with
a `tag` field. `Some` and `Ok` use the tags `some` and `ok` and carry
`value`. `None` uses `none`. `Err` uses `err` and carries `error`.
Fieldless variants keep their declared names. Payloads can be nested
outcomes, supported values or declared handles. Dispose returned handles
as usual. A suspending export resolves its promise with the outcome,
including an `Err`. A returned error does not undo mutations or moves.

A public monomorphic record with scalar, text, byte or numeric list fields can be a
browser result. A list of these records becomes a JavaScript array.
The loader copies each field into a fresh object and the declarations
preserve field names. An opaque record must use a declared handle.
Records with proof fields and records containing handles are excluded.

A returned list of fixed-width integers or floats becomes a copied
JavaScript typed array of the same element type. For example, a list of
mesh coordinates in `List[Float32]` becomes a `Float32Array`. The 64-bit
integer lists use `BigInt64Array` and `BigUint64Array`. A numeric list
parameter still requires byte elements.

`Float32` and `Float64` use JavaScript `number`. Both accept signed zero,
infinities and NaNs. The boundary rounds `Float32` to binary32 with ties
to even. Overflow can produce infinity and underflow can produce signed
zero. Use integer bits if the application must preserve a NaN payload.

A call that can suspend returns a Promise. Such modules require WebAssembly
JavaScript Promise Integration (JSPI). The factory checks for JSPI before
initialization. Once an export parks on a pending operation, another
export can enter the instance. Calling back into the instance during
argument validation, a running import or a reserved resumption throws
`Reentrant Strat call`. Independent calls can finish in any order.
A synchronous call still returns synchronously. An escaping panic, trap
or host exception invalidates the instance and rejects all pending calls
with the same error. Instantiate a fresh copy to recover. A Strat panic
includes a backtrace.

The host supplies console output, clocks, timers, randomness, platform
information and the local time zone. The `browser.fetch` capability takes
a URL, a byte limit and a timeout in milliseconds. It performs a same-origin
HTTP GET, omits credentials and rejects redirects. HTTP error statuses
are responses. Network errors, timeout, cancellation and excess body size
produce `FetchError` values. The default provider on other targets returns
`Unsupported`. Native files, sockets, processes and main-thread holds
are unavailable in the browser.

`concurrent` tasks share memory and run cooperatively on one JS thread.
A task can suspend on timers, Fetch, channels, locks and joins. Each
active branch has a separate 8 MiB shadow stack. Bound the number of
simultaneously suspended branches in a large fan-out. Use
`tasks.suspend()` to give control back to the event loop during long work.

To call JavaScript, declare a foreign function from
`"strat_application"` in a package with a `[foreign]` table. Declare
`can system.foreign_io` unconditionally. The function can take read-only
byte lists, booleans, integers and floats and return a scalar or
`Unit`. The loader copies list arguments and validates scalar results.
Application imports cannot declare postconditions. A `foreign nonblocking`
function must complete synchronously. A `foreign fun` can suspend and
receives an extra trailing `AbortSignal`. It can return a value or a
Promise of that value. Its callers require JSPI even for an immediate
answer. For `Unit`, return `undefined`.

Check the signal before starting work. On cancellation, stop external
effects and promptly return a valid result for the declared type. The
Strat wrapper can use `tasks.is_cancelled()` to interpret that result.
A callback that ignores cancellation can delay its group. A thrown
exception, rejection or invalid result invalidates the instance.

Encapsulate the call in a capability provider to substitute
a fake in tests. For example, a drawing provider can submit one batch of
commands per call.

```text
foreign nonblocking fun draw(commands: List[UInt8]) -> UInt32 from "strat_application"
  can system.foreign_io
```

```js
const canvas = await instantiate(await fetch('./canvas.wasm'), {
  application: {
    draw(commands) {
      render(commands)
      return commands.length
    }
  }
})
```

`strat test --target wasm32-browser` runs tests in Node with a fresh
instance per test and an external timeout. Use a Node version with JSPI
for tests that suspend. Test browser-only APIs in a browser. The
[design and verification notes](design/browser-wasm-plan.md) describe
the ABI and the local browser checks.

#### Web applications

The [browser workbench](examples/browser-workbench/) exercises input,
drawing, editing, WebGL, audio, MIDI, storage and a local WebRTC call.
Build it with `strat build --target wasm32-browser -C examples/browser-workbench`.
Serve `examples/` over loopback HTTP to open both examples. See the
[browser application plan and test matrix](design/browser-applications.md).

[The task manager](examples/browser-tasks/) renders and updates a form and
a list in Strat while a second task fetches the heading. Build it with
`strat build --target wasm32-browser -C examples/browser-tasks` and serve
that directory over HTTP. The application uses JSPI. A page supplies an
empty container outside a form and gives the instance
exclusive use of its contents.

```js
import { instantiate } from './board.mjs'

const lifetime = new AbortController()
const board = await instantiate(await fetch('./board.wasm'), {
  root: document.querySelector('main'),
  signal: lifetime.signal
})
const completion = board.start()
```

The options object includes application callbacks under `application` and
configures retained Web APIs. The example mounts before its first
suspension. Its Promise settles when the loop exits. Call `board.stop()`
and await `completion` before starting again. Aborting the signal instead
terminates the whole instance, rejects pending calls and frees browser
resources. A fatal failure performs the same cleanup.

The [browser module](standard/browser.strat) declares capabilities, command
variants and event payloads. The default providers return `Unsupported` on
native and WASI targets. Tests can use `provide` to substitute a provider.

- `browser.Dom` groups synchronous operations. Mount once, push commands
  into a `browser.Batch`, then call `browser.apply`. The application assigns
  node and listener IDs. Zero identifies the root node. Attach new nodes
  in the same batch. An append or insertion moves an existing node.
  Removing a subtree releases its IDs, listeners and queued events.
  `SetText` updates text nodes. `Value` preserves the caret when the
  value is unchanged. Group layout reads before writes when possible.
- The [DOM host](standard/system/browser/dom/apply.js) uses browser element,
  namespace, attribute and CSS APIs. Use `Element` for HTML and `ElementNs`
  for SVG or MathML. `SetStyle` takes a CSS property name, including custom
  properties, a value and an `important` flag. Use `ShowDialog` and
  `CloseDialog` to control a dialog. Links accept relative URLs, HTTP,
  HTTPS, mailto and tel. The host adds `noopener noreferrer` and prevents
  native form submission. Rejected commands leave the DOM unchanged.
  A browser exception during mutation unmounts the root.
- Set `onDomError` in the factory options to receive a diagnostic in a
  microtask after a failed DOM batch. The `phase` is `validation` when the
  host rejected the batch before applying it, or `mutation` when a browser
  exception forced an unmount. Each diagnostic carries a `reason`. When
  available, `index` is the zero-based command position, `command` names
  the variant and `node` and `listener` identify the operands. The callback
  receives no application text or exception messages.
- `browser.Resources` grants `apply_resources` for batches with resource
  attributes such as `src`, `srcset` and `poster`, stylesheets and CSS
  values that may load resources. Use a Content Security Policy to
  restrict network origins. A mount shares the host document's CSS and
  origin. Treat application code and the hosting page as trusted.
- `browser.UnsafeDom` grants `apply_unsafe` for trusted markup, scripts,
  custom elements, embedded documents and handler attributes. Never pass
  untrusted commands or markup to this provider. `AppendHtml` inserts
  markup at the end of an element. The inserted descendants have no
  Strat IDs. Use the same capability for subsequent changes to nodes
  created by an unsafe batch.
- `EventKind.Named` subscribes to a DOM event by name. The event
  includes the listener ID, timestamp, phase, target, current target
  and related target. Only managed nodes have IDs. `detail` carries
  form, key, pointer, wheel, composition, data transfer, editing or
  custom event data. `input` adds keyboard, pointer or touch data.
  Modifier bits represent Shift, Control, Alt and Meta from low to
  high. `modifier_states` lists the active standard modifiers.
- Listener flags take effect during dispatch. Use
  `Command.ListenerRules` after `AddListener` to install or replace
  up to 256 rules. An empty list clears the rules. Match a key value,
  physical code, changed button or held button mask with exact modifier
  bits. `InputCondition.Modifier` tests a named modifier independently.
  Each matching rule can prevent the default action, stop propagation
  or stop subsequent listeners on the same target as well. Passive
  listeners cannot prevent the default action.
- `browser.next_event` suspends with JSPI. A synchronous host can supply
  `onEvents` and call an export that drains `browser.try_next_event`
  until it returns `Ok(None)`. Choose one consumer. Each queue admits
  one waiter and coalesces adjacent pointer moves, mouse moves, scrolls
  and resizes for the same listener, target and pointer. The queue
  reports `Overflow` beyond 256 entries or 1 MiB. Remount to
  resynchronize. Unmounting wakes a pending event wait with `Closed`.
  Handle that result as the end of the event loop. Await the running
  export after unmounting before mounting another session. Calling
  `expect` on the closed queue panics and fails the instance.
- For games, request `browser.pointer_lock(Some(canvas), false)` during
  a user gesture. Pass `true` to request unadjusted movement. Observe
  `pointerlockchange` on the document with `watch_page`. Read
  `pointer_lock_element()` to identify the locked node after Escape.
  Release the lock with `pointer_lock(None, false)`. Pointer capture
  is separate. Check `has_pointer_capture` for the pointer ID.
- `Input.Pointer` sums relative motion across adjacent moves.
  Use `movement_x` and `movement_y` once per event for turning.
  For drawing, iterate `samples` in order. Each dispatch contributes
  its coalesced samples or the event itself. `predictions` belong
  only to the latest dispatch. `Input.Touches` reports current,
  target and changed contacts with signed identifiers.
- `browser.next_frame` suspends until the next animation frame and returns
  the browser timestamp in milliseconds. Requests in one frame can share
  a timestamp.
- `browser.fetch_request` grants HTTP methods, custom headers, optional
  bytes, CORS, credentials and redirects. Set these policies explicitly.
  The browser controls header visibility. Request metadata and response
  headers each have a 64 KiB limit. The caller limits the response body.
- `browser.Navigation` reads the current URL and manages same-origin
  history entries. The first `next_change()` or `try_next_change()`
  subscribes to browser history and fragment changes. Read `current`
  after a push or replacement. `stop_changes()` releases the listeners
  and wakes a pending wait with `Closed`. A later call starts a fresh
  queue. Grant `browser.HistoryChanges` to poll, wait and unsubscribe
  without granting history writes.
- `browser.Storage` needs a nonempty `storageNamespace` in the factory
  options. Keys and clear operations apply only to this namespace in the
  selected local or session area. The prefix separates applications that
  share an origin. Scripts on the same origin can access both areas.
- `browser.WebSocket` connects to same-origin endpoints. Grant
  `browser.connect_external` for additional secure WebSocket endpoints.
  Socket IDs belong to the instance. Copies share one connection. Send or close while a
  receive waits. Explicitly close each connection when finished. Closing
  invalidates every copy. A clean peer close yields `Ok(None)` after
  queued messages. A connection permits messages up to the caller's
  limit of at most 16 MiB. Incoming queues and outgoing buffered bytes
  are bounded. An incoming overflow closes the connection. On outgoing
  overflow the caller can retry later. Instance teardown closes remaining
  connections.

#### Element observations

Grant individual observation capabilities or the `browser.Observations`
group. Each registration targets a mounted element and returns a
`browser.Subscription`. An instance supports 256 live subscriptions.

- `observe_resize(node, box)` reports the content rectangle and a list of
  inline and block sizes for the requested box. Choose `Content`,
  `Border` or `DevicePixelContent`. The last reports sizes in device
  pixels. The content rectangle remains in CSS pixels.
- `observe_intersection(node, browser.viewport_intersection)` tracks
  visibility in the viewport. `IntersectionOptions` also accepts a
  mounted ancestor as the root, a root margin and up to 1,024 thresholds
  between zero and one. Observations include the ratio, intersection
  flag, timestamp, element and intersection rectangles and optional
  root bounds.
- `observe_mutations(node, options)` reports ordered batches of child
  counts, attribute names and text changes on managed nodes. Select at
  least one kind. Set `subtree` to include descendants. A batch can
  contain up to 256 records.

Call `try_next_observation(subscription)` to poll or
`next_observation(subscription)` to suspend with JSPI. Each queue admits
one waiter. Another wait or poll while a wait is pending returns `Busy`.
Cancelling a wait leaves the subscription active. A synchronous host can
use `onEvents` to drain each queue until it returns `Ok(None)`. A queue
schedules a notification when it becomes nonempty. Adjacent resize and
intersection updates keep only the latest snapshot for the target.

Each queue holds up to 256 entries or 1 MiB. On `Overflow`, unsubscribe,
take a fresh snapshot and register again. `unsubscribe` is idempotent.
It disconnects the observer, discards queued updates and wakes a waiter
with `Closed`. All copies of the subscription become stale. Removing
the element, removing its intersection root or unmounting the application
has the same effect. The [browser checks](tools/wasm-check/subscriptions.mjs)
exercise these operations through both delivery modes.

#### Streaming HTTP and server-sent events

Grant `browser.Streaming` for incremental responses. The existing
`browser.fetch` and `browser.fetch_request` grants still return buffered
bodies. All three use the same Fetch reader. Requests still take an
optional byte list as their body.

Use `browser.with_response(request, limits, receive)` for scoped access.
The callback receives the HTTP status, visible headers, final URL,
redirect flag and a body as soon as the headers arrive. The helper closes
the body on both success and error. For a body that must outlive a call,
use `browser.open_response` and explicitly call `browser.close_body`.
Copies share one cursor. Close is idempotent and interrupts a pending read.

- `browser.StreamLimits` separates the header deadline, idle read timeout
  and optional total deadline in milliseconds. Only time spent waiting for
  a chunk counts toward the idle timeout. The total deadline includes
  pauses between reads. Set `max_bytes` to a cumulative byte limit or
  `None` for an open-ended stream.
- `browser.read_into(body, ref buffer, max_bytes)` appends up to a positive
  bound and returns the count. Clear the buffer between reads to reuse
  its capacity. A zero count means EOF and retires the handle. A later
  read returns `Closed`. A second simultaneous read returns `Busy`.
  Errors leave the buffer unchanged. Cancelling a pending read aborts the
  body. Each transfer copies at most 64 KiB into Wasm. An instance admits
  32 streaming responses and retains at most 16 MiB of unread chunk
  storage. An excessive suffix or cumulative body returns `TooLarge`.
- For SSE, check the response status and content type, then create a
  `browser.EventStream` with the response body, a line limit and a data
  limit in bytes. Call `events.next()` until it returns `Ok(None)`.
  It shares [the HTTP parser](standard/http.strat) with native clients.
  The data limit includes the newlines between successive data fields.
  Reconnection and replay are application decisions.

The [streaming example in the browser checks](tools/wasm-check/streaming.mjs)
renders the first event of a POST while the server waits for a separate
acknowledgement.

#### Browser files and downloads

Use `browser.open_file` with a file input or a current drop ticket to
open a selected file as a `browser.Blob`. An open file remains usable
after the selection changes. Removing the owning node closes the file
and its slices. Use `blob_from_bytes` to make an immutable Blob from
Strat bytes and a MIME type.

- `blob.size()` reports the byte count. `slice_blob(blob, start, end)`
  creates an independent handle to the half-open byte range. Both offsets
  must lie inside the file or at its end.
- `open_blob` starts a new cursor at the beginning of the Blob. Read it
  with `read_into` and release it with `close_body`, just like a Fetch
  response. `read_file` collects a selected file up to a byte limit.
- `object_url` returns a stable URL for a preview. `revoke_url` invalidates
  it. A later call creates a new URL. `download_blob` asks the browser to
  download through that URL. Success means the browser received the
  request. Keep the Blob open until the browser has consumed the URL.
- `close_blob` invalidates all copies of a handle, closes its readers
  and revokes its URL. Slices have their own lifetime. Instance teardown
  releases all remaining resources. An instance admits 128 live Blobs.

For a large download, call `begin_download` during a user gesture in
a secure context. The browser asks the user to choose the destination.
Handle `Unsupported` if the browser has no save picker and `Cancelled`
if the user dismisses it. No in-memory fallback runs automatically.
Check the HTTP status before copying a response. Abort the destination
if opening the source fails.

`browser.copy_to(body, destination)` transfers a Fetch or Blob body,
closes the source and commits the destination at EOF. It waits for
each write before pulling more input. A transfer failure cancels the
source and requests an abort of the destination. Cleanup preserves the
first error. An instance admits 16 live destinations.

For manual writes, `write_from` accepts up to 64 KiB per call. Advance
by the returned count. Call `finish` to commit or `abort` to abandon the
output. Once commit starts, an explicit abort returns `Busy`. Cancelling
a task during commit cannot guarantee rollback of an in-flight save.
The [download checks](tools/wasm-check/files.mjs) show both paths.

The shared `streams.copy_with` loop takes read and write callbacks with
independent capabilities. It validates byte counts, retries partial
writes and stops if a nonempty write makes no progress. Browser code
needs no native handle grants.

#### Persistent browser storage

Set a nonempty `storageNamespace` in the factory options for IndexedDB
and the origin private file system (OPFS). Use the same namespace to
reopen data across instances. A namespace separates application names
within an origin. Scripts on that origin still share access to the data.
These APIs suspend through JSPI.

**IndexedDB.** Use `browser.with_database(name, work)` for scoped access
or pair `open_database` with `close_database`. Each named database holds
one store of byte values under string keys. Copies of a handle share one
connection. Closing it cancels outstanding transactions and invalidates
all copies. An instance admits 16 open or opening connections.

- `read_records(database, keys, max_bytes)` reads a consistent snapshot in
  request order. The limit counts the sum of the value lengths. A
  missing key yields `None` and an empty value yields `Some([])`.
- `record_keys(database, after, max_keys)` returns keys in IndexedDB order.
  Start with `None` and pass the last key of a page to resume after it.
  A page holds between 1 and 1,024 requested keys.
- `commit_records(database, edits)` submits one read-write transaction.
  `Put` replaces or creates a record. `Insert` requires an absent key.
  `Remove` deletes a key. `Expect` compares the current value with an
  optional byte list. Use `Expect` followed by `Put` to prevent lost
  updates. A failed condition or duplicate insert returns `Conflict`
  and rolls back all edits. Success means the transaction completed.

The scope of `with_database` is a connection. Each read or batch has its
own transaction. The host executes edits in order without suspending
back into Strat between requests. Cancellation requests an abort while
the transaction is active. If commit has already begun, check the stored
state before retrying. A batch accepts up to 1,024 operations and 16 MiB
of encoded input. Read results allow up to 16 MiB of value bytes.
Keys and database names are limited to 1,024 UTF-8 bytes.

An 8 MiB value in `Expect` and another in `Put` exceed the batch limit
once the keys and framing are included. For large values, read a small
revision and the value in one snapshot. In one batch, compare the
revision with `Expect` and write both the new revision and the new
value. Every writer must advance the revision without reusing an older
one. On `Conflict`, read the pair again before merging changes.

**Private files.** Use a single filename within the namespace. Empty
names, dot segments, separators and NUL are invalid. `private_files`
returns sorted filenames up to the caller's limit or 1,024 files,
whichever is smaller. A larger listing returns `TooLarge`.

- `open_private_file(name)` returns a Blob. Use the same streaming reads
  and explicit cleanup as for a selected file. Missing files return
  `NotFound`.
- `begin_private_file(name)` returns a destination. Pass it to `copy_to`
  or use `write_from` and `finish`. An abort before commit preserves the
  previous contents. Creating a new file can leave an empty entry after
  abort. Close readers before replacing a file they still need.
- `remove_private_file(name)` removes one entry. Grant it separately
  when a client needs deletion. The `PrivateFiles` group includes it.

**Storage policy.** `storage_estimate()` returns optional usage and quota
estimates in bytes for the whole origin. `storage_persisted()` reports
the current retention policy. The separate `request_persistence` grant
lets an application ask the browser for persistent storage. A declined
request returns `Ok(false)`. Writes can still fail with `QuotaExceeded`.

The [storage checks](tools/wasm-check/persistence.mjs) demonstrate atomic
updates, rollback, cancellation and streaming private files.

#### Graphics, media and input

[The browser capabilities](standard/browser.strat) use typed values from
the modules below. Each call targets a mounted node by ID. The browser
owns the actual drawing contexts, streams and files. Removing a node or
unmounting the application releases its resources. Capability providers
can substitute for the browser in tests.

- [Canvas 2D](standard/browser/canvas.strat) uses `browser.draw` to submit
  a list of drawing commands in one call. A context keeps its transforms,
  clipping paths and styles between calls. Use `Save` and `Restore` to
  scope changes. `measure_text` uses the current font. `canvas_pixels` and
  `Pixels` exchange RGBA bytes from the top left. `encode_canvas` suspends
  while the browser encodes PNG, JPEG or WebP. Pass a quality from zero
  to one and a byte limit. A canvas that contains cross-origin images
  without permission can report `Denied` on readback.
- [WebGL](standard/browser/webgl.strat) uses `browser.render_gl` to submit
  WebGL 1 or 2 commands. Choose one context type per canvas. Assign
  program, buffer and texture IDs per context. Link shaders before use.
  Vertex data uses Float32, indices use UInt16, and attribute stride and
  offsets are bytes. Matrices are column-major. `Failed` gives the
  zero-based command index and the shader log or WebGL error. Commands
  before a failure can already have run. Delete resources when no longer
  needed. To opt into restoration, listen for `webglcontextlost` on the
  canvas with `prevent_default` enabled on a nonpassive listener. Suspend
  drawing on loss. Relink programs and upload buffers again on
  `webglcontextrestored` as in the [workbench](examples/browser-workbench/root.strat). `gl_pixels` reads RGBA from the bottom left. Read the drawing
  buffer before the browser composites it. Both graphics APIs limit
  pixel regions to 16,777,216 pixels.
- [Media](standard/browser/media.strat) uses `browser.play` to start
  playback, `media_control` to pause, seek and adjust playback, and
  `playback` to inspect the element. Use `browser.Resources` to set
  the source. Grant `browser.Capture` separately for microphone and
  camera input. `start_capture` attaches a stream to an audio or video
  element. Call `stop_capture` to cancel a pending request or stop its
  tracks. The browser may still show a permission prompt. A stream that
  arrives after cancellation is stopped immediately.
- [Clipboard](standard/browser/transfer.strat) operations accept plain
  text, HTML and PNG. Grant `read_clipboard` and `write_clipboard`
  independently. Read limits count bytes. Treat pasted markup and
  dropped URLs as untrusted input. Clipboard access, playback, capture
  and `fullscreen` depend on browser support, permissions, secure
  contexts and user activation. Handle `Denied` and `Unsupported`.
  Pass `Some(node)` to enter fullscreen and `None` to leave it.
- For drag and drop, register listeners and set `DragData` on the source
  and `DropEffect` on the destination. Prevent the default action on
  `DragOver` and `Drop`. `ClipboardData` sets synchronous copy and cut
  payloads. The host snapshots the transfer during dispatch. A
  `Detail.Transfer` includes text, HTML, URI list, MIME types and an
  optional file ticket. Pass the listener's node and ticket to
  `selected_files`, `open_file` or `read_file` before the next drop or paste on that
  node. A stale ticket returns `Closed`. Use `transfer.Source.Input` for
  a file input. A selection supports up to 256 files.
- [ARIA](standard/browser/aria.strat) maps typed roles, relationships and
  states to commands in an ordinary DOM batch. Prefer native controls
  and use ARIA to supply missing semantics. The task manager gives its
  inputs accessible names with `aria.attribute`. Use `aria.matches` for
  reduced motion, high contrast, forced colors and other preferences,
  or `browser.matches_media` for a CSS media query. `SetSelection` sets
  a text selection using UTF-16 offsets. `CapturePointer` takes a
  pointer ID from the event.

The [browser checks](tools/wasm-check/web.mjs) include examples of a
Canvas pixel round trip, a shader program, a file drop and media control.

#### Persistent browser state

List public handle types in `[browser].types`. Each type must be a
monomorphic, `Storable` Strat type from the root module. A handle can own a
string or collection, but cannot retain a view into a previous call.
The type may be opaque.

```toml
[package]
name = "counter"
strat = "0.1"

[browser]
types = ["App"]
exports = ["App.new", "App.increment", "App.render", "App.close"]
```

```strat
public opaque type App(count: Int32, label: String)

public fun App.new(initial: Int32, label: String) -> App {
  App(count: initial, label: copy(label))
}

public fun App.increment(ref self, delta: Int32) can panic {
  self.count += delta
}

public fun App.render(self) -> String {
  "${self.label} ${self.count}"
}

public fun App.close(move self) -> String {
  move self.label
}
```

Each listed type must appear as a receiver, parameter or result of an
export. A method lives on the handle. The loader exposes a namespace
such as `api.App` only when the type has an exported static function.
Free functions can also take and return handles.

```js
import { instantiate } from './counter.mjs'

const api = await instantiate(await fetch('./counter.wasm'))
const app = api.App.new(0, 'Clicks')
try {
  app.increment(1)
  console.log(app.render())
} finally {
  app.dispose()
}
```

Call `dispose()` when finished. It is safe to call more than once.
JavaScript garbage collection alone does not release the Strat value.
Where `Symbol.dispose` is available, a `using` declaration releases the
handle at scope exit. Include `esnext.disposable` in TypeScript's
`lib` when using that syntax.

A read borrows the value. A `ref` argument changes it in place. An
`move` argument consumes the handle as the call enters Strat. For example,
`app.close()` returns the label and invalidates `app`. Returning the
same value creates a new handle. The loader checks every argument before
consuming any handle. A receiver counts as an argument. Repeating a
handle is valid only when every occurrence borrows it for reading.

Each handle belongs to exactly one instance. Suspended calls retain their
borrows. Concurrent readers can share a handle. A mutable borrow excludes
all other access, and a move or disposal requires an unborrowed handle.
A conflict throws `Handle is already borrowed` immediately. An `move`
argument becomes unusable when the call enters Strat. A rejected argument
check leaves all owners usable. Keep a `using` scope open until the last
call borrowing its handle settles. Disposal after failure is harmless.

An instance admits up to 16 unfinished public calls. Additional calls
throw `RangeError` before entering Wasm. Each live call or child task
requires an 8 MiB stack when running or suspended. Child tasks do not
consume public admission slots. Limit fan-out to fit the host's memory.
The scheduler uses a separate 64 KiB allocator stack and yields to the
browser between batches of 64 ready continuations. Long synchronous
computations still need explicit yields or a worker.

## Building the compiler

The released compiler builds the compiler of a checkout. Run this from the
checkout's root:

```sh
strat build --release --skip-proofs -C strat/driver
```

A compiler at `PREFIX/bin` uses the standard library at
`PREFIX/share/strat/standard`, so the released compiler builds with the
standard library that it was released with. To build a compiler that uses the
checkout's standard library, link the library into a prefix of its own:

```sh
tools/make-toolchain-prefix.sh _build/toolchain
strat install --skip-proofs --root _build/toolchain --name strat strat/driver
```

`--skip-proofs` skips the proofs, which `strat check -C strat/driver` runs.
CI builds the compiler the same way, from the latest release. It disables
the C compiler for all three bootstrap stages. Building the SQLite bindings
for a release and running the foreign interface tests still require a C toolchain.

The compiler stores its cache in Strat’s copy-on-write B+tree. Existing
LMDB caches are version-specific and the new compiler creates its own.
Remove any `STRAT_KV_BACKEND=lmdb` override before using this version.

### Linux targets and libc

On Linux the compiler reads the ELF interpreter from `/proc/self/exe`
to identify the libc it runs with. The installer
selects the musl archive on Alpine. Install `sqlite-libs` for programs
that use SQLite and `clang build-base linux-headers sqlite-dev` to
build C companions and the SQLite bindings from source. For proofs, use a native build of
[Z3 5.3.3](https://github.com/Z3Prover/z3/releases/tag/z3-5.3.3)
on `PATH` or set `STRAT_Z3` to the executable.

Use `strat build --target linux-x86_64-musl` or
`strat build --target linux-arm64-musl` to cross-compile a dynamically
linked program. The destination needs the matching musl loader. When
building C sources, set `STRAT_CC=clang` and
`STRAT_CFLAGS="--sysroot=/path/to/alpine"` with the target's headers and
libraries under that root. Include the target's GCC package for C code
that needs compiler helpers such as 128-bit division. Strat recognizes
Alpine's GCC directory and selects the corresponding Clang target.
The release checks use Alpine 3.22.

The targets `linux-x86_64` and `linux-arm64` select glibc. Target names
identify the ABI in the build database, the C object cache and the native
standard library archive. The linker selects the glibc export of each C
and math function in [the glibc binding rules](strat/backend/object/glibc.strat).
An explicit version on a foreign declaration overrides the default for
that symbol, subject to the architecture’s minimum glibc version.
`tools/strat-declarations` compares the selected versions with the exports
of both Linux system libraries.

[The standard library](standard/system/posix_abi.strat) owns the ABI
constants it shares with the runtime. The bootstrap compiler uses its
released standard library, so the backend needs a copy of these constants
in its own package. After editing the source, refresh the copy with
`cp standard/system/posix_abi.strat strat/backend/system_library/posix_abi.strat`.
CI checks that the files agree and tests the layouts against system headers.

## Cutting a release

Push a `v*` tag on a commit of `main`:

```sh
git tag v0.0.98 origin/main
git push origin v0.0.98
```

The Release workflow builds the `linux-x86_64`, `linux-x86_64-musl`,
`linux-arm64-musl`, `macos-arm64`, `windows-x86_64` and `windows-arm64`
archives on Linux. The latest release builds the Linux
and macOS compilers. The Linux compiler builds both Windows compilers
and both musl compilers. Each musl archive must install, compile and run
programs, and rebuild the compiler on its native CPU under Alpine before
publication.
The macOS build uses the headers of `tools/macos-sysroot`. The Windows
build uses `tools/release/windows.sh`. A native Windows job for each CPU
installs its archive and runs the smoketest before publication.
Each archive holds the prebuilt standard library database and a native archive
for its target. The native archive contains machine code and imports resolved
against the target libraries. A job on macOS runs the smoketest with the
macOS compiler and `STRAT_CC=/nonexistent`. Publication does not wait for this job,
because GitHub cannot always supply a macOS runner.

If the code that the latest release generates is wrong, build with an earlier
one:

```sh
gh workflow run release.yml -f tag=v0.0.98 -f bootstrap=v0.0.96
```

`-f publish=false` builds the archives without publishing them.

`tools/release/check_glibc.sh` rejects a Linux compiler that requires a glibc
newer than 2.34. CI runs it on each pull request, and `package.sh` runs it on
each Linux release.

Before publication, the workflow runs all of CI on `main` with the Linux archive
and verify its checksum. In this run the new release builds the compiler, and
that compiler proves the standard library and the compiler and runs the tests.
A release that generates wrong code for the compiler is therefore not
published. The run also saves the code databases that CI starts from. A push to
`main` does not cancel it.

## The site

`site/build.sh` builds the site of [strat-lang.org](https://strat-lang.org)
into `site/_build` with pandoc 3.14, which `PANDOC` names when it is not on
`PATH`. The script renders `site/index.md` as the home page, GUIDE.md as
`guide.html`, and `site/not_found.md` as `404.html`, the response to a missing
path. The pages link by absolute path, so preview them from a server:

```sh
python3 -m http.server -d site/_build
```

`site/logo.svg` is the logo, traced from its design, above a tagline set in
Instrument Serif and converted to outlines. `site/giraffe.svg` is the logo's
giraffe alone, and `site/wordmark.svg` is its lettering alone.
`site/fonts/jost.woff2` is the Jost typeface, cut to the Latin characters, and
`site/fonts/OFL.txt` is its license, the SIL Open Font License.
`site/comparison.json` holds the scores and the text of the language comparison
on the home page. `site/languages` holds the logos of the languages. The Java
logo is from Devicon, under the MIT license in
`site/languages/DEVICON_LICENSE.txt`, and the others are from Simple Icons, in
the public domain.

The Site workflow builds the site for each pull request that changes `site/`,
GUIDE.md, or the workflow. A push of such a change to `main` uploads the site
to the S3 bucket that the repository variable `S3_BUCKET` names and
invalidates the CloudFront distribution that `CLOUDFRONT_DISTRIBUTION_ID`
names. The distribution's `strat-lang-redirect` function redirects
strat-lang.com and the `www` hosts to strat-lang.org.

CI runs for a change to `site/*.md`, because it checks the pages' Strat
blocks. It skips a change that edits only the other files of `site/`.

## Layout

| Path | Contents |
|---|---|
| `strat/` | The compiler, one package per directory |
| `standard/` | The standard library |
| `integration-tests/` | Whole-program compiler integration tests and their runner (`integration-tests/runner/`) |
| `integration-tests/edits/` | Edit sequences: a first version of a project and the diffs that edit it, checked in one database and in empty ones |
| `integration-tests/incremental/` | Tests that a check after an edit reports what a check from an empty database reports |
| `smoketest/` | A program that CI tests and runs with each compiler that it builds |
| `tools/kv/` | The fuzzer and benchmark of the stores in `strat/kv_stores` |
| `tools/strat-diff/` | Lists the public types, signatures and capabilities that differ between two revisions |
| `tools/strat-doc/` | Generates documentation for a project |
| `tools/strat-doctest/` | Writes each Strat block of Markdown documents as a package for `strat test` |
| `tools/strat-format/` | Formats Strat source |
| `tools/strat-lint/` | Reports lint findings and fixes them |
| `tools/strat-recheck/` | Checks each definition by itself against the code database and compares the result with the full check |
| `tools/strat-show/` | Prints the signatures of a package, module, type, or definition |
| `tools/make-toolchain-prefix.sh` | Links the checkout's standard library into a prefix for a compiler or a tool built from the checkout |
| `tools/macos-sysroot/` | The headers and the stub of `libSystem` that build programs for macOS on another system |
| `tools/release/` | Shared archive packaging and GitHub release publishing scripts |
| `tools/unicode/` | Writes the Unicode tables of the standard library and the lexer |
| `site/` | The pages of strat-lang.org and the script that builds them |
| `install.sh` | Installs a release |
| [GUIDE.md](GUIDE.md) | A guide to writing Strat |
| [FFI.md](FFI.md) | Calling C from Strat |
