import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.OffscreenCanvas = class {
  getContext() { return { isContextLost: () => true, beginPath() {} } }
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.draw_on_lost_context(), true)
