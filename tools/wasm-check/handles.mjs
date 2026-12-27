import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const source = `
use standard.time
use standard.files
use standard.console

public opaque type App(count: Int32, label: String)
public fn App.new(initial: Int32, label: String) -> App { App(count: initial, label: copy label) }
public fn App.increment(mut self, delta: Int32) can panic { self.count += delta }
public fn App.render(self) -> String { "\${self.label} \${self.count}" }
public fn App.close(own self) -> String { own self.label }
public fn App.merge(mut self, other: App) { self.count = other.count }
public fn App.announce(self) can console.print_line { console.print_line(self.label) }
public fn App.crash(self) can panic { panic("handle failure") }
public fn App.delay(mut self) can time.sleep, panic {
  mut self.increment(1)
  time.sleep(time.Duration.milliseconds(1))
  mut self.increment(2)
}
public fn App.move_later(own self) -> App can time.sleep {
  time.sleep(time.Duration.milliseconds(1))
  own self
}
public fn App.dispose(self) {}
public fn App.guarded(self) requires self.count > 0 {}
public fn replace(value: own App, text: own String, count: Int32) -> App { App(count, label: own text) }
public fn pair(left: own App, right: own App) -> App { own left }
public fn compare(left: App, right: App) -> Bool { left.render() == right.render() }
public fn assign(target: mut App, first: App, second: App) { mut target.merge(first) }
public fn swap(left: mut App, right: mut App) { mut left.merge(right) }
public fn consume(left: own App, right: App) -> App { own left }

public type Marker()
public fn Marker.new() -> Marker { Marker() }
public fn Marker.move(own self) -> Marker { own self }
public fn markers(first: mut Marker, second: Marker) {}

public type Token()
public fn Token.new() -> Token { Token() }
public fn token(value: Token) {}
public type Promise()
public fn promise() -> Promise { Promise() }

public fn identity(x: UInt32) -> UInt32 { x }
type Private()
public type Generic[T](value: T)
public type Borrowed(text: view String)
public type Nested(borrow: Borrowed)
public opaque type Reader(file: files.FileReader)
public fn accepts_reader(reader: Reader) {}
`

const names = ['App.new', 'App.increment', 'App.render', 'App.close', 'App.merge', 'App.announce',
  'App.crash', 'replace', 'pair', 'compare', 'assign', 'swap', 'consume',
  'Marker.new', 'Marker.move', 'markers', 'Token.new', 'token', 'promise']
const types = ['App', 'Marker', 'Token', 'Promise']

