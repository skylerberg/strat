import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.MediaStream = class {}
class Channel extends EventTarget {
  readyState = 'connecting'
  close() {}
}
globalThis.RTCPeerConnection = class extends EventTarget {
  iceGatheringState = 'new'
  localDescription = null
  generation = 1
  gathered = 0
  createDataChannel() { return new Channel() }
  getTransceivers() { return [] }
  restartIce() { this.generation++ }
  async createOffer() { return { type: 'offer', sdp: `a=ice-ufrag:user${this.generation}\r\n` } }
  async setLocalDescription({ type, sdp }) {
    this.localDescription = { type, sdp }
    if (this.gathered === this.generation) return
    this.gathered = this.generation
    setTimeout(() => this.gather(), 5)
  }
  async setRemoteDescription() {}
  gather() {
    this.changeGathering('gathering')
    setTimeout(() => {
      const { type, sdp } = this.localDescription
      const lines = `a=candidate:${this.generation} 1 udp 1 127.0.0.1 9 typ host\r\na=end-of-candidates\r\n`
      this.localDescription = { type, sdp: sdp + lines }
      this.changeGathering('complete')
      this.dispatchEvent(Object.assign(new Event('icecandidate'), { candidate: null }))
    }, 5)
  }
  changeGathering(state) {
    this.iceGatheringState = state
    this.dispatchEvent(new Event('icegatheringstatechange'))
  }
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const sdp = await app.offer_after_restart()
assert.match(sdp, /a=ice-ufrag:user2/)
assert.match(sdp, /a=candidate:2 /)
