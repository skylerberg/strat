import './manifest.mjs'
import { checkServices } from './services.mjs'
import { buildPlatform, servePlatform } from './platform.mjs'
import { checkOverlap } from './overlap.mjs'
import { checkCallbacks } from './callbacks.mjs'
import { checkHandles } from './handles.mjs'
import assert from 'node:assert/strict'
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { once } from 'node:events'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

checkServices()
const compiler = resolve(process.argv[2])
const directory = mkdtempSync(join(tmpdir(), 'strat-browser-'))
const file = name => join(directory, name)
const build = ['build', '--skip-proofs', '--target', 'wasm32-browser', '-C', directory]
const source = `
import standard.browser
import standard.system
import standard.console
import standard.environment
import standard.random
import standard.time
import standard.tasks
import standard.network

public fun choose(left: String, class: Int16, right: String) -> String {
  if class == -1 { copy(left) } else { copy(right) }
}
public fun before_panic() can console.print, panic {
  console.print("incomplete line")
  panic("original panic")
}
public fun mutable(value: ref UInt32) { value = 1 }
public fun generic[T](value: T) {}
public fun single(x: Float32) -> Float32 { x }
public fun double(x: Float64) -> Float64 { x }

foreign nonblocking fun sample_float(x: Float32) -> Float32 from "strat_application"
  can system.foreign_io
foreign nonblocking fun sample_double(x: Float64) -> Float64 from "strat_application"
  can system.foreign_io
foreign nonblocking fun sample_flag(x: Bool) -> Bool from "strat_application"
  can system.foreign_io
foreign nonblocking fun small(x: Int8, y: UInt8, z: Int16, w: UInt16) -> Int8 from "strat_application"
  can system.foreign_io

public fun round_single(x: Float32) -> Float32 can system.foreign_io { sample_float(x) }
public fun round_double(x: Float64) -> Float64 can system.foreign_io { sample_double(x) }
public fun flag(x: Bool) -> Bool can system.foreign_io { sample_flag(x) }
public fun narrow() -> Bool can system.foreign_io { small(-128, 255, -32768, 65535) == -1 }

public fun identity(x: UInt32) -> UInt32 { x }
public fun samples() -> List[Float32] { [0.5] }
public type Mesh(indices: List[UInt32], offsets: List[Int64], timestamps: List[UInt64])
public fun mesh() -> Mesh { Mesh(indices: [1], offsets: [-1], timestamps: [2]) }

public type Cell(id: UInt64, label: String, bytes: List[UInt8], marker: Unit)
public fun cell() -> Cell { Cell(id: 7, label: "A1", bytes: [1], marker: Unit) }
public fun cells() -> List[Cell] { [cell()] }

public type Outcome = Denied | Unavailable
public opaque type Secret = First | Second
public fun unit_outcome() -> Result[Option[Unit], Unit] { Ok(Some(Unit)) }
public fun outcome() -> Result[Option[UInt64], Outcome] { Ok(Some(7)) }
public fun hidden_choice() -> Option[Secret] { Some(Secret.First) }
public fun option_parameter(input: Option[UInt32]) {}
public fun negative(x: Int8) -> Bool { x == -1 }
public fun wide(x: UInt64) -> UInt64 { x }
public fun echo(text: String) -> String { copy(text) }
public fun invert(bytes: List[UInt8]) -> List[UInt8] { bytes.map(fun(byte) { 255 - byte }) }
public fun print(text: String) can console.print { console.print(text) }
public fun fail() can panic { panic("browser failure") }
public fun now() -> Int64 can time.now { time.now().unix_nanoseconds() }
public fun monotonic() -> Int64 can time.monotonic { time.monotonic().total_nanoseconds() }
public fun random_word() -> UInt64 can random.next { random.next() }
public fun zone() -> String can environment.local_zone { environment.local_zone().unwrap_or("") }
public fun browser() -> Bool can environment.platform { environment.platform().architecture is WebAssembly32 }
public fun guarded(x: UInt32) -> UInt32 requires x > 0 { x }
public fun pause() can time.sleep { time.sleep(time.Duration.milliseconds(1)) }
public fun download(url: String, limit: UInt32) -> List[UInt8] can browser.fetch {
  match browser.fetch(url, limit, timeout_ms: 5000) {
    Ok(response) => copy(response.body)
    Err(_) => []
  }
}

foreign nonblocking fun draw(bytes: List[UInt8]) -> UInt32 from "strat_application"
  can system.foreign_io

public capability fun submit(bytes: List[UInt8]) -> UInt32

type Canvas()

capability fun Canvas.submit(self, bytes: List[UInt8]) -> UInt32
  implements submit
  can system.foreign_io
{
  draw(bytes)
}

public fun paint(bytes: List[UInt8]) -> UInt32 can system.foreign_io {
  provide submit from Canvas() { submit(bytes) }
}

foreign nonblocking fun sample() -> UInt32 from "strat_application"
  can system.foreign_io

public fun probe(x: UInt32) -> UInt32 can system.foreign_io, panic {
  val value = sample()
  if x == 0 { panic("empty") }
  value
}

public fun yield_task() can tasks.Run { tasks.suspend() }

public fun unbound(bytes: List[UInt8]) -> UInt32 can submit { submit(bytes) }
public fun unsupported() -> Bool can network.resolve {
  network.resolve("localhost") is Ok(_)
}

public fun parallel() -> Bool can tasks.Run, browser.fetch {
  concurrent {
    val left = download("/data", 3)
    val right = download("/other", 3)
  }
  left == [1, 2, 3] && right == [4, 5]
}

public fun rendezvous(x: UInt32) -> UInt32 can tasks.Run, run_forever {
  val queue: tasks.Channel[UInt32] = tasks.Channel.new(capacity: 0)
  concurrent {
    { val _ = queue.send(x) }
    val received = queue.receive()
  }
  received.unwrap_or(0)
}

public fun nested() -> Bool can tasks.Run, time.Clock, run_forever {
  concurrent {
    val value = rendezvous(13)
    val result = tasks.with_timeout(time.Duration.seconds(60), fun() { 7 })
  }
  value == 13 && result == Some(7)
}

public fun cancel_first() -> Bool can tasks.Run, browser.fetch, panic {
  concurrent {
    return true
    {
      concurrent {
        val values = invert([1, 2])
        val other = invert([3])
      }
      if values != [254, 253] || other != [252] { panic("missing nested results") }
      if !(browser.fetch("/cancelled", limit: 1, timeout_ms: 5000) is Err(Cancelled)) { panic("expected cancellation") }
    }
  }
  false
}

public fun blocked() can tasks.Run, run_forever {
  val queue: tasks.Channel[UInt32] = tasks.Channel.new(capacity: 0)
  val _ = queue.receive()
}

public fun crash() can tasks.Run, panic, time.sleep {
  concurrent {
    { pause() }
    { fail() }
  }
}

fun hidden() {}
`

