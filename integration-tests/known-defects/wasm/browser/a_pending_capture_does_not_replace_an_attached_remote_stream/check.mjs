import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const turn = () => new Promise(resolve => setTimeout(resolve, 5))
globalThis.document = {}
class Element {
  nodeType = 1
  ownerDocument = document
  childNodes = []
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
  removeEventListener() {}
}
class HTMLMediaElement extends Element { srcObject = null }
class MediaStream {}
class RTCPeerConnection { close() {} }
Object.assign(globalThis, { Element, HTMLMediaElement, MediaStream, RTCPeerConnection })

let accept
const display = { getTracks: () => [{ stop() {} }] }
const getDisplayMedia = () => new Promise(resolve => { accept = () => resolve(display) })
Object.defineProperty(navigator, 'mediaDevices', { value: { getDisplayMedia } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const video = new HTMLMediaElement()
const app = await instantiate(readFileSync(program), { root: video })
assert.equal(app.start(), true)
const sharing = app.share()
while (!accept) await turn()
const attached = await app.attach()
accept()
await sharing
assert.equal(video.srcObject instanceof MediaStream, attached)
