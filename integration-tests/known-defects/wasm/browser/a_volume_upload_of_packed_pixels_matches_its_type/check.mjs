import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let error = 0
let pixel
const gl = {
  NO_ERROR: 0,
  INVALID_OPERATION: 0x502,
  UNSIGNED_SHORT_5_6_5: 0x8363,
  CONTEXT_LOST_WEBGL: 0x9242,
  isContextLost: () => false,
  createTexture: () => ({}),
  bindTexture() {},
  texImage3D(target, level, internalFormat, width, height, depth, border, format, type, pixels) {
    if (type === gl.UNSIGNED_SHORT_5_6_5 && pixels instanceof Uint16Array) pixel = pixels[0]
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
assert.equal(app.upload_red_pixel(), true)
assert.equal(pixel, 0xf800)