export async function checkHandles(compiler, directory) {
  const file = name => join(directory, name)
  const build = ['build', '-C', directory, '--target', 'wasm32-browser']
  function select(handles, exports) {
    writeFileSync(file('strat.toml'), `[package]
name = "app"
strat = "0.1"
[browser]
types = ${JSON.stringify(handles)}
exports = ${JSON.stringify(exports)}
`)
  }
  function compile(name, ...options) {
    execFileSync(compiler, [...build, ...options, '-o', file(name + '.wasm')], { stdio: ['ignore', 'pipe', 'inherit'] })
    return new WebAssembly.Module(readFileSync(file(name + '.wasm')))
  }
  function refuse(handles, exports, reason, status = 2) {
    select(handles, exports)
    const result = spawnSync(compiler, build, { encoding: 'utf8' })
    assert.equal(result.status, status, result.stdout + result.stderr)
    assert.match(result.stderr + result.stdout, reason)
  }
  writeFileSync(file('root.strat'), source)
  select(types, names)
  const module = compile('handles', '--dev')
  const { instantiate } = await import(pathToFileURL(file('handles.mjs')))
  const original = WebAssembly.Instance
  let raw
  let api
  try {
    WebAssembly.Instance = class extends original {
      constructor(...args) {
        super(...args)
        raw = this.exports
      }
    }
    api = await instantiate(module)
  } finally {
    WebAssembly.Instance = original
  }
  const count = raw.strat_live_blocks
  const baseline = count()
  assert.equal(Object.hasOwn(api, 'Promise'), false)
  assert(Object.isFrozen(api.App))
  api.promise().dispose()
  const app = api.App.new(3, 'counter')
  assert(count() > baseline)
  assert(Object.isFrozen(app) && Object.isFrozen(Object.getPrototypeOf(app)))
  assert.deepEqual(Object.keys(app), [])
  const other = api.App.new(6, 'other')
  app.increment(4)
  assert.equal(app.render(), 'counter 7')
  assert.equal(other.render(), 'other 6')
  assert.equal(api.compare(app, app), true)
  assert.throws(() => app.merge(app), /Aliased/)
  assert.throws(() => api.swap(app, app), /Aliased/)
  assert.throws(() => api.consume(app, app), /Aliased/)
  assert.throws(() => api.pair(app, app), /Aliased/)
  assert.throws(() => api.pair(app, {}), TypeError)
  assert.throws(() => api.replace(app, 'changed', 2 ** 31), RangeError)
  assert.equal(app.render(), 'counter 7')
  assert.throws(() => app.render.call({}), TypeError)
  assert.throws(() => app.render.call(Object.create(Object.getPrototypeOf(app))), TypeError)
  assert.throws(() => api.compare(app, 1), TypeError)
  assert.throws(() => api.token(app), TypeError)
  const isolated = await instantiate(module)
  const foreign = isolated.App.new(4, 'foreign')
  assert.throws(() => api.pair(app, foreign), TypeError)
  assert.throws(() => app.dispose.call(foreign), TypeError)
  assert.equal(foreign.render(), 'foreign 4')
  foreign.dispose()
  api.assign(app, other, other)
  assert.equal(app.render(), 'counter 6')
  raw.memory.grow(1)
  assert.equal(app.render(), 'counter 6')
  const log = console.log
  try {
    console.log = () => {
      assert.throws(() => app.dispose(), /Reentrant/)
      assert.throws(() => app.render(), /Reentrant/)
    }
    app.announce()
  } finally {
    console.log = log
  }
  const renewed = api.pair(app, other)
  assert.notEqual(renewed, app)
  assert.throws(() => app.increment(1), /Disposed/)
  assert.throws(() => other.render(), /Disposed/)
  app.dispose()
  other.dispose()
  assert.equal(renewed.close(), 'counter')
  assert.throws(() => renewed.close(), /Disposed/)
  renewed.dispose()
  assert.equal(count(), baseline)
  const marker = api.Marker.new()
  const next = marker.move()
  assert.throws(() => marker.move(), /Disposed/)
  const independent = api.Marker.new()
  api.markers(next, independent)
  assert.throws(() => api.markers(next, next), /Aliased/)
  independent.dispose()
  next.dispose()
  assert.equal(count(), baseline)
  for (let i = 0; i < 3; i++) {
    const handle = api.App.new(i, 'temporary')
    handle.dispose()
    handle.dispose()
    assert.throws(() => handle.render(), /Disposed/)
  }
  assert.equal(count(), baseline)
  writeFileSync(file('consumer.mts'), `
    import type { App, Promise, Token, instantiate } from './handles.mjs'
    type Distinct<T extends false> = T
    type Brands = Distinct<Token extends Promise ? true : false>
    type Api = Awaited<ReturnType<typeof instantiate>>
    type NoEmptyNamespace = Distinct<'Promise' extends keyof Api ? true : false>
    export function run(api: Api) {
      using app: App = api.App.new(2, 'using')
      app.increment(1)
      return app.render()
    }
  `)
  const tsc = ['--strict', '--module', 'nodenext', '--target', 'es2022']
  execFileSync('tsc', [...tsc, '--noEmit', file('handles.d.mts')], { stdio: 'inherit' })
  execFileSync('tsc', [...tsc, '--lib', 'es2022,dom,esnext.disposable', file('consumer.mts')], { stdio: 'inherit' })
  const { run } = await import(pathToFileURL(file('consumer.mjs')))
  assert.equal(run(api), 'using 3')
  assert.equal(count(), baseline)
  const failed = api.App.new(0, 'failed')
  const survivor = api.App.new(0, 'other')
  assert.throws(() => failed.crash(), /handle failure/)
  assert.throws(() => survivor.render(), /Failed Strat instance/)
  assert.throws(() => api.App.new(0, 'bad'), /Failed Strat instance/)
  survivor.dispose()
  failed.dispose()
  select(['App'], ['App.new', 'App.delay', 'App.move_later', 'App.render'])
  compile('delayed')
  select(['Marker'], ['Marker.new', 'Marker.move'])
  const small = compile('marker')
  const exported = WebAssembly.Module.exports(small).map(entry => entry.name)
  assert(!exported.includes('strat_alloc') && !exported.includes('strat_free') && !exported.includes('strat_live_blocks'))
  refuse(['Private'], ['promise'], /must be public/)
  refuse(['Generic'], ['promise'], /monomorphic/)
  refuse(['Nested'], ['promise'], /Storable/)
  refuse(['Absent'], ['promise'], /unknown browser type/)
  refuse([], ['App.new'], /browser.types/)
  refuse(['App'], ['App.absent'], /unknown browser export/)
  refuse(['App'], ['App.dispose'], /reserved browser export/)
  refuse(['App'], ['App.guarded'], /preconditions/)
  refuse(['Token', 'Promise'], ['promise'], /unused browser type .Token./)
  refuse(['Reader'], ['identity'], /unused browser type .Reader./)
  refuse(['Reader'], ['accepts_reader'], /close.*C library/, 1)
  await checkEdits(file, select, compile, refuse)
}

