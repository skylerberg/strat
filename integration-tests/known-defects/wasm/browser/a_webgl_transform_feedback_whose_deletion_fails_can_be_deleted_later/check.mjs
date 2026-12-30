import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let error = 0
let bound = null
const gl = {
  NO_ERROR: 0,
  INVALID_OPERATION: 0x502,
  CONTEXT_LOST_WEBGL: 0x9242,
  isContextLost: () => false,
  createTransformFeedback: () => ({ active: false, deleted: false }),
  bindTransformFeedback(target, feedback) { bound = feedback },
  beginTransformFeedback() { bound.active = true },
  endTransformFeedback() { bound.active = false },
  isTransformFeedback: feedback => Boolean(feedback) && !feedback.deleted,
  deleteTransformFeedback(feedback) {
    if (feedback.active) error = gl.INVALID_OPERATION
    else feedback.deleted = true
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
assert.equal(app.delete_feedback(), false)
assert.equal(app.end_feedback(), true)
assert.equal(app.delete_feedback(), true)
assert.equal(bound.deleted, true)
