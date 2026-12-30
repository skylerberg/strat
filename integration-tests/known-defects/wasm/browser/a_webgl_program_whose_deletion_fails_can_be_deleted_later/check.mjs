import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let error = 0
let current = null
let isCapturing = false
const gl = {
  NO_ERROR: 0,
  INVALID_OPERATION: 0x502,
  CONTEXT_LOST_WEBGL: 0x9242,
  isContextLost: () => false,
  createProgram: () => ({}),
  linkProgram() {},
  useProgram(program) {
    if (isCapturing) error = gl.INVALID_OPERATION
    else current = program
  },
  deleteProgram() {},
  beginTransformFeedback() { isCapturing = true },
  endTransformFeedback() { isCapturing = false },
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
assert.equal(app.delete_program(), false)
assert.equal(app.end_feedback(), true)
assert.equal(app.delete_program(), true)
assert.equal(current, null)
