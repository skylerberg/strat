import assert from 'node:assert/strict'
import { openSync, readFileSync } from 'node:fs'
import { WASI } from 'node:wasi'

const program = process.argv[2]
const errors = program + '.stderr'
const wasi = new WASI({ version: 'preview1', args: ['app'], stderr: openSync(errors, 'w') })
const { instance } = await WebAssembly.instantiate(readFileSync(program), wasi.getImportObject())
assert.equal(wasi.start(instance), 101)

const report = readFileSync(errors, 'utf8')
assert.match(report, /panic: trace boom/)
assert.match(report, /at .*root\.strat:2:/)
assert.match(report, /called at .*root\.strat:7:/)
assert.match(report, /called at .*root\.strat:11:/)
