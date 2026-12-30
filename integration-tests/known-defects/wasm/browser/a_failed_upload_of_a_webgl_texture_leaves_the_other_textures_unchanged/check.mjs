import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let error = 0
const textures = []
const bound = new Map()
const gl = {
  NO_ERROR: 0,
  INVALID_OPERATION: 0x502,
  CONTEXT_LOST_WEBGL: 0x9242,
  TEXTURE_2D: 0x0DE1,
  isContextLost: () => false,
  createTexture() {
    const texture = { target: undefined, data: [] }
    textures.push(texture)
    return texture
  },
  bindTexture(target, texture) {
    if (texture && texture.target !== undefined && texture.target !== target) {
      error = gl.INVALID_OPERATION
      return
    }
    if (texture) texture.target = target
    bound.set(target, texture)
  },
  texParameteri() {},
  texImage2D(target, level, internalFormat, width, height, border, format, type, pixels) {
    const texture = bound.get(target)
    if (texture) texture.data = Array.from(pixels)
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
assert.deepEqual(textures[1].data, [1, 2, 3, 4])
assert.equal(app.upload_to_cube_map(), false)
assert.deepEqual(textures[1].data, [1, 2, 3, 4])
