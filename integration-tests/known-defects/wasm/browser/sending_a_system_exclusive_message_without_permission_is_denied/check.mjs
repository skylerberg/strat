import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const access = Object.assign(new EventTarget(), { sysexEnabled: false, inputs: new Map(), outputs: new Map() })
access.outputs.set('synth', {
  id: 'synth',
  type: 'output',
  send(data) {
    if (data[0] === 0xf0 && !access.sysexEnabled) {
      throw new DOMException('System exclusive messages are not allowed', 'InvalidAccessError')
    }
  }
})
Object.defineProperty(navigator, 'requestMIDIAccess', { configurable: true, value: async () => access })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.system_exclusive_is_denied(), true)
