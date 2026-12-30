import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const output = { id: 'synth', type: 'output', send() {} }
const access = Object.assign(new EventTarget(), {
  sysexEnabled: false, inputs: new Map(), outputs: new Map([['synth', output]])
})
Object.defineProperty(navigator, 'requestMIDIAccess', { configurable: true, value: async () => access })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.clearing_is_unsupported(), true)
