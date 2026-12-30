import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const sections = []
globalThis.MediaStream = class {}
globalThis.RTCPeerConnection = class extends EventTarget {
  async addIceCandidate({ sdpMLineIndex }) {
    const [unsignedShort] = Uint16Array.of(sdpMLineIndex)
    sections.push(unsignedShort)
  }
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.add_to_line(1), true)
assert.deepEqual(sections, [1])
assert.equal(await app.add_to_line(65536), false)
assert.deepEqual(sections, [1])