function select(names) {
  writeFileSync(file('strat.toml'), `[package]
name = "app"
strat = "0.1"
[foreign]
[browser]
exports = ${JSON.stringify(names)}
`)
}

function compile(...flags) {
  execFileSync(compiler, [...build, ...flags], { stdio: ['ignore', 'pipe', 'inherit'] })
  return new WebAssembly.Module(readFileSync(file('app.wasm')))
}

function checkStack() {
  select(['probe', 'yield_task'])
  const module = compile()
  const host = Object.fromEntries(WebAssembly.Module.imports(module).map(({ name }) =>
    [name, () => { throw new Error('Unexpected call to ' + name) }]))
  let lowest
  const application = {
    'sample:UInt32'() {
      lowest = instance.stack_pointer.value
      return 1
    }
  }
  const instance = new WebAssembly.Instance(module, { strat_browser: host, strat_application: application }).exports
  instance._initialize()
  const probe = instance['probe:UInt32:UInt32']
  const top = instance.stack_pointer.value
  assert.equal(probe(1), 1)
  assert(lowest < top)
  assert.equal(instance.stack_pointer.value, top)
  instance.stack_limit.value = lowest
  assert.equal(probe(1), 1)
  instance.stack_limit.value = lowest + 1
  assert.throws(() => probe(1), WebAssembly.RuntimeError)
}

function refuse(name, reason, status = 2) {
  select([name])
  const result = spawnSync(compiler, build, { encoding: 'utf8' })
  assert.equal(result.status, status, result.stdout + result.stderr)
  assert.match(result.stderr + result.stdout, reason)
}

