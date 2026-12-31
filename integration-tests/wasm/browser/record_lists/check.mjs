import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const api = await instantiate(readFileSync(program))
const row = title => ({client: 4294967295, clock: 9n, title, data: Uint8Array.of(1,255)})
assert.deepEqual(api.row('title'), row('title'))
assert.deepEqual(api.rows(true), [])
const rows = api.rows(false)
assert.deepEqual(rows, [row('one'), row('二')])
rows[0].data.fill(0)
assert.deepEqual(api.lookup(true), {tag:'some', value:[row('one'),row('二')]})
assert.deepEqual(api.lookup(false), {tag:'none'})
assert.equal(api.plain(), 'done')
