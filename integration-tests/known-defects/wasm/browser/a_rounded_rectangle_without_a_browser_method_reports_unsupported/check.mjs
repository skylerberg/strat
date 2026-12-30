import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.OffscreenCanvas = class {
  getContext() { return { beginPath() {}, rect() {} } }
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.rounding_is_unsupported(), true)