const page = `<script type="module">
try {
  const { instantiate } = await import('./app.mjs')
  const image = await instantiate(await fetch('./app.wasm'))
  if (!Object.is(image.single(-0), -0) || !Number.isNaN(image.double(NaN))) throw new Error('Float conversion')
  const first = image.invert(new Uint8Array([0, 128, 255]))
  const second = image.invert(new Uint8Array([254]))
  const fallback = await instantiate(await fetch('./fallback.wasm'))
  const asyncLibrary = await import('./async.mjs')
  const source = await WebAssembly.compileStreaming(fetch('./async.wasm'))
  const application = { draw: bytes => bytes[0] }
  const left = await asyncLibrary.instantiate(source, { application })
  const right = await asyncLibrary.instantiate(source, { application })
  const timer = left.pause()
  const independent = left.identity(0)
  const other = right.download('/data', 3)
  await timer
  const received = await other
  const limited = await left.download('/data', 2)
  const parallel = await left.parallel()
  const nested = await right.nested()
  const cancelled = await right.cancel_first()
  const lookup = await import('./callback.mjs')
  const queries = await lookup.instantiate(await fetch('./callback.wasm'), { application: { lookup: async (x, signal) => signal.aborted ? 0 : x } })
  if (await queries.query(3.25) !== 3.25) throw new Error('Async application import')
  const { checkInterleaving } = await import('./interleaving.mjs')
  const overlapping = await import('./overlap.mjs')
  const module = await WebAssembly.compileStreaming(fetch('./overlap.wasm'))
  await checkInterleaving(overlapping.instantiate, module)
  const handles = await import('./delayed.mjs')
  const counter = await handles.instantiate(await fetch('./delayed.wasm'))
  const app = counter.App.new(4, 'app')
  const pending = app.delay()
  let refused = false
  try { app.dispose() } catch (error) { refused = /already borrowed/.test(error.message) }
  await pending
  const moved = await app.move_later()
  let consumed = false
  try { app.render() } catch (error) { consumed = /Disposed/.test(error.message) }
  const rendered = moved.render()
  moved.dispose()
  const { checkPlatform } = await import('./platform-check.mjs')
  await checkPlatform()
  const passed = refused && consumed && rendered === 'app 7' && cancelled && parallel && nested && timer instanceof Promise && independent === 0 && left.identity(5) === 5
    && String(received) === '1,2,3' && limited.length === 0 && left.paint(received) === 1
    && String(first) === '255,127,0' && String(second) === '1'
    && fallback.identity(7) === 7 && image.browser() && typeof image.random_word() === 'bigint'
  await fetch(passed ? '/pass' : '/fail')
} catch (error) {
  await fetch('/fail?' + encodeURIComponent(error.stack))
}
</script>`

async function chromium() {
  const chrome = process.env.CHROME || (process.platform === 'darwin'
    ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : 'google-chrome')
  const server = createServer((request, response) => {
    const send = (type, body) => response.writeHead(200, { 'Content-Type': type }).end(body)
    if (platform(request, response)) return
    switch (request.url) {
      case '/': return send('text/html', page)
      case '/other': return send('application/octet-stream', Buffer.from([4, 5]))
      case '/data': return send('application/octet-stream', Buffer.from([1, 2, 3]))
      case '/interleaving.mjs': return send('text/javascript', readFileSync(new URL('interleaving.mjs', import.meta.url)))
      case '/overlap.mjs': return send('text/javascript', readFileSync(file('_build/overlap/overlap.mjs')))
      case '/overlap.wasm': return send('application/wasm', readFileSync(file('_build/overlap/overlap.wasm')))
      case '/callback.mjs': return send('text/javascript', readFileSync(file('_build/callbacks/callback.mjs')))
      case '/callback.wasm': return send('application/wasm', readFileSync(file('_build/callbacks/callback.wasm')))
      case '/delayed.mjs': return send('text/javascript', readFileSync(file('_build/handles/delayed.mjs')))
      case '/delayed.wasm': return send('application/wasm', readFileSync(file('_build/handles/delayed.wasm')))
      case '/async.mjs': return send('text/javascript', readFileSync(file('async.mjs')))
      case '/async.wasm': return send('application/wasm', readFileSync(file('async.wasm')))
      case '/app.mjs': return send('text/javascript', readFileSync(file('app.mjs')))
      case '/app.wasm': return send('application/wasm', readFileSync(file('app.wasm')))
      case '/fallback.wasm': return send('application/octet-stream', readFileSync(file('app.wasm')))
      case '/favicon.ico': return response.writeHead(204).end()
      default:
        response.end()
        server.emit('verdict', decodeURIComponent(request.url))
    }
  })
  const platform = servePlatform(server, file('_build/platform'))
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  const browser = spawn(chrome, ['--headless', '--use-gl=angle', '--use-angle=swiftshader', '--no-first-run',
    '--user-data-dir=' + file('_build/profile'), 'http://127.0.0.1:' + server.address().port])
  const exited = once(browser, 'exit')
  browser.stderr.on('data', () => {})
  try {
    const verdict = once(server, 'verdict', { signal: AbortSignal.timeout(30000) })
    const [result] = await Promise.race([verdict, exited])
    assert.equal(result, '/pass')
  } finally {
    browser.kill()
    server.close()
    await exited
  }
}

