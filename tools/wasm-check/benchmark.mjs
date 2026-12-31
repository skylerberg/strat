import { buildOverlap, observeMemory } from './overlap.mjs'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { gzipSync } from 'node:zlib'

const compiler = resolve(process.argv[2])
const directory = mkdtempSync(join(tmpdir(), 'strat-browser-benchmark-'))
const file = name => join(directory, name)
const source = `
import standard.console
import standard.random
import standard.time
public fun identity(value: UInt32) -> UInt32 { value }
public fun invert_pixel(byte: UInt8) -> UInt8 { 255 - byte }
public fun invert(bytes: List[UInt8]) -> List[UInt8] { bytes.map(fun(byte) { 255 - byte }) }
public fun fail() can panic { panic("failure") }
public fun print(text: String) can console.print { console.print(text) }
public fun now() -> Int64 can time.now { time.now().unix_nanoseconds() }
public fun draw() -> UInt64 can random.next { random.next() }
`

function sizes(path) {
  const bytes = readFileSync(file(path))
  return [bytes.length, gzipSync(bytes).length]
}

async function measure(profile, operation) {
  const exports = ['identity']
  if (operation !== 'identity') exports.push(operation)
  if (operation === 'invert') exports.push('invert_pixel')
  writeFileSync(file('strat.toml'), `[package]
name = "sample"
strat = "0.1"
[browser]
exports = ${JSON.stringify(exports)}
`)
  const flags = profile === 'release' ? ['--release'] : []
  execFileSync(compiler, ['build', '--skip-proofs', '-C', directory, '--target', 'wasm32-browser', ...flags])
  const [wasm, wasmGzip] = sizes('sample.wasm')
  const [js, jsGzip] = sizes('sample.mjs')
  const bytes = readFileSync(file('sample.wasm'))
  const { instantiate } = await import(pathToFileURL(file('sample.mjs')) + '?' + profile + operation)
  const start = performance.now()
  const module = await WebAssembly.compile(bytes)
  const compiled = performance.now()
  const api = await instantiate(module)
  const initialized = performance.now()
  const initialPages = pages(module)
  for (let i = 0; i < 10000; i++) api.identity(i)
  const calls = 1000000
  const begin = performance.now()
  for (let i = 0; i < calls; i++) api.identity(i)
  const ns = (performance.now() - begin) * 1e6 / calls
  const metrics = {
    profile, operation, wasm, wasmGzip, js, jsGzip, initialPages,
    compileMs: +(compiled - start).toFixed(3),
    initMs: +(initialized - compiled).toFixed(3),
    callNs: Math.round(ns),
  }
  if (operation === 'invert') {
    const pixels = new Uint8Array(1024 * 1024)
    const frames = 32
    const begin = performance.now()
    for (let i = 0; i < frames; i++) api.invert(pixels)
    metrics.MiBps = Math.round(frames * 1000 / (performance.now() - begin))
    const { api: measured, raw } = await observeMemory(instantiate, module)
    measured.invert(pixels)
    metrics.peakPages = raw.memory.buffer.byteLength / 65536
    metrics.transfers = await transfers(instantiate, module)
  }
  return metrics
}

function pages(module) {
  const host = Object.fromEntries(WebAssembly.Module.imports(module).map(({ name }) => [name, () => {}]))
  return new WebAssembly.Instance(module, { strat_browser: host }).exports.memory.buffer.byteLength / 65536
}

