import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.location = new URL('https://example.com/')
globalThis.history = {
  state: null,
  pushState() { throw new DOMException('Too many calls', 'SecurityError') }
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.push_refused_entry(), true)
