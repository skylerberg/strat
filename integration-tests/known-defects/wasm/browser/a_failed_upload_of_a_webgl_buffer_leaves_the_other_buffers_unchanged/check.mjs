import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let error = 0
const buffers = []
const bound = new Map()
const gl = {
  NO_ERROR: 0,
  INVALID_OPERATION: 0x502,
  ARRAY_BUFFER: 0x8892,
  ELEMENT_ARRAY_BUFFER: 0x8893,
  STATIC_DRAW: 0x88E4,
  isContextLost: () => false,
  createBuffer() {
    const buffer = { target: undefined, data: [] }
    buffers.push(buffer)
    return buffer
  },
  bindBuffer(target, buffer) {
    if (buffer && buffer.target !== undefined && buffer.target !== target) {
      error = gl.INVALID_OPERATION
      return
    }
    if (buffer) buffer.target = target
    bound.set(target, buffer)
  },
  bufferData(target, data) {
    const buffer = bound.get(target)
    if (buffer) buffer.data = Array.from(data)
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
assert.equal(app.fill_both(), true)
assert.deepEqual(buffers[1].data, [7])
assert.equal(app.fill_vertices_with_indices(), false)
assert.deepEqual(buffers[1].data, [7])
