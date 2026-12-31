import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const api = await instantiate(readFileSync(program))
const row = title => ({client: 4294967295, clock: 9n, title, data: Uint8Array.of(1,255), samples: Float64Array.of(-2.5,3.75)})
assert.deepEqual(api.row('title'), row('title'))
assert.deepEqual(api.rows(true), [])
const rows = api.rows(false)
assert.deepEqual(rows, [row('one'), row('二')])
assert.notEqual(rows[0].data.buffer, rows[1].data.buffer)
rows[0].data.fill(0)
assert.equal(api.plain(), 'done')
assert.deepEqual(rows[1], row('二'))
assert.deepEqual(rows[0].data, Uint8Array.of(0,0))
