import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { WASI } from 'node:wasi'

const program = process.argv[2]
const store = dirname(program)
const wasi = new WASI({ version: 'preview1', args: ['app'], preopens: { '/data/store': store } })
const { instance } = await WebAssembly.instantiate(readFileSync(program), wasi.getImportObject())
assert.equal(wasi.start(instance), 0)
assert.equal(existsSync(join(store, 'a', 'b')), true)
