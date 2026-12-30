import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.location = new URL('https://example.com/')
globalThis.WebSocket = class {
  constructor() { throw new DOMException('The port 6000 is not allowed', 'SecurityError') }
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.connection_is_denied(), true)
