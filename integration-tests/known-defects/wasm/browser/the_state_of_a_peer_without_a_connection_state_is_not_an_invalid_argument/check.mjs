import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.MediaStream = class {}
globalThis.RTCPeerConnection = class extends EventTarget {
  signalingState = 'stable'
  iceConnectionState = 'new'
  iceGatheringState = 'new'
  canTrickleIceCandidates = null
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.reading_the_state_is_invalid(), false)
