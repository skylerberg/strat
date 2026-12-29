import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const source = `
import standard.system
import standard.tasks

foreign fun lookup(value: Float32) -> Float32 from "strat_application"
  can system.foreign_io
foreign fun inspect(bytes: List[UInt8]) -> UInt32 from "strat_application"
  can system.foreign_io

fun indirect(action: (fun(Float32) -> Float32 can system.foreign_io), value: Float32) -> Float32
  can system.foreign_io
{
  action(value)
}

public fun query(value: Float32) -> Float32 can system.foreign_io { indirect(fun(x) { lookup(x) }, value) }
public fun read(bytes: List[UInt8]) -> UInt32 can system.foreign_io { inspect(bytes) }
public fun race() -> Float32 can system.foreign_io, tasks.Run {
  concurrent {
    { val _ = lookup(1) }
    return 3
  }
  0
}
public fun cancelled() -> Float32 can system.foreign_io, tasks.Run {
  concurrent {
    return 3
    { val _ = lookup(1) }
  }
  0
}
public fun identity(value: UInt32) -> UInt32 { value }
`

export async function checkCallbacks(compiler, directory) {
  const file = name => join(directory, name)
  function build(name, program, exports, ...flags) {
    writeFileSync(file('root.strat'), program)
    writeFileSync(file('strat.toml'), `[package]
name = "app"
strat = "0.1"
[foreign]
[browser]
exports = ${JSON.stringify(exports)}
`)
    execFileSync(compiler, ['build', '-C', directory, '--target', 'wasm32-browser', '-o', file(name + '.wasm'), ...flags])
    return new WebAssembly.Module(readFileSync(file(name + '.wasm')))
  }

  const scalar = build('callback', source, ['query', 'identity'])
  assert(WebAssembly.Module.exports(scalar).some(entry => entry.name === 'query:Float32:Float32:async'))
  const { instantiate } = await import(pathToFileURL(file('callback.mjs')))
  const sync = build('sync', source.replace('foreign fun lookup', 'foreign nonblocking fun lookup'), ['query', 'identity'])
  const synchronous = await import(pathToFileURL(file('sync.mjs')))
  const callbacks = { lookup: value => value }
  assert.equal((await synchronous.instantiate(sync, { application: callbacks })).query(42), 42)
  const wrong = await synchronous.instantiate(sync, { application: { lookup: () => Promise.reject(new Error('unexpected promise')) } })
  assert.throws(() => wrong.query(1), TypeError)
  assert.throws(() => wrong.identity(2), /Failed Strat instance/)
  await assert.rejects(synchronous.instantiate(scalar, { application: callbacks }))
  if (!WebAssembly.Suspending || !WebAssembly.promising) {
    await assert.rejects(instantiate(scalar, { application: callbacks }), /JSPI/)
    return
  }
  await assert.rejects(instantiate(sync, { application: callbacks }))
  const immediate = await instantiate(scalar, { application: callbacks })
  assert.equal(immediate.identity(4), 4)
  const result = immediate.query(-0)
  assert(result instanceof Promise)
  assert.equal(await result, -0)
  const rejected = await instantiate(scalar, { application: { lookup: async () => { throw new Error('callback failure') } } })
  await assert.rejects(rejected.query(2), /callback failure/)
  assert.throws(() => rejected.identity(1), /Failed Strat instance/)
  const invalid = await instantiate(scalar, { application: { lookup: async () => 'invalid' } })
  await assert.rejects(invalid.query(2), TypeError)
  assert.throws(() => invalid.identity(1), /Failed Strat instance/)

  const concurrent = build('race', source, ['race', 'cancelled'], '--release')
  const scheduled = await import(pathToFileURL(file('race.mjs')))
  const cancellations = []
  const group = await scheduled.instantiate(concurrent, { application: {
    lookup(value, signal) {
      if (signal.aborted) {
        cancellations.push('before')
        return 2
      }
      return new Promise(resolve => signal.addEventListener('abort', () => {
        cancellations.push('during')
        resolve(2)
      }, { once: true }))
    },
  } })
  assert.equal(await group.race(), 3)
  assert.equal(await group.cancelled(), 3)
  assert.deepEqual(cancellations, ['during', 'before'])

  const bytes = build('copied', source, ['read', 'identity'], '--release')
  const copied = await import(pathToFileURL(file('copied.mjs')))
  let resume
  const app = await copied.instantiate(bytes, { application: {
    async inspect(value, signal) {
      assert(signal instanceof AbortSignal)
      assert.throws(() => app.identity(3), /Reentrant/)
      await new Promise(resolve => { resume = resolve })
      return value[0]
    },
  } })
  const input = new Uint8Array([42])
  const pending = app.read(input)
  input[0] = 0
  assert.equal(app.identity(3), 3)
  resume()
  assert.equal(await pending, 42)
  assert.equal(app.identity(3), 3)
}