async function transfers(instantiate, module) {
  const input = Uint8Array.from({length: 160 * 144}, (_, index) => index % 256)
  const expected = input.map(byte => 255 - byte)
  const output = new Uint8Array(input.length)
  const measurements = []
  for (const chunk of [1, 160, input.length]) {
    const rows = []
    if (chunk > 1) {
      for (let i = 0; i < input.length; i += chunk) rows.push(input.subarray(i, i + chunk))
    }
    const api = await instantiate(module)
    function frame(library) {
      let returned = 0
      if (chunk === 1) {
        for (let i = 0; i < input.length; i++) output[i] = library.invert_pixel(input[i])
      } else {
        for (const row of rows) {
          const bytes = library.invert(row)
          output.set(bytes, row.byteOffset)
          returned += bytes.byteLength
        }
      }
      return returned
    }
    let allocations = 0, stagedBytes = 0
    const { api: observed, raw } = await observeMemory(instantiate, module, undefined, (_, name, size) => {
      if (name === 'strat_alloc') {
        allocations++
        stagedBytes += Number(size)
      }
    })
    output.fill(0)
    const live = raw.strat_live_blocks?.()
    const returnedBytes = frame(observed)
    assert.deepEqual(output, expected)
    assert.equal(raw.strat_live_blocks?.(), live)
    for (let i = 0; i < 5; i++) frame(api)
    output.fill(0)
    const samples = []
    for (let i = 0; i < 21; i++) {
      const start = performance.now()
      frame(api)
      samples.push((performance.now() - start) * 1000)
    }
    assert.deepEqual(output, expected)
    samples.sort((left, right) => left - right)
    measurements.push({
      chunk, calls: input.length / chunk, allocations, stagedBytes,
      returnedBytes,
      medianUs: Math.round(samples[10]), p95Us: Math.round(samples[19]),
      pages: raw.memory.buffer.byteLength / 65536,
    })
  }
  return measurements
}

async function overlapping(profile) {
  const name = 'overlap_' + profile
  const module = buildOverlap(compiler, directory, name, ['Box.new', 'Box.read', 'Box.update', 'repeat'],
    ...(profile === 'release' ? ['--release'] : []))
  const { instantiate } = await import(pathToFileURL(file(name + '.mjs')))
  const measurements = []
  for (const requested of [1, 10, 100]) {
    let pending = []
    const { api, raw } = await observeMemory(instantiate, module, id => new Promise(resolve => pending.push(() => resolve(id))))
    const startPages = raw.memory.buffer.byteLength / 65536
    const floor = raw.stack_pointer.value
    const scratch = () => new Uint8Array(raw.memory.buffer, floor, 65536)
    scratch().fill(0xa5)
    const count = raw.strat_live_blocks?.()
    let admitted, firstPages, startUs
    for (let burst = 0; burst < 2; burst++) {
      const calls = []
      const boxes = Array.from({ length: requested }, () => api.Box.new(0))
      const start = performance.now()
      for (const box of boxes) {
        try { calls.push(box.update(5)) }
        catch (error) {
          if (!(error instanceof RangeError)) throw error
          break
        }
      }
      if (!burst) {
        admitted = calls.length
        startUs = Math.round((performance.now() - start) * 1000 / admitted)
        firstPages = raw.memory.buffer.byteLength / 65536
      }
      for (const finish of pending.reverse()) finish()
      pending = []
      await Promise.all(calls)
      for (const box of boxes) box.dispose()
      if (raw.strat_live_blocks?.() !== count) throw new Error('Live allocation count changed')
    }
    const firstWrite = scratch().findIndex(byte => byte !== 0xa5)
    const read = api.Box.new(2)
    const start = performance.now()
    for (let i = 0; i < 100000; i++) read.read()
    const readNs = Math.round((performance.now() - start) * 10)
    read.dispose()
    measurements.push({
      profile, requested, admitted, startPages, firstPages,
      secondPages: raw.memory.buffer.byteLength / 65536,
      scratchWritten: firstWrite < 0 ? 0 : 65536 - firstWrite, startUs, readNs,
    })
  }
  return measurements
}

try {
  writeFileSync(file('root.strat'), source)
  const metrics = []
  for (const profile of ['dev', 'release']) {
    for (const operation of ['identity', 'invert', 'fail', 'print', 'now', 'draw']) {
      const { transfers, ...measurement } = await measure(profile, operation)
      metrics.push(measurement)
      if (transfers) {
        console.log(profile, 'inverted frame')
        console.table(transfers)
      }
    }
  }
  console.table(metrics)
  if (WebAssembly.Suspending && WebAssembly.promising) {
    console.table([...await overlapping('dev'), ...await overlapping('release')])
  }
} finally {
  rmSync(directory, { recursive: true, force: true })
}
