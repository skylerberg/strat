import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.MediaStream = class {}
globalThis.RTCPeerConnection = class extends EventTarget {
  transceivers = []
  addTransceiver() {
    const transceiver = {
      getHeaderExtensionsToNegotiate: () => [
        { uri: 'urn:ietf:params:rtp-hdrext:sdes:mid', direction: 'sendrecv' },
        { uri: 'urn:3gpp:video-orientation', direction: 'stopped' }
      ]
    }
    this.transceivers.push(transceiver)
    return transceiver
  }
  getTransceivers() { return this.transceivers }
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.lists_every_extension(), true)
