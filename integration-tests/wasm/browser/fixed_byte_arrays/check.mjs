import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const bytes = Uint8Array.of(0, 4, 5, 255)
const pair = bytes.subarray(1, 3)
const triple = bytes.subarray(1)
assert.throws(() => app.select_pair(bytes, pair, triple), RangeError)
assert.throws(() => app.select_pair(pair, bytes, pair), RangeError)
assert.deepEqual(app.select_pair(pair, pair, triple), Uint8Array.of(5, 4, 255))
assert.deepEqual(app.empty(new Uint8Array()), new Uint8Array())
const pending = app.echo(pair)
bytes.fill(0)
assert.deepEqual(await pending, Uint8Array.of(4, 5))
