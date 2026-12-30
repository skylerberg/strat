import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let isLost = false
let error = 0
const gl = {
  NO_ERROR: 0,
  CONTEXT_LOST_WEBGL: 0x9242,
  isContextLost: () => isLost,
  createProgram: () => ({}),
  createShader: () => ({}),
  shaderSource() {},
  compileShader() {
    isLost = true
    error = gl.CONTEXT_LOST_WEBGL
  },
  getShaderParameter: () => null,
  getShaderInfoLog: () => null,
  deleteShader() {},
  deleteProgram() {},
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
assert.equal(app.link_reports_loss(), true)
