import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { checkInterleaving } from './interleaving.mjs'

const source = `
use standard.system
use standard.console
use standard.time
use standard.tasks

foreign fn pause(id: UInt32) -> UInt32 from "strat_application"
  can system.foreign_io

public opaque type Box(value: UInt32)
public fn Box.new(value: UInt32) -> Box { Box(value) }
public fn Box.read(self) -> UInt32 { self.value }
public fn Box.set(mut self, value: UInt32) { self.value = value }
public fn Box.update(mut self, id: UInt32) can system.foreign_io { self.value = pause(id) }
public fn Box.consume(own self, id: UInt32) -> Box can system.foreign_io {
  let _ = pause(id)
  own self
}
public fn inspect(first: Box, second: Box, id: UInt32) -> Bool can system.foreign_io {
  let _ = pause(id)
  first.value == second.value
}
public fn transfer(first: own Box, second: mut Box, third: Box) { second.value = third.value }
public fn text(value: String, id: UInt32) -> String can console.print, system.foreign_io {
  console.print(value)
  let _ = pause(id)
  copy value
}
public fn bytes(value: List[UInt8], id: UInt32) -> List[UInt8] can system.foreign_io {
  let _ = pause(id)
  copy value
}
public fn crash() can panic { panic("broken") }
public fn repeat(count: UInt32) can system.foreign_io {
  for i in 0..count { let _ = pause(i) }
}
public fn group(id: UInt32) -> UInt32 can tasks.Run, system.foreign_io, run_forever {
  let queue: tasks.Channel[UInt32] = tasks.Channel.new(capacity: 0)
  concurrent {
    { let _ = queue.send(pause(id)) }
    let received = queue.receive()
  }
  received.unwrap_or(0)
}
public fn timer() can time.sleep { time.sleep(time.Duration.seconds(60)) }
public fn cancelled() -> Bool can tasks.Run { tasks.is_cancelled() }
`

export const exportsList = ['Box.new', 'Box.read', 'Box.set', 'Box.update', 'Box.consume',
  'inspect', 'transfer', 'text', 'bytes', 'crash', 'repeat', 'group', 'timer']

export function buildOverlap(compiler, directory, name, exports, ...flags) {
  const file = path => join(directory, path)
  writeFileSync(file('strat.toml'), `[package]
name = "app"
strat = "0.1"
[foreign]
[browser]
types = ${JSON.stringify(exports.includes('Box.new') ? ['Box'] : [])}
exports = ${JSON.stringify(exports)}
`)
  writeFileSync(file('root.strat'), source)
  execFileSync(compiler, ['build', '-C', directory, '--target', 'wasm32-browser', '-o', file(name + '.wasm'), ...flags], { stdio: 'inherit' })
  return new WebAssembly.Module(readFileSync(file(name + '.wasm')))
}

export async function observeMemory(instantiate, module, pause, inspectAllocator) {
  const Original = WebAssembly.Instance
  let raw
  WebAssembly.Instance = class extends Original {
    get exports() {
      raw = super.exports
      if (!inspectAllocator) return raw
      const checked = { ...raw }
      for (const name of ['strat_alloc', 'strat_free']) {
        checked[name] = (...args) => {
          inspectAllocator(raw)
          return raw[name](...args)
        }
      }
      return checked
    }
  }
  try {
    const api = await instantiate(module, { application: { pause } })
    return { api, raw }
  } finally {
    WebAssembly.Instance = Original
  }
}

export async function checkOverlap(compiler, directory) {
  const direct = buildOverlap(compiler, directory, 'direct', ['cancelled'], '--release')
  const load = async name => import(pathToFileURL(join(directory, name + '.mjs')))
  const sync = await load('direct')
  assert.equal((await sync.instantiate(direct)).cancelled(), false)
  assert(!WebAssembly.Module.exports(direct).some(entry => ['stack_limit', 'strat_alloc'].includes(entry.name)))
  const module = buildOverlap(compiler, directory, 'overlap', exportsList)
  const { instantiate } = await load('overlap')
  if (!WebAssembly.Suspending || !WebAssembly.promising) return
  await checkInterleaving(instantiate, module)
  const events = new Map()
  let bothStarted
  const ready = new Promise(resolve => { bothStarted = resolve })
  let floor, inspected = 0
  const { api: app, raw } = await observeMemory(instantiate, module, id => new Promise(resolve => {
    events.set(id, resolve)
    if (events.size === 2) bothStarted()
  }), registers => {
    assert.equal(registers.stack_limit.value, floor)
    assert.equal(registers.stack_pointer.value, floor + 65536)
    assert.equal(registers.frame_pointer.value, 0)
    inspected++
  })
  floor = raw.stack_pointer.value
  const baseline = raw.strat_live_blocks()
  const left = app.group(1)
  const right = app.group(2)
  await ready
  events.get(2)(12)
  assert.equal(await right, 12)
  events.get(1)(11)
  assert.equal(await left, 11)
  assert.equal(raw.strat_live_blocks(), baseline)
  const one = app.Box.new(7)
  const two = app.Box.new(8)
  const mutation = one.update(18)
  const reading = app.inspect(two, two, 19)
  raw.memory.grow(1)
  events.get(19)(0)
  assert.equal(await reading, true)
  events.get(18)(31)
  await mutation
  assert.equal(one.read(), 31)
  one.dispose()
  two.dispose()
  assert.equal(raw.strat_live_blocks(), baseline)
  const held = []
  for (let i = 0; i < 16; i++) held.push(app.bytes(new Uint8Array([i]), i))
  assert.throws(() => app.Box.new(0), RangeError)
  for (let i = 15; i >= 0; i--) events.get(i)(i)
  const results = await Promise.all(held)
  assert.deepEqual(results.map(result => result[0]), Array.from({ length: 16 }, (_, i) => i))
  assert.equal(raw.strat_live_blocks(), baseline)
  assert(inspected > 0)
  const immediate = await instantiate(module, { application: { pause: id => id } })
  let fired = false
  const channel = new MessageChannel()
  channel.port1.onmessage = () => { fired = true }
  channel.port2.postMessage(0)
  try {
    await immediate.repeat(256)
    assert(fired)
  } finally {
    channel.port1.close()
    channel.port2.close()
  }
  const original = globalThis.MessageChannel
  try {
    globalThis.MessageChannel = undefined
    const fallback = await instantiate(module, { application: { pause: id => id } })
    await fallback.repeat(130)
  } finally {
    globalThis.MessageChannel = original
  }
  const timer = app.timer()
  assert.throws(() => app.crash(), /broken/)
  await assert.rejects(timer, /broken/)
}
