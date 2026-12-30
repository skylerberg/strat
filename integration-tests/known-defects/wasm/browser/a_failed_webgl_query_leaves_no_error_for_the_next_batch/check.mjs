import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let error = 0
const gl = {
  NO_ERROR: 0,
  INVALID_VALUE: 0x501,
  isContextLost: () => false,
  createProgram: () => ({}),
  linkProgram() {},
  useProgram() {},
  flush() {},
  getUniformLocation() {
    error = gl.INVALID_VALUE
    return null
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
assert.equal(app.use_program(), true)
assert.equal(app.query_invalid_name(), false)
assert.equal(app.flush(), true)