async function checkEdits(file, select, compile, refuse) {
  select(['Document'], ['Document.new', 'Document.read'])
  const initial = `
public opaque type Document(value: UInt32)
public fn Document.new(value: UInt32) -> Document { Document(value) }
public fn Document.read(own self) -> UInt32 { self.value }
`
  writeFileSync(file('root.strat'), initial)
  const first = compile('initial', '--dev')
  const consuming = await import(pathToFileURL(file('initial.mjs')))
  const original = await consuming.instantiate(first)
  const before = original.Document.new(41)
  assert.equal(before.read(), 41)
  assert.throws(() => before.read(), /Disposed/)

  const changed = initial.replace('own self', 'mut self')
  writeFileSync(file('root.strat'), changed)
  const second = compile('updated', '--dev')
  await assert.rejects(consuming.instantiate(second), /Missing export/)
  const borrowing = await import(pathToFileURL(file('updated.mjs')))
  const updated = await borrowing.instantiate(second)
  const after = updated.Document.new(42)
  assert.equal(after.read(), 42)
  assert.equal(after.read(), 42)
  after.dispose()

  const expanded = changed.replace('type Document(value:', 'type Document(title: String, value:')
    .replace('Document(value) }', 'Document(title: "chapter", value) }')
  writeFileSync(file('root.strat'), expanded)
  const third = compile('expanded', '--dev')
  const rebuilt = await borrowing.instantiate(third)
  const document = rebuilt.Document.new(43)
  assert.equal(document.read(), 43)
  document.dispose()
  writeFileSync(file('root.strat'), 'public opaque type Document(title: view String)\npublic fn identity(x: UInt32) -> UInt32 { x }')
  refuse(['Document'], ['identity'], /Storable/)
  select(['Document'], ['Document.new', 'Document.read'])
  const final = initial.replace('own self', 'self')
  writeFileSync(file('root.strat'), final)
  const fourth = compile('shared', '--dev')
  await assert.rejects(borrowing.instantiate(fourth), /Missing export/)
}
