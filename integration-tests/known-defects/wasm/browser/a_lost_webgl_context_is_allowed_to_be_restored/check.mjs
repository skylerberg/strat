import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let isLost = false
const gl = {
  NO_ERROR: 0,
  CONTEXT_LOST_WEBGL: 0x9242,
  isContextLost: () => isLost,
  flush() {},
  getError: () => 0
}
class Element extends EventTarget {
  nodeType = 1
  ownerDocument = document
  childNodes = []
  closest() { return null }
  replaceChildren() {}
}
class HTMLCanvasElement extends Element {
  getContext() { return gl }
}
Object.assign(globalThis, { Element, HTMLCanvasElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const root = new HTMLCanvasElement()
const app = await instantiate(readFileSync(program), { root })
assert.equal(app.start(), true)
assert.equal(app.flush(), true)
isLost = true
const event = new Event('webglcontextlost', { cancelable: true })
root.dispatchEvent(event)
if (event.defaultPrevented) {
  isLost = false
  root.dispatchEvent(new Event('webglcontextrestored'))
}
assert.equal(app.flush(), true)
