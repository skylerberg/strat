import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.OfflineAudioContext = class {
  state = 'suspended'
  destination = { disconnect() {} }
}
globalThis.MediaRecorder = class {
  static isTypeSupported() { return true }
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.recording_is_unsupported(), true)
