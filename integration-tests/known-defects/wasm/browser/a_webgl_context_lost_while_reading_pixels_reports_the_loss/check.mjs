import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let isLost = false
let error = 0
const gl = {
  NO_ERROR: 0,
  CONTEXT_LOST_WEBGL: 0x9242,
  RGBA: 0x1908,
  UNSIGNED_BYTE: 0x1401,
  isContextLost: () => isLost,
  readPixels() {
    isLost = true
    error = gl.CONTEXT_LOST_WEBGL
  },
  getError() {
    const code = error
    error = gl.NO_ERROR
    return code
  }
}
class Element {
  nodeType = 1
  ownerDocument = document
  childNodes = []
  closest() { return null }
  replaceChildren() {}
  addEventListener() {}
}
class HTMLCanvasElement extends Element {
  getContext() { return gl }
}
Object.assign(globalThis, { Element, HTMLCanvasElement })

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program), { root: new HTMLCanvasElement() })
assert.equal(app.start(), true)
assert.equal(app.read_reports_loss(), true)
