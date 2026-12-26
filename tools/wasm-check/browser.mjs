import assert from 'node:assert/strict'
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import http from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const compiler = process.argv[2]
assert.ok(compiler, 'expected compiler path as argv[2]')

function createPackage(dir, name, exportsList, source) {
  const listed = exportsList.map(n => JSON.stringify(n)).join(', ')
  writeFileSync(join(dir, 'strat.toml'), `[package]\nname = "${name}"\nstrat = "0.1"\n\n[browser]\nexports = [${listed}]\n`)
  writeFileSync(join(dir, 'root.strat'), source)
}

function buildBrowser(dir, outWasm, ...flags) {
  execFileSync(compiler, ['build', '--skip-proofs', '--target', 'wasm32-browser', ...flags, '-C', dir, '-o', outWasm], {
    stdio: 'pipe',
  })
  const stem = outWasm.replace(/\.wasm$/, '')
  return {
    wasmPath: outWasm,
    mjsPath: `${stem}.mjs`,
    dmtsPath: `${stem}.d.mts`,
    wasmBytes: readFileSync(outWasm),
  }
}

const root = mkdtempSync(join(tmpdir(), 'strat-browser-wasm-'))
try {
  const pkgDir = join(root, 'image')
  execFileSync('mkdir', ['-p', pkgDir])
  createPackage(pkgDir, 'image', ['add', 'invert', 'echo_text', 'services', 'boom'], `
use standard.console
use standard.debug
use standard.environment
use standard.random
use standard.time

public fn add(left: Int32, right: Int32) -> Int32 can panic {
  left + right
}

public fn invert(pixels: List[UInt8]) -> List[UInt8] {
  var result: List[UInt8] = List.with_capacity(pixels.length())
  for byte in pixels { mut result.push(255 - byte) }
  own result
}

public fn echo_text(text: String) -> String {
  copy text
}

public fn services() -> Bool
  can console.print_line, environment.Read, random.next, time.Clock
{
  console.print_line("browser-log")
  debug.echo("browser-echo")
  let platform = environment.platform()
  let now = time.now()
  let mono = time.monotonic()
  let value = random.next()
  var table: Map[String, UInt64] = ["ok": 1]
  platform.architecture is WebAssembly32 && now == now && mono == mono && value != 0 && table.get("ok") == Some(1)
}

fn inner(x: Int64) -> Int64 can panic {
  if x == 0 { panic("browser boom") }
  x
}

public fn boom() can panic {
  let _ = inner(0)
}
`)

  const dev = buildBrowser(pkgDir, join(root, 'image_dev.wasm'), '--dev')
  const rel = buildBrowser(pkgDir, join(root, 'image.wasm'))

  assert.ok(existsSync(dev.mjsPath) && existsSync(dev.dmtsPath))
  assert.ok(existsSync(rel.mjsPath) && existsSync(rel.dmtsPath))
  const dmts = readFileSync(rel.dmtsPath, 'utf8')
  assert.match(dmts, /readonly add\(left: number, right: number\): number;/)
  assert.match(dmts, /readonly invert\(pixels: Uint8Array\): Uint8Array;/)
  assert.match(dmts, /readonly echo_text\(text: string\): string;/)

  const relModule = new WebAssembly.Module(rel.wasmBytes)
  const devModule = new WebAssembly.Module(dev.wasmBytes)
  const imports = WebAssembly.Module.imports(relModule)
  assert.ok(imports.every(i => i.module !== 'wasi_snapshot_preview1'), 'browser module must not import WASI')
  assert.equal(WebAssembly.Module.customSections(relModule, 'name').length, 0, 'release build omits name section')
  assert.equal(WebAssembly.Module.customSections(devModule, 'name').length, 1, 'dev build keeps name section')

  const { instantiate } = await import(pathToFileURL(rel.mjsPath).href)
  const first = await instantiate(relModule)
  const second = await instantiate(relModule)

  assert.equal(first.add(10, 32), 42)
  assert.equal(first.add(-5, 3), -2)
  assert.throws(() => first.add(1), RangeError)
  assert.throws(() => first.add(1.5, 2), RangeError)
  assert.throws(() => first.add(2147483648, 0), RangeError)
  assert.equal(first.add(20, 22), 42)

  const out1 = first.invert(new Uint8Array([0, 128, 255]))
  const backing = new Uint8Array([9, 10, 20, 30, 99])
  const sliced = backing.subarray(1, 4)
  const out2 = first.invert(sliced)
  assert.deepEqual([...out1], [255, 127, 0])
  assert.deepEqual([...out2], [245, 235, 225])
  assert.deepEqual([...first.invert(new Uint8Array([]))], [])

  assert.equal(first.echo_text(''), '')
  assert.equal(first.echo_text('\uFEFFhello\0🚀'), '\uFEFFhello\0🚀')
  assert.throws(() => first.echo_text('\uD800'), RangeError)
  assert.equal(first.echo_text('still-ready'), 'still-ready')

  assert.equal(first.services(), true)

  const devApi = await import(pathToFileURL(dev.mjsPath).href)
  const failing = await devApi.instantiate(devModule)
  assert.throws(() => failing.boom(), /browser boom[\s\S]*at .*root\.strat:36:[\s\S]*called at .*root\.strat:41:/)
  assert.throws(() => failing.add(1, 2), /instance has failed/)
  assert.equal(second.add(7, 8), 15)

  const chromeCandidates = [
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    'google-chrome',
    'chromium',
    'chromium-browser',
  ]
  const chrome = chromeCandidates.find(candidate => {
    if (candidate.startsWith('/')) return existsSync(candidate)
    return spawnSync('which', [candidate]).status === 0
  })
  if (chrome) {
    let finishBrowser
    const browserResult = new Promise(resolve => { finishBrowser = resolve })
    const server = http.createServer((req, res) => {
      if (req.url === '/image.wasm') {
        res.writeHead(200, { 'content-type': 'application/wasm' })
        res.end(rel.wasmBytes)
      } else if (req.url === '/image.mjs') {
        res.writeHead(200, { 'content-type': 'text/javascript; charset=utf-8' })
        res.end(readFileSync(rel.mjsPath))
      } else if (req.url.startsWith('/done')) {
        res.writeHead(204)
        res.end()
        finishBrowser(new URL(req.url, 'http://127.0.0.1').searchParams)
      } else {
        res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' })
        res.end(`<!doctype html><meta charset="utf-8"><script type="module">
          try {
            const { instantiate } = await import('/image.mjs');
            const api = await instantiate(await fetch('/image.wasm'));
            const ok = api.add(19, 23) === 42
              && api.invert(new Uint8Array([0, 255])).join(',') === '255,0'
              && api.echo_text('\\uFEFFhi🚀') === '\\uFEFFhi🚀'
              && api.services() === true;
            await fetch('/done?ok=' + (ok ? '1' : '0'));
          } catch (error) {
            await fetch('/done?err=' + encodeURIComponent(error && error.stack ? error.stack : String(error)));
          }
        </script>`)
      }
    })
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve))
    const { port } = server.address()
    const child = spawn(chrome, [
      '--headless=new', '--no-sandbox', '--disable-gpu', '--virtual-time-budget=10000', `http://127.0.0.1:${port}/`,
    ], { stdio: ['ignore', 'ignore', 'pipe'] })
    let chromeErr = ''
    child.stderr.on('data', chunk => { chromeErr += chunk })
    try {
      const params = await Promise.race([
        browserResult,
        new Promise((_, reject) => setTimeout(() => reject(new Error('Chrome timed out: ' + chromeErr)), 20000)),
      ])
      assert.equal(params.get('err'), null, params.get('err') || '')
      assert.equal(params.get('ok'), '1', 'browser test returned ok=' + params.get('ok'))
    } finally {
      child.kill('SIGKILL')
      server.close()
    }
  }
  console.log('browser wasm checks passed' + (chrome ? ' (Node + Chrome)' : ' (Node)'))
} finally {
  rmSync(root, { recursive: true, force: true })
}
