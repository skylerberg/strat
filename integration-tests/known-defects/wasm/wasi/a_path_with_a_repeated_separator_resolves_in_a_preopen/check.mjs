import assert from 'node:assert/strict'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { WASI } from 'node:wasi'

const program = process.argv[2]
const store = join(dirname(program), 'store')
mkdirSync(store, { recursive: true })
writeFileSync(join(store, 'note.txt'), 'note')
const wasi = new WASI({ version: 'preview1', args: ['app'], preopens: { '/data/store': store } })
const { instance } = await WebAssembly.instantiate(readFileSync(program), wasi.getImportObject())
assert.equal(wasi.start(instance), 0)
