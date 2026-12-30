import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { WASI } from 'node:wasi'

const program = process.argv[2]
const data = dirname(program)
writeFileSync(join(data, 'note.txt'), 'note')
const wasi = new WASI({ version: 'preview1', args: ['app'], preopens: { data } })
const { instance } = await WebAssembly.instantiate(readFileSync(program), wasi.getImportObject())
assert.equal(wasi.start(instance), 0)
