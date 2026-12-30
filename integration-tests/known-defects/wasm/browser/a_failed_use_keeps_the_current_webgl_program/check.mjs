import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let error = 0
let current = null
const gl = {
  NO_ERROR: 0,
  INVALID_OPERATION: 0x502,
  CONTEXT_LOST_WEBGL: 0x9242,
  CURRENT_PROGRAM: 0x8b8d,
  isContextLost: () => false,
  createProgram: () => ({ linked: false }),
  linkProgram(program) { program.linked = true },
  useProgram(program) {
    if (program && !program.linked) error = gl.INVALID_OPERATION
    else current = program
  },
  getParameter: () => current,
  getUniformLocation(program, name) {
    if (!program.linked) {
      error = gl.INVALID_OPERATION
      return null
    }
    return { program, name }
  },
  uniform1f(location) {
    if (location.program !== current) error = gl.INVALID_OPERATION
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
assert.equal(app.use_unlinked_program(), false)
assert.equal(app.set_level(), true)
