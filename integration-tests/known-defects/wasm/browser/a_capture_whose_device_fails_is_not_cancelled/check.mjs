import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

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
Object.assign(globalThis, { Element, HTMLMediaElement })

let attempts = 0
async function getUserMedia() {
  attempts++
  throw new DOMException('Starting video failed', 'AbortError')
}
Object.defineProperty(navigator, 'mediaDevices', { value: { getUserMedia } })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLMediaElement() })
assert.equal(app.start(), true)
const cancelled = await app.capture_is_cancelled()
assert.equal(attempts, 1)
assert.equal(cancelled, false)
