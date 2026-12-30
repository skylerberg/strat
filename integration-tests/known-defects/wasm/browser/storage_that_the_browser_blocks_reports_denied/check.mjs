import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

Object.defineProperty(globalThis, 'localStorage', {
  configurable: true,
  get() { throw new DOMException('Access is denied for this document', 'SecurityError') }
})

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { storageNamespace: 'notes' })
assert.equal(app.reading_is_denied(), true)
