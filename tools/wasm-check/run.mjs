import { closeSync, mkdtempSync, openSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { WASI } from 'node:wasi'

const pass = { i32: number => Number(BigInt.asIntN(32, number)), i64: number => BigInt.asIntN(64, number) }
const show = result => typeof result === 'bigint' ? BigInt.asUintN(64, result) : BigInt(result >>> 0)
const parse = written => written.split(',').map(BigInt)

const run = async bytes => {
  const directory = mkdtempSync(join(tmpdir(), 'wasm-check-'))
  const path = join(directory, 'output')
  const stdout = openSync(path, 'w')
  try {
    const wasi = new WASI({ version: 'preview1', args: [], env: {}, stdout })
    const { instance } = await WebAssembly.instantiate(bytes, wasi.getImportObject())
    const status = wasi.start(instance)
    return status === 0 ? readFileSync(path).toString('hex') : `exit status ${status}`
  } catch (error) {
    return error.message
  } finally {
    closeSync(stdout)
    rmSync(directory, { recursive: true })
  }
}

let exports
let functions = 0
let count = 0
let wrong = 0
for (const line of readFileSync(0, 'utf8').trim().split('\n')) {
  const [exported, written, name, ...cases] = line.split(' ')
  if (exported === 'module') {
    exports = (await WebAssembly.instantiate(Buffer.from(written, 'hex'))).instance.exports
    continue
  }
  if (exported === 'run') {
    const output = await run(Buffer.from(written, 'hex'))
    functions += 1
    count += 1
    if (output !== name) {
      wrong += 1
      console.log(`the program wrote ${output} instead of ${name}`)
    }
    continue
  }
  const types = written.split(',')
  if (cases.length === 0) throw new Error(`${name} has no case`)
  functions += 1
  for (const [input, expected] of cases.map(one => one.split('='))) {
    let actual
    try {
      const results = exports[exported](...parse(input).map((number, position) => pass[types[position]](number)))
      actual = (Array.isArray(results) ? results : [results]).map(show).join(',')
    } catch (error) { actual = error.message }
    count += 1
    if (actual !== expected) {
      wrong += 1
      if (wrong <= 40) console.log(`${name}(${input}): expected ${expected}, got ${actual}`)
    }
  }
}
console.log(`${functions} functions, ${count} cases, ${wrong} wrong`)
process.exit(wrong === 0 && count > 0 ? 0 : 1)
