import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.AudioParam = class {
  value = 1
  defaultValue = 1
  minValue = -1000
  maxValue = 1000
}
globalThis.AudioContext = class {
  state = 'running'
  destination = {}
  createGain() { return { gain: new AudioParam(), disconnect() {} } }
  async close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.changing_the_rate_is_unsupported(), true)
