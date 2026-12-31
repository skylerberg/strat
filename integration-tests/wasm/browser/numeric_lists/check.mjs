import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const api = await instantiate(readFileSync(program))
const positions = api.positions()
assert.deepEqual(positions, Float32Array.of(1.5, -2.25, 0, 3))
positions.fill(0)
assert.equal(api.positions()[0], 1.5)
assert.deepEqual(api.indices(), Uint16Array.of(0, 256, 65535))
assert.deepEqual(api.timestamps(), BigUint64Array.of(1n, 0xffffffffffffffffn))
assert.deepEqual(api.signed(), Int8Array.of(-128, 0, 127))
assert.deepEqual(api.optional(), {tag:'ok', value:Int32Array.of(-1, 42)})
assert.deepEqual(api.empty(), new Float64Array())
assert.deepEqual(api.deltas(), Int16Array.of(-32768, 32767))
assert.deepEqual(api.ids(), Uint32Array.of(0xffffffff))
assert.deepEqual(api.offsets(), BigInt64Array.of(-1n, 0x7fffffffffffffffn))