try {
  writeFileSync(file('root.strat'), source)
  select(['identity'])
  const scalar = compile()
  assert.equal(WebAssembly.Module.customSections(scalar, 'name').length, 1)
  assert.deepEqual(WebAssembly.Module.imports(scalar), [])
  const loader = pathToFileURL(file('app.mjs'))
  assert.doesNotMatch(readFileSync(file('app.mjs'), 'utf8'), /dom_apply|WebSocket|localStorage|requestAnimationFrame/)
  const first = await import(loader)
  const api = await first.instantiate(scalar)
  assert.deepEqual(Object.keys(api), ['identity'])
  assert.equal(api.identity(1), 1)
  assert.equal(api.identity(2), 2)
  select(['single', 'double', 'round_single', 'round_double', 'flag', 'narrow'])
  const scalars = compile('--release')
  const scalarLoader = await import(loader + '?scalars')
  const callbacks = {
    sample_float: value => value,
    sample_double: value => value,
    sample_flag: value => !value,
    small(...args) {
      assert.deepEqual(args, [-128, 255, -32768, 65535])
      return -1
    },
  }
  const numbers = await scalarLoader.instantiate(scalars, { application: callbacks })
  for (const value of [-0, Infinity, -Infinity, NaN, 2 ** -149, -(2 ** -150), 3.4028234663852886e38,
    1 + 2 ** -24, 1 + 3 * 2 ** -24, Number.MAX_VALUE]) {
    assert.equal(numbers.single(value), Math.fround(value))
    assert.equal(numbers.round_single(value), Math.fround(value))
    assert.equal(numbers.double(value), value)
    assert.equal(numbers.round_double(value), value)
  }
  assert.throws(() => numbers.single('1'), TypeError)
  assert.throws(() => numbers.double(1n), TypeError)
  assert.throws(() => numbers.flag(1), TypeError)
  assert.equal(numbers.flag(false), true)
  assert.equal(numbers.narrow(), true)
  const invalidFloat = await scalarLoader.instantiate(scalars, { application: { ...callbacks, sample_float: () => null } })
  assert.throws(() => invalidFloat.round_single(1), TypeError)
  assert.throws(() => invalidFloat.double(1), /Failed Strat instance/)
  select(['identity', 'negative', 'wide', 'echo', 'invert', 'fail', 'print', 'now', 'monotonic', 'random_word', 'zone', 'browser', 'single', 'double', 'choose', 'before_panic', 'outcome', 'unit_outcome', 'cell', 'cells', 'samples', 'mesh'])
  const module = compile('--release')
  assert.equal(WebAssembly.Module.customSections(module, 'name').length, 0)
  assert(WebAssembly.Module.imports(module).every(entry => entry.module === 'strat_browser'))
  const { instantiate } = await import(loader + '?full')
  await assert.rejects(instantiate(scalar), /Missing export/)
  const app = await instantiate(module)
  assert.equal(app.identity(0xffffffff), 0xffffffff)
  assert.equal(app.negative(-1), true)
  assert.equal(app.wide(0xffffffffffffffffn), 0xffffffffffffffffn)
  assert.throws(() => app.wide(0), TypeError)
  assert.throws(() => app.wide(-1n), RangeError)
  assert.throws(() => app.identity(0x100000000), RangeError)
  assert.throws(() => app.identity(1.5), RangeError)
  assert.throws(() => app.identity(), TypeError)
  assert.throws(() => app.echo('\ud800'), TypeError)
  assert.equal(app.choose('first', -1, 'second'), 'first')
  assert.equal(app.choose('', 0, 'third'), 'third')
  assert.throws(() => app.choose('left', -32769, 'right'), /choose\.class/)
  assert.equal(app.echo(''), '')
  assert.equal(app.echo('\ufeff🚲\0'), '\ufeff🚲\0')
  const bytes = new Uint8Array([1, 2, 3, 4])
  const output = app.invert(bytes.subarray(1, 3))
  assert.deepEqual(app.invert(new Uint8Array()), new Uint8Array())
  structuredClone(bytes, { transfer: [bytes.buffer] })
  assert.throws(() => app.invert(bytes), TypeError)
  assert.deepEqual(output, new Uint8Array([253, 252]))
  assert.equal(app.zone(), Intl.DateTimeFormat().resolvedOptions().timeZone)
  assert.equal(typeof app.now(), 'bigint')
  assert(app.monotonic() >= 0n)
  assert.equal(typeof app.random_word(), 'bigint')
  const dateTime = Intl.DateTimeFormat
  try {
    Intl.DateTimeFormat = () => { throw new Error('missing time zone') }
    assert.equal(app.zone(), '')
    assert.equal(app.identity(9), 9)
  } finally {
    Intl.DateTimeFormat = dateTime
  }
  const log = console.log
  try {
    const lines = []
    console.log = text => lines.push(text)
    const interrupted = await instantiate(module)
    assert.throws(() => interrupted.before_panic(), /original panic/)
    assert.deepEqual(lines, ['incomplete line'])
    assert.throws(() => interrupted.identity(0), /Failed Strat instance/)
    console.log = text => {
      assert.equal(text, 'line')
      assert.throws(() => app.identity(1), /Reentrant/)
    }
    app.print('line')
    console.log = () => { throw new Error('host failure') }
    const reporting = await instantiate(module)
    assert.throws(() => reporting.before_panic(), error => error.message.includes('original panic') && error.cause.message === 'host failure')
    assert.throws(() => app.print('line'), /host failure/)
  } finally {
    console.log = log
  }
  assert.throws(() => app.identity(0), /Failed Strat instance/)
  const failing = await instantiate(new Response(readFileSync(file('app.wasm'))))
  assert.throws(() => failing.fail(), /browser failure[\s\S]*root\.strat:/)
  assert.throws(() => failing.echo(''), /Failed Strat instance/)
  assert.equal(api.identity(3), 3)
  assert.match(readFileSync(file('app.d.mts'), 'utf8'), /choose: \(left: string, _class: number, right: string\) => string/)
  writeFileSync(file('consumer.mts'), `
    import { instantiate } from './app.mjs'
    const api = await instantiate(new ArrayBuffer(0))
    const real: number = api.single(api.double(1.25))
    const bytes: Uint8Array = api.invert(new Uint8Array())
    const word: bigint = api.wide(3n)
    type Cell = { readonly id: bigint; readonly label: string; readonly bytes: Uint8Array; readonly marker: undefined }
    const samples: Float32Array = api.samples()
    const mesh = api.mesh()
    const indices: Uint32Array = mesh.indices
    const offsets: BigInt64Array = mesh.offsets
    const timestamps: BigUint64Array = mesh.timestamps
    const cell: Cell = api.cell()
    const cells: Cell[] = api.cells()
    const unit = api.unit_outcome()
    if (unit.tag === 'err') {
      const error: undefined = unit.error
    } else if (unit.value.tag === 'some') {
      const value: undefined = unit.value.value
    }
    const result = api.outcome()
    if (result.tag === 'err') {
      const reason: 'Denied' | 'Unavailable' = result.error.tag
    } else if (result.value.tag === 'some') {
      const data: bigint = result.value.value
    } else {
      const missing: 'none' = result.value.tag
    }
  `)
  select(['identity', 'paint', 'pause', 'download', 'parallel', 'nested', 'rendezvous', 'blocked', 'crash', 'cancel_first'])
  execFileSync(compiler, [...build, '--release', '-o', file('async.wasm')])
  writeFileSync(file('application.mts'), `
    import { instantiate } from './async.mjs'
    const api = await instantiate(new ArrayBuffer(0), { application: { draw(bytes) { return bytes.length } } })
    const pending: Promise<Uint8Array> = api.download('/data', 1000)
    const pixel: number = api.paint(new Uint8Array())
  `)
  const asyncModule = new WebAssembly.Module(readFileSync(file('async.wasm')))
  const asyncLibrary = await import(pathToFileURL(file('async.mjs')))
  if (WebAssembly.Suspending && WebAssembly.promising) {
    await assert.rejects(asyncLibrary.instantiate(asyncModule), /Missing application import/)
    let copied
    const drawing = await asyncLibrary.instantiate(asyncModule, { application: { draw(bytes) { copied = bytes; return bytes.length } } })
    assert.equal(drawing.paint(output), 2)
    copied[0] = 0
    assert.equal(output[0], 253)
    const pending = drawing.pause()
    assert.equal(drawing.paint(output), 2)
    await pending
    assert.equal(drawing.identity(2), 2)
    assert.equal(await drawing.rendezvous(17), 17)
    assert.equal(await drawing.nested(), true)
    assert.equal(await drawing.cancel_first(), true)
    await assert.rejects(drawing.blocked(), /deadlock/)
    assert.throws(() => drawing.identity(1), /Failed Strat instance/)
    const crashing = await asyncLibrary.instantiate(asyncModule, { application: { draw() { return 0 } } })
    await assert.rejects(crashing.crash(), /browser failure/)
    assert.throws(() => crashing.identity(1), /Failed Strat instance/)
    const invalid = await asyncLibrary.instantiate(asyncModule, { application: { draw() { return -1 } } })
    assert.throws(() => invalid.paint(output), RangeError)
    assert.throws(() => invalid.identity(1), /Failed Strat instance/)
  } else {
    await assert.rejects(asyncLibrary.instantiate(asyncModule), /JSPI/)
  }
  const handles = file('_build/handles')
  mkdirSync(handles, { recursive: true })
  await checkHandles(compiler, handles)
  const callbacksDirectory = file('_build/callbacks')
  mkdirSync(callbacksDirectory, { recursive: true })
  await checkCallbacks(compiler, callbacksDirectory)
  writeFileSync(file('callback.mts'), `
    import { instantiate } from './_build/callbacks/callback.mjs'
    const api = await instantiate(new ArrayBuffer(0), { application: { lookup: async (x, signal) => signal.aborted ? 0 : x } })
    const answer: Promise<number> = api.query(1)
    const id: number = api.identity(2)
  `)
  await buildPlatform(compiler, file('_build/platform'))
  execFileSync('tsc', ['--strict', '--noEmit', '--module', 'nodenext', '--target', 'es2022',
    file('_build/platform/board.d.mts'), file('consumer.mts'), file('application.mts'), file('callback.mts'), join(handles, 'handles.d.mts')], { stdio: 'inherit' })
  const overlapping = file('_build/overlap')
  mkdirSync(overlapping, { recursive: true })
  await checkOverlap(compiler, overlapping)
  await chromium()
  checkStack()
  writeFileSync(file('root.tests.strat'), `
import standard.core

test "seed" can panic { if core.Hasher.new().finish() != 5 { panic("unexpected seed") } }
test "failure" can panic { fail() }
test group "isolation" {
  test "first" { assert identity(1) == 1 }
  test "second" { assert identity(2) == 2 }
}
`)
  const tests = ['test', '--target', 'wasm32-browser']
  execFileSync(compiler, [...tests, '-C', directory, '-o', file('tests.wasm')])
  const run = spawnSync(compiler, [...tests, '--run-binary', file('tests.wasm')], { encoding: 'utf8', env: { ...process.env, STRAT_SEED: '1,2,3' } })
  assert.equal(run.status, 1, run.stdout + run.stderr)
  assert.match(run.stdout + run.stderr, /browser failure/)
  assert.match(run.stdout + run.stderr, /1 failed, 3 passed/)
  refuse('hidden_choice', /unsupported result/)
  refuse('option_parameter', /unsupported type/)
  refuse('mutable', /mutable parameter .value./)
  refuse('generic', /generic or capability parameters/)
  refuse('guarded', /requires.*preconditions/)
  refuse('missing', /unknown browser export/)
  refuse('hidden', /must be public/)
  refuse('unbound', /no provider for/, 1)
  refuse('unsupported', /app\.unsupported ->/, 1)
  refuse('then', /reserved browser export/)
} finally {
  rmSync(directory, { recursive: true, force: true, maxRetries: 3 })
}
