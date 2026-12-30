import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let isLost = false
const gl = {
  NO_ERROR: 0,
  CONTEXT_LOST_WEBGL: 0x9242,
  isContextLost: () => isLost,
  useProgram() {},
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
const app = await instantiate(readFileSync(program), { root: new HTMLCanvasElement() })
assert.equal(app.start(), true)
assert.equal(app.reports_loss(false), true)
assert.equal(app.stop(), true)
isLost = true
assert.equal(app.start(), true)
assert.equal(app.reports_loss(true), true)
