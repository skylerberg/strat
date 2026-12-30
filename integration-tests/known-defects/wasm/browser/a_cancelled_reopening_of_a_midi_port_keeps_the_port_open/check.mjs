import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { setImmediate } from 'node:timers/promises'

const input = Object.assign(new EventTarget(), {
  id: 'keys',
  type: 'input',
  state: 'connected',
  connection: 'closed',
  async open() {
    await setImmediate()
    this.connection = 'open'
    return this
  },
  async close() {
    this.connection = 'closed'
    return this
  }
})
const access = Object.assign(new EventTarget(), {
  sysexEnabled: false, inputs: new Map([['keys', input]]), outputs: new Map()
})
Object.defineProperty(navigator, 'requestMIDIAccess', { configurable: true, value: async () => access })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.cancel_a_reopening(), true)
for (let turn = 0; turn < 5; turn++) await setImmediate()
assert.equal(input.connection, 'open')
