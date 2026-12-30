import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

globalThis.document = {}
let error = 0
let active = 0
const limit = 8
const textures = []
const units = []
const gl = {
  NO_ERROR: 0,
  INVALID_ENUM: 0x500,
  CONTEXT_LOST_WEBGL: 0x9242,
  TEXTURE_2D: 0x0DE1,
  TEXTURE0: 0x84C0,
  MAX_COMBINED_TEXTURE_IMAGE_UNITS: 0x8B4D,
  isContextLost: () => false,
  getParameter: () => limit,
  createTexture() {
    const texture = { index: textures.length }
    textures.push(texture)
    return texture
  },
  activeTexture(code) {
    const unit = code - gl.TEXTURE0
    if (unit >= limit) error = gl.INVALID_ENUM
    else active = unit
  },
  bindTexture(target, texture) { units[active] = texture },
  texParameteri() {},
  texImage2D() {},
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
assert.equal(units[0].index, 0)
assert.equal(app.bind_beyond_the_limit(), false)
assert.equal(units[0].index, 0)
