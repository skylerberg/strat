import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let sequences = 0
globalThis.MediaStream = class {}
globalThis.RTCPeerConnection = class extends EventTarget {
  transceivers = []
  addTransceiver() {
    const dtmf = {
      canInsertDTMF: true,
      toneBuffer: '',
      insertDTMF(tones) {
        sequences++
        if (/[^0-9A-Da-d#*,]/.test(tones)) throw new DOMException('Unrecognized tone', 'InvalidCharacterError')
      }
    }
    const transceiver = { sender: { dtmf } }
    this.transceivers.push(transceiver)
    return transceiver
  }
  getTransceivers() { return this.transceivers }
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const refused = await app.refuses_an_unknown_tone()
assert.equal(sequences, 1)
assert.equal(refused, true)
