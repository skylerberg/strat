import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.MediaStream = class {}
globalThis.RTCPeerConnection = class extends EventTarget {
  getConfiguration() {
    return { iceServers: [], iceTransportPolicy: 'all', bundlePolicy: 'balanced', iceCandidatePoolSize: 0 }
  }
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.setting_servers_is_unsupported(), true)
