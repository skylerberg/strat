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
use standard.console
use standard.random
use standard.time
public fn identity(value: UInt32) -> UInt32 { value }
public fn invert(bytes: List[UInt8]) -> List[UInt8] { bytes.map(fn(byte) { 255 - byte }) }
public fn fail() can panic { panic("failure") }
public fn print(text: String) can console.print { console.print(text) }
public fn now() -> Int64 can time.now { time.now().unix_nanoseconds() }
public fn draw() -> UInt64 can random.next { random.next() }
`

function sizes(path) {
  const bytes = readFileSync(file(path))
  return [bytes.length, gzipSync(bytes).length]
}

async function measure(profile, operation) {
  const exports = operation === 'identity' ? ['identity'] : ['identity', operation]
  writeFileSync(file('strat.toml'), `[package]
name = "sample"
strat = "0.1"
[browser]
exports = ${JSON.stringify(exports)}
`)
  const flags = profile === 'dev' ? ['--dev'] : []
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
    metrics.peakPages = pagesAfterTransfer(module, pixels.length)
  }
  return metrics
}

function pages(module) {
  const host = Object.fromEntries(WebAssembly.Module.imports(module).map(({ name }) => [name, () => {}]))
  return new WebAssembly.Instance(module, { strat_browser: host }).exports.memory.buffer.byteLength / 65536
}

function pagesAfterTransfer(module, length) {
  const host = { fail() { throw new Error('Wasm panic') }, return_bytes() {}, write() {} }
  const raw = new WebAssembly.Instance(module, { strat_browser: host }).exports
  raw._initialize()
  const address = raw.strat_alloc(BigInt(length))
  raw['invert:Bytes:Bytes'](Number(address), length)
  raw.strat_free(address, BigInt(length))
  return raw.memory.buffer.byteLength / 65536
}

try {
  writeFileSync(file('root.strat'), source)
  const metrics = []
  for (const profile of ['dev', 'release']) {
    for (const operation of ['identity', 'invert', 'fail', 'print', 'now', 'draw']) {
      metrics.push(await measure(profile, operation))
    }
  }
  console.table(metrics)
} finally {
  rmSync(directory, { recursive: true, force: true })
}
