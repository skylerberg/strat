import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let error = 0
let draws = 0
const bound = new Map()
const gl = {
  NO_ERROR: 0,
  INVALID_OPERATION: 0x502,
  CONTEXT_LOST_WEBGL: 0x9242,
  ARRAY_BUFFER: 0x8892,
  ELEMENT_ARRAY_BUFFER: 0x8893,
  STATIC_DRAW: 0x88E4,
  TRIANGLES: 4,
  UNSIGNED_SHORT: 0x1403,
  isContextLost: () => false,
  createBuffer: () => ({ target: undefined }),
  bindBuffer(target, buffer) {
    if (buffer && buffer.target !== undefined && buffer.target !== target) {
      error = gl.INVALID_OPERATION
      return
    }
    if (buffer) buffer.target = target
    bound.set(target, buffer)
  },
  bufferData() {},
  drawElements() {
    if (bound.get(gl.ELEMENT_ARRAY_BUFFER)) draws++
    else error = gl.INVALID_OPERATION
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
assert.equal(app.prepare(), true)
assert.equal(app.draw_with_vertices_as_indices(), false)
assert.equal(draws, 0)
